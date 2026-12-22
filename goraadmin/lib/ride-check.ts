import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import User from '@/models/User'
import { safetySettings } from '@/lib/safety-settings'
import { openReviewTicket } from '@/lib/dispatch'
import { pushToUserAsync, pushToDriverAsync } from '@/lib/push'
import { driverMsg } from '@/lib/driver-i18n'
import { stepRideCheck, checkNeedsReview, RIDE_CHECK, type RideCheckIncident, type RideCheckTrack } from '@/lib/ride-safety-rules'

// ─────────────────────────────────────────────────────────────────────────────
// RideCheck (like Uber RideCheck). Rules: lib/ride-safety-rules.
//
// sweepRideChecks — a step of the dispatch cron (every ~15 s on prod):
//   1. every ongoing taxi / outstation ride (no demo): the driver's last stored
//      fix (Driver.currentLat/Lng, at most 2 min old) is one sample. The ride's
//      rideCheckTrack keeps the closest distance to where the car is heading
//      and where / since when it has stood. A long stop or a deviation pushes
//      the rider "Is everything OK?" and the driver "Are you OK?" and adds a
//      rideChecks entry (rideCheckOpenAt set until the rider answers).
//   2. a check the rider has not answered in ANSWER_WAIT_MIN: the ride is
//      flagged needsReview ('ridecheck_no_answer') with a support ticket —
//      while it is ongoing, or when it ended away from its drop. Nothing is
//      cancelled and no one is called automatically.
//      2026-12-22: only when the rider's app could show the question. Rider
//      apps before 1.8.3 never show it, so every check of theirs used to open
//      a staff ticket (a flood). The rider counts as able to answer when the
//      ride or the account says so (riderCanAnswer): the app sent
//      x-app-version ≥ RIDE_CHECK_MIN_RIDER_APP (Ride.riderAppVersion), or the
//      rider has answered a check / opened a 1.8.3-only screen
//      (User.rideCheckCapableAt, markRideCheckCapable). For any other rider an
//      unanswered check still goes to review when it is a route deviation the
//      captain did not answer 'ok' to, or a long stop the captain did not
//      answer at all (no one answered — not closed silently); the rest are
//      closed with
//      reviewSkipped 'rider_app_cannot_answer' (kept on the ride for the
//      admin). Either side's 'help' still opens a ticket at once.
// Off (settings.rideCheck.enabled false): no new checks; open ones still go
// to review.
//
// answerRideCheck — POST /api/rides/{id}/ride-check: the rider's or the
// driver's 'ok' / 'help'. 'help' flags the ride for review at once (the app
// opens its SOS screen, which raises the SOS alert itself).
// ─────────────────────────────────────────────────────────────────────────────

const RIDE_FIELDS = 'status service tripType outstationPhase multiStops dropLat dropLng stops currentStopIndex isWaitingAtStop driverId riderId riderName driverName isDemo rideCheckTrack rideChecks'
const MAX_PAGES = 20

function fixOf(d: any): { lat: number; lng: number; at: Date } | null {
  if (!d || typeof d.currentLat !== 'number' || typeof d.currentLng !== 'number' || !d.locationUpdatedAt) return null
  return { lat: d.currentLat, lng: d.currentLng, at: new Date(d.locationUpdatedAt) }
}

/** The rider's push for a check. */
export function riderCheckPush(kind: string, rideId: string, checkId: string) {
  return {
    title: 'Is everything OK?',
    body: kind === 'deviation'
      ? 'Your ride seems to be going a different way. Tap to tell us you are OK, or get help.'
      : 'Your ride has been stopped for a while. Tap to tell us you are OK, or get help.',
    channelId: 'ride_updates',
    data: { type: 'ride_check', rideId, checkId, kind },
  }
}

/** The driver's push for a check (the driver app says "ride", never "trip"). */
export function driverCheckPush(kind: string, rideId: string, checkId: string) {
  // English title / body; pushToDriver sends the captain's app language (lib/driver-i18n).
  return driverMsg(
    { key: 'check.title' },
    { key: kind === 'deviation' ? 'check.deviation' : 'check.longStop' },
    { channelId: 'ride_updates', data: { type: 'ride_check', rideId, checkId, kind } },
  )
}

