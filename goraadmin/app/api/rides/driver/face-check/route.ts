export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import FaceVerification from '@/models/FaceVerification'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { sweepOverdueFaceVerification } from '@/lib/face-sweep'
import { pickupFacePass, openPickupAttempt, expirePickupAttempts, PICKUP_DEADLINE_SEC } from '@/lib/face-pickup'

export async function OPTIONS() { return corsOptions() }

// GET /api/rides/driver/face-check?rideId=X&stage=pickup   (fix round s2, C1)
//
// stage=pickup — the ride is accepted / arrived and this driver is its driver:
//   { required:false, verified:true }                     passed for this ride
//                                                          (or a demo ride)
//   { required:false, verified:true, skipped:'recent' }   passed another check
//                                                          within faceCheck.minGapMinutes
//   { required:true, attemptId, deadlineSec }             an open attempt, or a
//                                                          new one (120 s to answer)
// An attempt that ran out is marked no_response (no lock, no cancel) and a new
// one is made.
//
// Without stage (driver apps up to 1.6.8 poll this during the trip): always
// { required:false }. The random mid-trip check is gone — nothing during a
// trip can cancel it any more. A mid-trip attempt left over from before is
// resolved by lib/face-sweep (flag only).
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const sp = req.nextUrl.searchParams
    const rideId = sp.get('rideId')
    if (!rideId) return withCors({ error: 'rideId required', code: 'RIDE_ID_REQUIRED' }, 400)
    if (!mongoose.isValidObjectId(rideId)) return withCors({ error: 'Ride not found' }, 404)
    const stage = sp.get('stage')

    await connectDB()
    const ride: any = await Ride.findOne({ _id: rideId, driverId: payload.id }).select('_id status isDemo').lean()
    if (!ride) return withCors({ error: 'Ride not found' }, 404)

    if (stage !== 'pickup') {
      // Old apps: resolve anything overdue (flag only), never ask.
      await sweepOverdueFaceVerification(String(payload.id)).catch(() => {})
      return withCors({ required: false })
    }

    // Started, ended or back in dispatch: nothing to check at a pickup.
    if (!['accepted', 'arrived'].includes(ride.status)) return withCors({ required: false })
    // C8 reviewer demo rides get no face checks.
    if (ride.isDemo === true) return withCors({ required: false, verified: true })

    const pass = await pickupFacePass(payload.id, ride._id)
    if (pass) return withCors({ required: false, ...pass })

    const now = new Date()
    const open = await openPickupAttempt(payload.id, ride._id, now)
    if (open) {
      const deadlineSec = Math.max(1, Math.round((new Date(open.deadlineAt).getTime() - now.getTime()) / 1000))
      return withCors({ required: true, attemptId: String(open._id), deadlineSec })
    }
    await expirePickupAttempts(payload.id, ride._id, now)
    const attempt = await FaceVerification.create({
      driverId: payload.id,
      rideId: ride._id,
      stage: 'pickup',
      status: 'pending',
      triggeredAt: now,
      deadlineAt: new Date(now.getTime() + PICKUP_DEADLINE_SEC * 1000),
    })
    return withCors({ required: true, attemptId: String(attempt._id), deadlineSec: PICKUP_DEADLINE_SEC })
  } catch (error: any) {
    console.error('[api/rides/driver/face-check]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
