export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import VehicleType from '@/models/VehicleType'
import { withCors, corsOptions } from '@/lib/cors'
import { requireActiveDriver } from '@/lib/auth'
import Driver from '@/models/Driver'
import { distanceKm } from '@/lib/geo'
import { faresPolicy } from '@/lib/fares-policy'
import { stopWaitEndMs } from '@/lib/stop-wait'

export async function OPTIONS() { return corsOptions() }

const FREE_WAIT_MIN = 5 // free waiting minutes per stop
/** The driver may mark a stop reached only this close to it (metres). */
const STOP_MAX_M = 250
/** A driver location ping younger than this counts as where they are now (as /arrived). */
const STOP_FIX_FRESH_MS = 2 * 60 * 1000

/** A usable lat/lng pair, or null (missing, not numbers, 0,0, out of range) — as /arrived. */
function fixOf(lat: unknown, lng: unknown): { lat: number; lng: number } | null {
  const a = typeof lat === 'string' ? Number(lat) : lat
  const b = typeof lng === 'string' ? Number(lng) : lng
  if (typeof a !== 'number' || typeof b !== 'number' || !Number.isFinite(a) || !Number.isFinite(b)) return null
  if (Math.abs(a) > 90 || Math.abs(b) > 180 || (a === 0 && b === 0)) return null
  return { lat: a, lng: b }
}