export function describeCheck(c: any): string {
  if (c?.kind === 'deviation') return `Route deviation: ${c.extraKm ?? '?'} km farther from the drop than the closest point`
  return `Long stop: ${c?.stoppedMin ?? '?'} min within 150 m, ${c?.distM != null ? Math.round(c.distM / 100) / 10 : '?'} km from the drop`
}

/** Raises one check (atomic against a second cron run) and tells both sides. */
async function raiseCheck(r: any, track: RideCheckTrack, inc: RideCheckIncident, fix: { lat: number; lng: number }, now: Date): Promise<boolean> {
  const prevLast = r.rideCheckTrack?.lastCheckAt ?? null
  const entry: any = { kind: inc.kind, at: now, lat: fix.lat, lng: fix.lng, distM: inc.distM }
  if (inc.stoppedMin != null) entry.stoppedMin = inc.stoppedMin
  if (inc.extraKm != null) entry.extraKm = inc.extraKm
  const res: any = await Ride.findOneAndUpdate(
    {
      _id: r._id, status: 'ongoing',
      'rideCheckTrack.lastCheckAt': prevLast,
      [`rideChecks.${RIDE_CHECK.MAX_PER_RIDE - 1}`]: { $exists: false },
    },
    { $set: { rideCheckTrack: track, rideCheckOpenAt: now }, $push: { rideChecks: entry } },
    { returnDocument: 'after' },
  ).select('rideChecks').lean()
  if (!res) return false
  const added = res.rideChecks?.[res.rideChecks.length - 1]
  const rideId = String(r._id), checkId = String(added?._id || '')
  pushToUserAsync(r.riderId, riderCheckPush(inc.kind, rideId, checkId))
  if (r.driverId) pushToDriverAsync(r.driverId, driverCheckPush(inc.kind, rideId, checkId))
  console.log(`[ride-check] ${inc.kind} ride=${rideId} check=${checkId} distM=${inc.distM}${inc.stoppedMin != null ? ` stoppedMin=${inc.stoppedMin}` : ''}${inc.extraKm != null ? ` extraKm=${inc.extraKm}` : ''}`)
  return true
}

/** One ride, one sample. Returns 1 when a check was raised. */
export async function evaluateRideCheck(r: any, driver: any, cfg: { enabled: boolean; stopMinutes: number }, now: Date): Promise<number> {
  if (!cfg.enabled) return 0
  const fix = fixOf(driver)
  const step = stepRideCheck({ ride: r, track: r.rideCheckTrack, fix, now, stopMinutes: cfg.stopMinutes, checks: r.rideChecks })
  if (step.incident && fix) return (await raiseCheck(r, step.track, step.incident, fix, now)) ? 1 : 0
  if (step.changed) {
    // Guarded like a raise, so a stale sample never wipes a check's lastCheckAt.
    await Ride.updateOne(
      { _id: r._id, status: 'ongoing', 'rideCheckTrack.lastCheckAt': r.rideCheckTrack?.lastCheckAt ?? null },
      { $set: { rideCheckTrack: step.track } },
    )
  }
  return 0
}

/** The first rider app that shows "Is everything OK?" (gora_user 1.8.3+27). */
export const RIDE_CHECK_MIN_RIDER_APP = '1.8.3'

/** "1.8.3" / "1.8.3+27" → [1, 8, 3]; null when it is not a version. */
function versionParts(v: any): number[] | null {
  const m = /^(\d{1,4})\.(\d{1,4})(?:\.(\d{1,4}))?(?:\+\d{1,6})?$/.exec(String(v ?? '').trim())
  return m ? [Number(m[1]), Number(m[2]), Number(m[3] || 0)] : null
}

/** True when version `v` is `min` or newer. */
export function versionAtLeast(v: any, min: string): boolean {
  const a = versionParts(v), b = versionParts(min)
  if (!a || !b) return false
  for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] > b[i]
  return true
}

/** The app's x-app-version header ("1.8.4" or "1.8.4+28"), or null. */
export function appVersionOf(req: { headers: { get(name: string): string | null } }): string | null {
  const v = String(req.headers.get('x-app-version') || '').trim()
  return versionParts(v) ? v.slice(0, 20) : null
}

