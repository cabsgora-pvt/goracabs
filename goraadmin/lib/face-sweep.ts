import Ride from '@/models/Ride'
import FaceVerification from '@/models/FaceVerification'
import { cancelRide } from '@/lib/refunds'
import { pushToUserAsync } from '@/lib/push'

// Resolves pending face checks whose deadline has passed, as no_response.
// Hooked into the face-check poll, the location ping (the foreground service
// keeps pinging even with the UI closed), and POST /api/cron/dispatch.
//
// Fix round s2 (C1): a missed check NEVER cancels a ride and never locks the
// driver any more.
//   • a pickup check (stage 'pickup') → no_response; the driver is asked
//     again, and /start still needs a pass when the app runs the pickup flow;
//   • a mid-trip check left over from the old random check (stage 'midtrip',
//     or no stage with a ride) → no_response + Ride.faceCheckFlag
//     { reason:'no_response', at } for the admin;
//   • a standalone re-verify (no ride) → no_response.

/**
 * The old system cancel of a failed face check, with its refunds and the
 * rider's push. Kept for one case only (lib/face-pickup flow): a pickup
 * mismatch whose ride cannot be sent back to dispatch (lib/redispatch).
 * Never used for a trip in progress.
 */
export async function cancelForFailedFaceCheck(rideId: any): Promise<boolean> {
  try {
    const cur: any = await Ride.findById(rideId).select('status').lean()
    if (!cur || !['pending', 'accepted', 'arrived'].includes(cur.status)) return false
    const out: any = await cancelRide(String(rideId), 'system', 'face_verification_failed')
    if (out?.ride && !out.alreadyCancelled) {
      pushToUserAsync(out.ride.riderId, {
        title: 'Ride cancelled',
        body: 'Your driver could not complete a safety check, so this ride was cancelled. Any amount paid is refunded.',
        channelId: 'ride_updates',
        data: { type: 'ride_cancelled', rideId: String(out.ride._id), cancelledBy: 'system', reason: 'face_verification_failed' },
      })
      return true
    }
  } catch (e) { console.error('[face-sweep] cancel failed', e) }
  return false
}

/** A mid-trip attempt: legacy rows have no stage but carry a ride. */
export function isMidTrip(attempt: any): boolean {
  return attempt?.stage === 'midtrip' || (!attempt?.stage && !!attempt?.rideId)
}

/** Flags a ride for the admin (first flag wins; never cancels). */
export async function flagFaceCheck(rideId: any, reason: 'no_response' | 'mismatch', attemptId?: any, at = new Date()): Promise<void> {
  await Ride.updateOne(
    { _id: rideId, faceCheckFlag: null },
    { $set: { faceCheckFlag: { reason, at, ...(attemptId ? { attemptId: String(attemptId) } : {}) } } },
  ).catch(() => {})
}

async function resolveOverdue(attempts: any[], now: Date): Promise<number> {
  let n = 0
  for (const attempt of attempts) {
    // Claim it so two sweeps never resolve the same attempt twice.
    const claimed = await FaceVerification.findOneAndUpdate(
      { _id: attempt._id, status: 'pending' },
      { $set: { status: 'no_response', respondedAt: now } },
      { returnDocument: 'after' },
    ).lean()
    if (!claimed) continue
    n++
    if (attempt.rideId && isMidTrip(attempt)) await flagFaceCheck(attempt.rideId, 'no_response', attempt._id, now)
  }
  return n
}

export async function sweepOverdueFaceVerification(driverId: string) {
  const now = new Date()
  const overdue = await FaceVerification.find({ driverId, status: 'pending', deadlineAt: { $lt: now } }).lean()
  if (overdue.length === 0) return
  await resolveOverdue(overdue, now)
}

/** Every driver's overdue checks (bounded). Returns how many were resolved. */
export async function sweepAllOverdueFaceVerification(limit = 100): Promise<number> {
  const now = new Date()
  const overdue = await FaceVerification.find({ status: 'pending', deadlineAt: { $lt: now } }).limit(limit).lean()
  if (!overdue.length) return 0
  return resolveOverdue(overdue, now)
}