// POST /api/rides/{id}/stop  body.action:
//  'reached' { index, lat?, lng? } → driver reached stop[index]; start its wait timer
//  'resume'  { index }             → driver resumes; add wait charge for that stop; advance currentStopIndex
//
// 'reached' with the driver's location (lat, lng — the same fields as
// /arrived): only within STOP_MAX_M (250 m) of the stop, judged from the
// nearer of that fix and a location ping < 2 min old; farther →
// 400 { code: 'TOO_FAR_FROM_STOP', distanceM, maxM }.
// Without a location (older driver apps): the stop is still recorded, but
// marked reachedNoFix and its waiting is NOT billed (waitingBilled: false).
// B9: one stop at a time — 'reached' while another stop of the ride is still
// waiting → 409 STOP_WAITING_ELSEWHERE { waitingIndex }. A stop reached with a
// location keeps the last time the driver was within 250 m of it (location
// pings, lib/stop-wait); 'resume' { index, lat?, lng? } from farther away
// (that fix or a ping < 2 min old) bills the wait only up to that time plus
// one ping interval (the response then has leftStopEarly: true).
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    // Blocked / deleted / signed-out drivers are refused, like accept/start/complete.
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const d = act.payload as any
    await connectDB()
    const b = await req.json().catch(() => ({}))
    if (!['reached', 'resume'].includes(b?.action)) return withCors({ error: 'Unknown action' }, 400)
    const ride: any = await Ride.findById(params.id)
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    // The assigned driver only, while the trip is under way.
    if (!ride.driverId || String(ride.driverId) !== String(d.id)) return withCors({ error: 'Not your ride' }, 403)
    if (ride.status !== 'ongoing') return withCors({ error: `Not allowed while the ride is ${ride.status}`, code: 'NOT_ONGOING' }, 409)
    if (!ride.stops || !ride.stops.length) return withCors({ error: 'No stops on this ride' }, 400)

    const idx = b.index ?? ride.currentStopIndex ?? 0
    if (!Number.isInteger(idx) || idx < 0 || idx >= ride.stops.length) {
      return withCors({ error: 'Invalid stop index' }, 400)
    }
    const stop = ride.stops[idx]
    // Each stop is reached once and resumed once.
    if (stop.done) return withCors({ error: 'This stop is already done', code: 'STOP_DONE' }, 409)

    const now = new Date()

    if (b.action === 'reached') {
      if (stop.reachedAt) return withCors({ error: 'Already at this stop', code: 'STOP_ALREADY_REACHED' }, 409)
      const waitingIndex = ride.stops.findIndex((s: any, i: number) => i !== idx && s?.reachedAt && !s.done)
      if (waitingIndex >= 0) {
        return withCors({ error: 'Resume from the stop you are waiting at first.', code: 'STOP_WAITING_ELSEWHERE', waitingIndex }, 409)
      }
      const sent = fixOf(b?.lat, b?.lng)
      if (!sent) {
        stop.reachedNoFix = true
      } else {
        const target = fixOf(stop.lat, stop.lng)
        if (target) {
          const fixes = [sent]
          const drv: any = await Driver.findById(d.id).select('currentLat currentLng locationUpdatedAt').lean()
          const pinged = fixOf(drv?.currentLat, drv?.currentLng)
          if (pinged && drv?.locationUpdatedAt && now.getTime() - new Date(drv.locationUpdatedAt).getTime() < STOP_FIX_FRESH_MS) fixes.push(pinged)
          const m = Math.round(Math.min(...fixes.map(f => distanceKm(f, target))) * 1000)
          if (m > STOP_MAX_M) {
            return withCors({
              error: `You are ${m} m from this stop. Reach within ${STOP_MAX_M} m to mark it reached.`,
              code: 'TOO_FAR_FROM_STOP', distanceM: m, maxM: STOP_MAX_M,
            }, 400)
          }
          stop.reachedDistanceM = m
          stop.nearTracked = true
          stop.lastNearAt = now
        }
      }
      stop.reachedAt = now
      stop.waitStartedAt = now
      ride.isWaitingAtStop = true
      ride.currentStopIndex = idx
    } else {
      if (!stop.reachedAt) return withCors({ error: 'Mark the stop reached first', code: 'STOP_NOT_REACHED' }, 409)
      // Compute waited minutes beyond free wait → charge (none for a stop
      // marked reached without the driver's location)
      if (stop.waitStartedAt) {
        // B9: resumed from far away → the wait ends when they left (lib/stop-wait).
        let endMs = now.getTime()
        const target = stop.nearTracked && !stop.reachedNoFix ? fixOf(stop.lat, stop.lng) : null
        if (target) {
          const fixes: { lat: number; lng: number }[] = []
          const sent = fixOf(b?.lat, b?.lng)
          if (sent) fixes.push(sent)
          const drv: any = await Driver.findById(d.id).select('currentLat currentLng locationUpdatedAt').lean()
          const pinged = fixOf(drv?.currentLat, drv?.currentLng)
          if (pinged && drv?.locationUpdatedAt && now.getTime() - new Date(drv.locationUpdatedAt).getTime() < STOP_FIX_FRESH_MS) fixes.push(pinged)
          const dists = fixes.map(f => Math.round(distanceKm(f, target) * 1000))
          endMs = stopWaitEndMs(stop, dists, now.getTime())
          if (endMs < now.getTime()) {
            stop.leftStopEarly = true
            stop.waitEndedAt = new Date(endMs)
            stop.resumeDistanceM = Math.min(...dists)
          }
        }
        const mins = (endMs - new Date(stop.waitStartedAt).getTime()) / 60000
        stop.waitMinutes = +mins.toFixed(1)
        let billable = stop.reachedNoFix ? 0 : Math.max(0, Math.ceil(mins - FREE_WAIT_MIN))
        // settings.fares.stopWaitMaxMinutes (lib/fares-policy, 0 = no limit):
        // the most minutes billed for one stop, so a stop left "waiting" for
        // hours cannot run up the rider's fare.
        const { stopWaitMaxMinutes } = await faresPolicy()
        if (stopWaitMaxMinutes > 0 && billable > stopWaitMaxMinutes) { billable = stopWaitMaxMinutes; stop.waitCapped = true }
        stop.billedWaitMinutes = billable
        // waiting rate from the vehicle type
        let rate = 1
        const vt: any = await VehicleType.findOne({ name: ride.vehicleType }).select('waitingCharge').lean()
        if (vt?.waitingCharge != null) rate = vt.waitingCharge
        ride.waitingChargeTotal = +((ride.waitingChargeTotal || 0) + billable * rate).toFixed(2)
      }
      stop.done = true
      ride.isWaitingAtStop = false
      ride.currentStopIndex = idx + 1
    }

    ride.markModified('stops')
    // Saved only if this stop is still in the state read above, so a double
    // tap cannot add the wait charge twice.
    const guard: any = { _id: ride._id, status: 'ongoing', [`stops.${idx}.done`]: { $ne: true } }
    if (b.action === 'reached') {
      // Not reached yet. (`= null` matched always: on a path with an array
      // index MongoDB also reads the index as a field of each element.)
      guard[`stops.${idx}.reachedAt`] = { $not: { $type: 'date' } }
      // …and no other stop started waiting meanwhile (B9).
      guard.stops = { $not: { $elemMatch: { reachedAt: { $ne: null }, done: { $ne: true } } } }
    }
    const res = await Ride.updateOne(guard, { $set: {
      stops: ride.stops.map((s: any) => (s?.toObject ? s.toObject() : s)), isWaitingAtStop: ride.isWaitingAtStop,
      currentStopIndex: ride.currentStopIndex, waitingChargeTotal: ride.waitingChargeTotal,
    } })
    if (!res.matchedCount) return withCors({ error: 'This stop changed — refresh and try again', code: 'STOP_CHANGED' }, 409)
    return withCors({
      success: true,
      currentStopIndex: ride.currentStopIndex,
      isWaitingAtStop: ride.isWaitingAtStop,
      waitingChargeTotal: ride.waitingChargeTotal,
      freeWaitMin: FREE_WAIT_MIN,
      waitingBilled: !stop.reachedNoFix,
      ...(stop.leftStopEarly ? { leftStopEarly: true, waitEndedAt: stop.waitEndedAt } : {}),
    })
  } catch (e: any) {
    console.error('[api/rides/[id]/stop]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