/** Stamps User.rideCheckCapableAt once: this rider's app can answer a check. */
export async function markRideCheckCapable(userId: any, now: Date = new Date()): Promise<void> {
  if (!userId || !mongoose.isValidObjectId(String(userId))) return
  await User.updateOne({ _id: userId, rideCheckCapableAt: null }, { $set: { rideCheckCapableAt: now } }).catch(() => {})
}

/**
 * A rider request on a 1.8.3+ path: with x-app-version, recorded on the
 * account (and the ride, when given) — best-effort, never throws.
 */
export async function noteRiderApp(req: { headers: { get(name: string): string | null } }, userId: any, ride?: any): Promise<void> {
  try {
    const v = appVersionOf(req)
    if (!v) return
    if (ride?._id) {
      // The rider's 3 s poll: once per ride (and per app update).
      if (ride.riderAppVersion === v) return
      await Ride.updateOne({ _id: ride._id }, { $set: { riderAppVersion: v } })
    }
    if (versionAtLeast(v, RIDE_CHECK_MIN_RIDER_APP)) await markRideCheckCapable(userId)
  } catch { /* best-effort */ }
}

/** Could this ride's rider see the RideCheck question? (see the header) */
export function riderCanAnswer(ride: any, user: any): boolean {
  return versionAtLeast(ride?.riderAppVersion, RIDE_CHECK_MIN_RIDER_APP) || !!user?.rideCheckCapableAt
}

/**
 * An unanswered check goes to review: always when the rider could have
 * answered; otherwise a route deviation the captain did not call 'ok', or a
 * long stop the captain did not answer at all (nobody in the car said
 * anything — never closed silently; 2026-12-22 review).
 */
export function unansweredNeedsTicket(c: any, riderCould: boolean): boolean {
  if (riderCould) return true
  if (c?.kind === 'deviation') return c?.driverAnswer !== 'ok'
  return !c?.driverAnswer
}

/** Checks the rider left unanswered → admin review. Returns how many. */
export async function escalateUnansweredChecks(limit = 50, now: Date = new Date()): Promise<number> {
  const due = new Date(now.getTime() - RIDE_CHECK.ANSWER_WAIT_MIN * 60_000)
  const rows: any[] = await Ride.find({ rideCheckOpenAt: { $lte: due } })
    .select('status riderId riderName driverId needsReview endedAwayFromDrop rideChecks rideCheckOpenAt riderAppVersion')
    .limit(limit).lean()
  let n = 0
  for (const r of rows) {
    try {
      // Ended normally at the drop before the wait was up: nothing to review.
      const review = r.status === 'ongoing' || (r.status === 'completed' && !!r.endedAwayFromDrop)
      const u: any = r.riderId ? await User.findById(r.riderId).select('rideCheckCapableAt').lean() : null
      const riderCould = riderCanAnswer(r, u)
      for (const c of (r.rideChecks || [])) {
        if (!checkNeedsReview(c, now)) continue
        const ticket = unansweredNeedsTicket(c, riderCould)
        const res = await Ride.updateOne(
          { _id: r._id, rideChecks: { $elemMatch: { _id: c._id, riderAnswer: null, reviewAt: null } } },
          { $set: { 'rideChecks.$.reviewAt': now, ...(ticket ? {} : { 'rideChecks.$.reviewSkipped': 'rider_app_cannot_answer' }) } },
        )
        if (!res.modifiedCount || !review || !ticket) continue
        await Ride.updateOne({ _id: r._id, needsReview: { $ne: true } },
          { $set: { needsReview: true, needsReviewAt: now, reviewReason: 'ridecheck_no_answer' } })
        await openReviewTicket(r, 'RideCheck: the rider did not answer "Is everything OK?"',
          `${describeCheck(c)} at ${new Date(c.at).toISOString()}. The rider did not answer within ${RIDE_CHECK.ANSWER_WAIT_MIN} min `
          + `(driver: ${c.driverAnswer || 'no answer'}). Ride ${r.status}. Call the rider, then resolve the review.`)
        n++
      }
      await Ride.updateOne({ _id: r._id, rideCheckOpenAt: r.rideCheckOpenAt }, { $unset: { rideCheckOpenAt: 1 } })
    } catch (e) { console.error('[ride-check] escalation failed', e) }
  }
  return n
}

