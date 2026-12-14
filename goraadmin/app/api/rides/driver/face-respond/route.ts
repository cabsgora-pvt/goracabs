export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import FaceVerification from '@/models/FaceVerification'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cosineSimilarity, FACE_MATCH_THRESHOLD } from '@/lib/face-match'
import { cancelForFailedFaceCheck } from '@/lib/face-sweep'

export async function OPTIONS() { return corsOptions() }

// POST { attemptId, embedding, photoUrl } → the driver's answer to a
// mid-ride face-check. Match decision is made here, server-side, against the
// signature saved at registration — never from the device's own claim.
// A failed check cancels the ride through cancelRide (lib/face-sweep), like
// the deadline sweep: refunds, cancel bookkeeping and the rider's push.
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
      if (attempt.rideId) await cancelForFailedFaceCheck(attempt.rideId)
      await Driver.findByIdAndUpdate(payload.id, { faceVerificationRequired: true, faceVerificationReason: 'no_response' })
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
      if (attempt.rideId) await cancelForFailedFaceCheck(attempt.rideId)
      await Driver.findByIdAndUpdate(payload.id, { faceVerificationRequired: true, faceVerificationReason: 'mismatch' })
    }

    return withCors({ matched, score })
  } catch (error: any) {
    console.error('[api/rides/driver/face-respond]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
