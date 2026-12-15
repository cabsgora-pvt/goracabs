export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import FaceVerification from '@/models/FaceVerification'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cosineSimilarity, FACE_MATCH_THRESHOLD } from '@/lib/face-match'
import { cancelForFailedFaceCheck, flagFaceCheck, isMidTrip } from '@/lib/face-sweep'
import { redispatchRide } from '@/lib/redispatch'
import Ride from '@/models/Ride'

export async function OPTIONS() { return corsOptions() }

// POST { attemptId, embedding, photoUrl } → the driver's answer to a face
// check. Match decision is made here, server-side, against the signature
// saved at registration — never from the device's own claim.
//
// Fix round s2 (C1) — a live trip is never cancelled from here:
//   matched                     → { matched:true, score }
//   late (past the deadline)    → no_response; no cancel, no lock →
//                                 { matched:false, late:true }
//   pickup mismatch             → driver locked (faceVerificationRequired,
//                                 reason 'mismatch') and the ride goes back to
//                                 dispatch (lib/redispatch, reason
//                                 'face_mismatch') → { matched:false, reassigned:true }.
//                                 When it cannot (3rd reassignment, a paid
//                                 split share) the old system cancel with its
//                                 refunds → { matched:false, reassigned:false, rideCancelled:true }.
//                                 A ride already started is only flagged.
//   mid-trip mismatch (an attempt from before this change) → driver locked,
//                                 Ride.faceCheckFlag { reason:'mismatch' }, trip goes on.
export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const { attemptId, embedding, photoUrl } = await req.json()
    if (!attemptId) return withCors({ error: 'attemptId required' }, 400)
    if (!Array.isArray(embedding) || embedding.length === 0) {
      return withCors({ error: 'Valid embedding required' }, 400)
    }

    await connectDB()
    const attempt: any = await FaceVerification.findOne({ _id: attemptId, driverId: payload.id })
    if (!attempt) return withCors({ error: 'Verification attempt not found' }, 404)
    if (attempt.status !== 'pending') {
      // Already resolved (e.g. the deadline swept it as no_response just before
      // this request landed) — tell the truth about what happened instead of
      // silently overwriting it.
      return withCors({ matched: attempt.status === 'matched', alreadyResolved: true })
    }
    const now = new Date()
    if (now >= attempt.deadlineAt) {
      // Claimed, so the deadline sweep and this request never both resolve it.
      const late = await FaceVerification.findOneAndUpdate({ _id: attempt._id, status: 'pending' }, { $set: { status: 'no_response', respondedAt: now } })
      if (!late) {
        const cur: any = await FaceVerification.findById(attempt._id).select('status').lean()
        return withCors({ matched: cur?.status === 'matched', alreadyResolved: true })
      }
      // A missed mid-trip check is flagged for the admin; a late pickup check
      // just ends that attempt (the driver is asked again).
      if (attempt.rideId && isMidTrip(attempt)) await flagFaceCheck(attempt.rideId, 'no_response', attempt._id, now)
      return withCors({ matched: false, late: true })
    }

    const driver: any = await Driver.findById(payload.id).select('faceSignature isDemo').lean()
    // C8: a reviewer demo driver is never face-checked — answer success so the
    // app's face screen completes, and never cancel or lock.
    if (driver?.isDemo === true) {
      await FaceVerification.updateOne({ _id: attempt._id, status: 'pending' }, { $set: { status: 'matched', matchScore: 1, respondedAt: now } })
      return withCors({ matched: true, score: 1 })
    }
    if (!driver || !Array.isArray(driver.faceSignature) || driver.faceSignature.length === 0) {
      return withCors({ error: 'No face signature on file — contact support' }, 400)
    }

    const score = cosineSimilarity(embedding, driver.faceSignature)
    const matched = score >= FACE_MATCH_THRESHOLD

    const resolved = await FaceVerification.findOneAndUpdate({ _id: attempt._id, status: 'pending' }, {
      $set: {
        status: matched ? 'matched' : 'mismatch',
        matchScore: score,
        photoUrl,
        respondedAt: now,
      },
    })
    if (!resolved) {
      const cur: any = await FaceVerification.findById(attempt._id).select('status').lean()
      return withCors({ matched: cur?.status === 'matched', alreadyResolved: true })
    }

    if (!matched) {
      await Driver.findByIdAndUpdate(payload.id, { faceVerificationRequired: true, faceVerificationReason: 'mismatch' })
      if (attempt.rideId && attempt.stage === 'pickup') {
        const rd = await redispatchRide(attempt.rideId, payload.id, { by: 'system', reason: 'face_mismatch' })
        if (rd.reassigned) return withCors({ matched: false, score, reassigned: true })
        const cur: any = await Ride.findById(attempt.rideId).select('status driverId').lean()
        // Started meanwhile (or no longer theirs): never cancel a live trip.
        if (cur && cur.status === 'ongoing') {
          await flagFaceCheck(attempt.rideId, 'mismatch', attempt._id, now)
          return withCors({ matched: false, score, reassigned: false })
        }
        if (cur && String(cur.driverId || '') === String(payload.id) && ['accepted', 'arrived'].includes(cur.status)) {
          const cancelled = await cancelForFailedFaceCheck(attempt.rideId)
          return withCors({ matched: false, score, reassigned: false, ...(cancelled ? { rideCancelled: true } : {}) })
        }
        return withCors({ matched: false, score, reassigned: false })
      }
      if (attempt.rideId && isMidTrip(attempt)) await flagFaceCheck(attempt.rideId, 'mismatch', attempt._id, now)
    }

    return withCors({ matched, score })
  } catch (error: any) {
    console.error('[api/rides/driver/face-respond]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
