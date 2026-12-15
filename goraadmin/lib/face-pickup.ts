// ─────────────────────────────────────────────────────────────────────────────
// Face check at pickup (fix round s2, C1).
//
// The check moved from a random moment DURING the trip (which cancelled live
// trips on a missed prompt) to the pickup, before the trip starts:
//   GET  /rides/driver/face-check?rideId&stage=pickup  → required? attempt
//   POST /rides/driver/face-respond                     → matched / mismatch
//   POST /rides/{id}/start                              → needs a pass when the
//        app sends faceFlow:'pickup' or settings.faceCheck.enforceAtStart
//
// "Passed" for a ride = a matched pickup check for THIS ride by THIS driver,
// or (settings.faceCheck.minGapMinutes > 0) any matched check by this driver
// within that many minutes ("recent").
// ─────────────────────────────────────────────────────────────────────────────
import FaceVerification from '@/models/FaceVerification'
import { safetySettings, type SafetySettings } from './safety-settings'

export const PICKUP_DEADLINE_SEC = 120
export const FACE_CHECK_REQUIRED = 'FACE_CHECK_REQUIRED'

export type PickupPass = { verified: true; skipped?: 'recent' } | null

/** Has this driver passed the pickup check for this ride (or recently enough)? */
export async function pickupFacePass(driverId: any, rideId: any, s?: SafetySettings): Promise<PickupPass> {
  const own = await FaceVerification.exists({ driverId, rideId, stage: 'pickup', status: 'matched' })
  if (own) return { verified: true }
  const gap = (s || (await safetySettings())).faceCheck.minGapMinutes
  if (gap > 0) {
    const since = new Date(Date.now() - gap * 60_000)
    const recent = await FaceVerification.exists({
      driverId, status: 'matched',
      $or: [{ respondedAt: { $gte: since } }, { respondedAt: null, updatedAt: { $gte: since } }],
    })
    if (recent) return { verified: true, skipped: 'recent' }
  }
  return null
}

/** The open (pending, not overdue) pickup attempt for this ride, if any. */
export async function openPickupAttempt(driverId: any, rideId: any, now = new Date()): Promise<any | null> {
  return FaceVerification.findOne({
    driverId, rideId, stage: 'pickup', status: 'pending', deadlineAt: { $gt: now },
  }).sort({ createdAt: -1 }).lean()
}

/**
 * Pickup attempts of this ride that ran out: no_response, nothing else (no
 * lock, no cancel — the driver is simply asked again).
 */
export async function expirePickupAttempts(driverId: any, rideId: any, now = new Date()): Promise<void> {
  await FaceVerification.updateMany(
    { driverId, rideId, stage: 'pickup', status: 'pending', deadlineAt: { $lte: now } },
    { $set: { status: 'no_response', respondedAt: now } },
  )
}
