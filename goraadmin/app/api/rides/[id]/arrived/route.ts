export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { requireActiveDriver } from '@/lib/auth'
import { ETA_CONFIG } from '@/lib/eta'
import { withCors, corsOptions } from '@/lib/cors'
import { pushToUserAsync } from '@/lib/push'
import { riderMsg } from '@/lib/rider-i18n'
import Driver from '@/models/Driver'
import { distanceKm } from '@/lib/geo'
import { mockLocationRefusal } from '@/lib/mock-location'
import { isScheduledRide } from '@/lib/dispatch'

/** The driver may mark "arrived" only this close to the pickup (metres). */
const ARRIVE_MAX_M = 100
/** A driver location ping younger than this counts as where they are now. */
const ARRIVE_FIX_FRESH_MS = 2 * 60 * 1000

/** A usable lat/lng pair, or null (missing, not numbers, 0,0, out of range). */
function fixOf(lat: unknown, lng: unknown): { lat: number; lng: number } | null {
  const a = typeof lat === 'string' ? Number(lat) : lat
  const b = typeof lng === 'string' ? Number(lng) : lng
  if (typeof a !== 'number' || typeof b !== 'number' || !Number.isFinite(a) || !Number.isFinite(b)) return null
  if (Math.abs(a) > 90 || Math.abs(b) > 180 || (a === 0 && b === 0)) return null
  return { lat: a, lng: b }
}

export async function OPTIONS() { return corsOptions() }