/** The cron step: escalations first, then one sample of every ongoing ride. */
export async function sweepRideChecks(limit = 300, now: Date = new Date()): Promise<number> {
  let n = await escalateUnansweredChecks(50, now)
  const cfg = (await safetySettings()).rideCheck
  if (!cfg.enabled) return n
  const base: any = { status: 'ongoing', service: { $in: ['taxi', 'outstation'] }, isDemo: { $ne: true }, driverId: { $ne: null } }
  let after: any = null
  for (let page = 0; page < MAX_PAGES; page++) {
    const rows: any[] = await Ride.find(after ? { ...base, _id: { $gt: after } } : base)
      .sort({ _id: 1 }).select(RIDE_FIELDS).limit(limit).lean()
    if (!rows.length) break
    after = rows[rows.length - 1]._id
    const ids = Array.from(new Set(rows.map(r => String(r.driverId))))
    const drivers: any[] = await Driver.find({ _id: { $in: ids } }).select('currentLat currentLng locationUpdatedAt').lean()
    const byId = new Map(drivers.map(d => [String(d._id), d]))
    for (const r of rows) {
      try { n += await evaluateRideCheck(r, byId.get(String(r.driverId)), cfg, now) } catch (e) { console.error('[ride-check] ride failed', String(r._id), e) }
    }
    if (rows.length < limit) break
  }
  return n
}

export type RideCheckAnswer = 'ok' | 'help'

/**
 * The rider's or the driver's answer to a check. 'help' is final (a later
 * 'ok' does not undo it). Returns the stored check, or an error to send back.
 */
export async function answerRideCheck(rideId: string, checkId: string, side: 'rider' | 'driver', answer: RideCheckAnswer, now: Date = new Date()):
  Promise<{ ok: true; check: { id: string; kind: string; answer: string } } | { ok: false; status: number; error: string; code: string }> {
  if (!mongoose.isValidObjectId(checkId)) return { ok: false, status: 404, error: 'This check is not on this ride', code: 'CHECK_NOT_FOUND' }
  const field = side === 'rider' ? 'riderAnswer' : 'driverAnswer'
  const set: any = { [`rideChecks.$.${field}`]: answer, [`rideChecks.$.${field}edAt`]: now }
  const res: any = await Ride.findOneAndUpdate(
    { _id: rideId, rideChecks: { $elemMatch: { _id: checkId, [field]: { $ne: 'help' } } } },
    { $set: set, ...(side === 'rider' ? { $unset: { rideCheckOpenAt: 1 } } : {}) },
    { returnDocument: 'after' },
  ).select('riderId riderName driverId driverName status needsReview rideChecks').lean()
  const after: any = res || await Ride.findById(rideId).select('rideChecks').lean()
  const c = (after?.rideChecks || []).find((x: any) => String(x._id) === String(checkId))
  if (!c) return { ok: false, status: 404, error: 'This check is not on this ride', code: 'CHECK_NOT_FOUND' }
  // A rider who answers has an app that shows the question (item 17).
  if (res && side === 'rider') await markRideCheckCapable(res.riderId, now)
  if (res && answer === 'help') {
    await Ride.updateOne({ _id: res._id }, {
      $set: { needsReview: true, reviewReason: `ridecheck_help_${side}`, ...(res.needsReview ? {} : { needsReviewAt: now }) },
    })
    await openReviewTicket(res, `RideCheck: the ${side} asked for help`,
      `${describeCheck(c)} at ${new Date(c.at).toISOString()}. The ${side} (${side === 'rider' ? res.riderName || 'rider' : res.driverName || 'driver'}) `
      + `answered "Get help" — their SOS screen is open. Ride ${res.status}. Call them now.`, 'high')
    console.log(`[ride-check] help from ${side} ride=${rideId} check=${checkId}`)
  }
  return { ok: true, check: { id: String(c._id), kind: String(c.kind || ''), answer: String(c[field] || answer) } }
}