// POST { lat?, lng? } → driver arrived at pickup.
//
// Only within ARRIVE_MAX_M (100 m) of the pickup. Where the driver is comes
// from the fix the app sends with the request and/or their last location ping
// if it is under 2 minutes old; the nearer of the two counts (GPS jitter).
// With neither there is no telling where they are, and the arrival is refused
// (LOCATION_REQUIRED) — it used to be allowed and only flagged. Farther than
// 100 m: 409 TOO_FAR_FROM_PICKUP with the distance (it was 1 km).
//
// Also closes the ETA feedback loop: compares the ETA promised at accept with
// the real acceptedAt → arrivedAt gap, and derives minutes-per-crow-km, which
// /api/cron/speed-profile aggregates into EtaProfile.
//
// Both terms of that ratio are measured. The previous version divided the
// PREDICTED road distance by the real time, so a wrong circuity assumption was
// laundered into the learned value and pushed later predictions further off.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    // A live account only: a blocked / deleted driver or a revoked session
    // (signed in on another phone) is refused (lib/auth requireActiveDriver).
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload
    const body: any = await req.json().catch(() => ({}))

    await connectDB()
    const existing: any = await Ride.findById(params.id)
      .select('status driverId arrivedAt acceptedAt predictedEtaMin pickupCrowKm pickupLat pickupLng createdAt scheduledAt departureAt hireStartAt afterRideId')
      .lean()
    if (!existing) return withCors({ error: 'Ride not found' }, 404)

    // Only the driver assigned to this ride may mark it arrived. This used to
    // accept any signed-in driver for any ride id.
    if (!existing.driverId || String(existing.driverId) !== String(payload.id)) {
      return withCors({ error: 'This ride is not assigned to you' }, 403)
    }
    // C7 (fix s2): a fix the phone marked as fake GPS.
    const mock = await mockLocationRefusal(payload.id, body)
    if (mock) return withCors(mock, 403)

    // Idempotent. A driver app resumed mid-wait used to show the Arrived action
    // again, and a second call overwrote arrivedAt and recomputed pickup time
    // from acceptedAt to "now" — resetting the rider's waiting clock and feeding
    // an inflated sample into the ETA learner. A repeat is now a no-op.
    if (existing.status === 'arrived') {
      return withCors({
        success: true,
        alreadyArrived: true,
        waitingSec: existing.arrivedAt
          ? Math.max(0, Math.floor((Date.now() - new Date(existing.arrivedAt).getTime()) / 1000))
          : 0,
      })
    }

    // Only a ride that is on its way to pickup can arrive. Without this guard a
    // stray call moved an ongoing, or even completed, ride backwards to arrived.
    if (existing.status !== 'accepted') {
      return withCors({ error: `Cannot mark arrived from status '${existing.status}'` }, 409)
    }

    const arrivedAt = new Date()
    const update: any = { status: 'arrived', arrivedAt }

    // Must actually be at the pickup: within ARRIVE_MAX_M, judged from a fresh
    // location — the app's own fix in this request, or a ping < 2 min old.
    if (existing.pickupLat != null && existing.pickupLng != null) {
      const pickup = { lat: existing.pickupLat, lng: existing.pickupLng }
      const fixes: { lat: number; lng: number }[] = []
      const sent = fixOf(body?.lat, body?.lng)
      if (sent) fixes.push(sent)
      const drv: any = await Driver.findById(payload.id).select('currentLat currentLng locationUpdatedAt').lean()
      const pinged = fixOf(drv?.currentLat, drv?.currentLng)
      const pingFresh = !!pinged && !!drv?.locationUpdatedAt &&
        Date.now() - new Date(drv.locationUpdatedAt).getTime() < ARRIVE_FIX_FRESH_MS
      if (pinged && pingFresh) fixes.push(pinged)
      if (!fixes.length) {
        return withCors({
          error: 'Could not get your location. Turn on location (GPS) and try again at the pickup.',
          code: 'LOCATION_REQUIRED', maxM: ARRIVE_MAX_M,
        }, 409)
      }
      const m = Math.round(Math.min(...fixes.map(f => distanceKm(f, pickup))) * 1000)
      if (m > ARRIVE_MAX_M) {
        return withCors({
          error: `You are ${m} m from the pickup point. Reach within ${ARRIVE_MAX_M} m to mark arrived.`,
          code: 'TOO_FAR_FROM_PICKUP', distanceM: m, distanceKm: +(m / 1000).toFixed(2), maxM: ARRIVE_MAX_M,
        }, 409)
      }
    }

    // B15: only a ride the driver set off for when they accepted measures the
    // pickup. A booking for later (accepted hours ahead) or a ride queued
    // behind another trip (afterRideId: the drive only starts once that trip
    // ends) would teach the ETA model nonsense minutes per km.
    if (existing.acceptedAt && !isScheduledRide(existing) && !existing.afterRideId) {
      const actualMin = (arrivedAt.getTime() - new Date(existing.acceptedAt).getTime()) / 60000
      // Discard nonsense samples (clock skew, a driver who forgot to tap
      // "arrived" for an hour) so they cannot poison the learned profile.
      if (actualMin > 0.5 && actualMin < 120) {
        update.actualPickupMin = +actualMin.toFixed(2)
        if (existing.predictedEtaMin != null) {
          update.etaErrorMin = +(actualMin - existing.predictedEtaMin).toFixed(2)
        }
        // ── The learning signal ──
        // Minutes per CROW km, from two measured quantities: the straight-line
        // distance recorded at accept, and the real elapsed time. Detour and
        // congestion are both folded in, so no circuity constant is assumed and
        // none can feed back into the estimate.
        //
        // The fixed pickup overhead is removed first: it does not scale with
        // distance, so leaving it in would inflate the per-km rate learned from
        // short pickups and deflate it for long ones.
        const crow = existing.pickupCrowKm
        if (crow != null && crow >= 0.2) {
          const travelMin = actualMin - ETA_CONFIG.PICKUP_OVERHEAD_MIN
          if (travelMin > 0) {
            const minPerKm = travelMin / crow
            if (minPerKm >= ETA_CONFIG.MIN_MIN_PER_KM && minPerKm <= ETA_CONFIG.MAX_MIN_PER_KM) {
              update.observedMinPerKm = +minPerKm.toFixed(3)
            }
          }
        }
      }
    }

    // Atomic on status: if two arrive calls race (a double swipe, a retry on a
    // flaky network), exactly one performs the transition and records telemetry.
    const ride: any = await Ride.findOneAndUpdate(
      { _id: params.id, driverId: existing.driverId, status: 'accepted' },
      { $set: update },
      { returnDocument: 'after' },
    )
    if (!ride) {
      // Lost the race to a concurrent call that already moved it to arrived.
      return withCors({ success: true, alreadyArrived: true, waitingSec: 0 })
    }

    // The one notification a rider genuinely needs to see with the app closed:
    // the captain is outside and the waiting clock is about to start.
    pushToUserAsync(ride.riderId, riderMsg(
      { key: 'arrived.title' },
      ride.driverName ? { key: 'arrived.body', params: { name: ride.driverName } } : { key: 'arrived.bodyNoName' },
      { channelId: 'ride_updates', data: { type: 'driver_arrived', rideId: String(ride._id), otp: String(ride.otp || '') } },
    ))

    return withCors({
      success: true,
      waitingSec: 0,
      eta: {
        predictedMin: ride.predictedEtaMin ?? null,
        actualMin: ride.actualPickupMin ?? null,
        errorMin: ride.etaErrorMin ?? null,
      },
    })
  } catch (e: any) {
    console.error('[api/rides/[id]/arrived]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
