export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { checkRideOtp } from '@/lib/ride-otp'
import Driver from '@/models/Driver'
import { distanceKm } from '@/lib/geo'
import { mockLocationRefusal } from '@/lib/mock-location'
import { pickupFacePass, FACE_CHECK_REQUIRED } from '@/lib/face-pickup'
import { safetySettings } from '@/lib/safety-settings'
import { pushToUserAsync } from '@/lib/push'
import { riderMsg } from '@/lib/rider-i18n'
import { autoShareRideAsync } from '@/lib/trip-share'

export async function OPTIONS() { return corsOptions() }

/** C3: a trip starts only this close to the pickup (metres)… */
const START_MAX_M = 200
/** …judged from a driver location ping at most this old (or the request's own fix). */
const START_FIX_FRESH_MS = 120_000

function fixOf(lat: unknown, lng: unknown): { lat: number; lng: number } | null {
  const a = typeof lat === 'string' ? Number(lat) : lat
  const b = typeof lng === 'string' ? Number(lng) : lng
  if (typeof a !== 'number' || typeof b !== 'number' || !Number.isFinite(a) || !Number.isFinite(b)) return null
  if (Math.abs(a) > 90 || Math.abs(b) > 180 || (a === 0 && b === 0)) return null
  return { lat: a, lng: b }
}

// POST { otp, faceFlow?, mocked?, lat?, lng? } → start ride if OTP matches
//
// Fix round s2, in this order after the ride / driver checks:
//   C7  mocked:true                                → 403 MOCK_LOCATION
//   C3  from 'accepted': the driver must be within START_MAX_M of the pickup
//       (last ping ≤ 2 min old, or the fix sent with this request; the nearer
//       counts) → else 409 NOT_AT_PICKUP { distanceM }. Starting from
//       'accepted' also stamps arrivedAt. From 'arrived': unchanged.
//   C1  faceFlow:'pickup' (new apps) or settings.faceCheck.enforceAtStart:
//       a passed pickup face check (lib/face-pickup) → else 409 FACE_CHECK_REQUIRED
//   then the OTP, as before. The rider gets a "trip started" push (C10).
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    // A live account only: a blocked / deleted driver or a revoked session
    // (signed in on another phone) is refused (lib/auth requireActiveDriver).
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload

    const body: any = await req.json().catch(() => ({}))
    const { otp } = body || {}
    await connectDB()
    const ride: any = await Ride.findById(params.id)
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    // Only the assigned driver, and only before the trip has started.
    if (!ride.driverId || String(ride.driverId) !== String(payload.id)) {
      return withCors({ error: 'Not your ride' }, 403)
    }
    // A repeat of a start that went through but whose answer was lost.
    if (ride.status === 'ongoing') return withCors({ success: true, repeated: true })
    if (!['accepted', 'arrived'].includes(ride.status)) {
      return withCors({ error: `Ride cannot be started (status: ${ride.status})` }, 400)
    }

    // C7: fake GPS.
    const mock = await mockLocationRefusal(payload.id, body)
    if (mock) return withCors(mock, 403)

    // C3: only at the pickup (a driver who never tapped "Arrived").
    let stampArrived = false
    if (ride.status === 'accepted' && ride.pickupLat != null && ride.pickupLng != null) {
      const pickup = { lat: ride.pickupLat, lng: ride.pickupLng }
      const fixes: { lat: number; lng: number }[] = []
      const sent = fixOf(body?.lat, body?.lng)
      if (sent) fixes.push(sent)
      const drv: any = await Driver.findById(payload.id).select('currentLat currentLng locationUpdatedAt').lean()
      const pinged = fixOf(drv?.currentLat, drv?.currentLng)
      if (pinged && drv?.locationUpdatedAt && Date.now() - new Date(drv.locationUpdatedAt).getTime() <= START_FIX_FRESH_MS) fixes.push(pinged)
      if (!fixes.length) {
        return withCors({
          error: 'Could not get your location. Turn on location (GPS) and start the trip at the pickup point.',
          code: 'NOT_AT_PICKUP', distanceM: null, maxM: START_MAX_M,
        }, 409)
      }
      const m = Math.round(Math.min(...fixes.map(f => distanceKm(f, pickup))) * 1000)
      if (m > START_MAX_M) {
        return withCors({
          error: `You are ${m} m from the pickup point. Start the trip at the pickup (within ${START_MAX_M} m).`,
          code: 'NOT_AT_PICKUP', distanceM: m, maxM: START_MAX_M,
        }, 409)
      }
      stampArrived = !ride.arrivedAt
    }

    // C1: the pickup face check, for apps that run it (or when the admin enforces it).
    if (ride.isDemo !== true) {
      const s = await safetySettings()
      if (body?.faceFlow === 'pickup' || s.faceCheck.enforceAtStart) {
        const pass = await pickupFacePass(payload.id, ride._id, s)
        if (!pass) {
          return withCors({ error: 'Complete the face check before starting the trip.', code: FACE_CHECK_REQUIRED }, 409)
        }
      }
    }
    if (!ride.otp) return withCors({ error: 'This ride has no OTP. Please contact support.', code: 'OTP_MISSING' }, 409)
    if (ride.otpLocked) {
      return withCors({ error: 'Too many wrong OTPs — this code is locked. Ask the customer to contact support.', code: 'OTP_LOCKED', otpLocked: true }, 423)
    }

    // Attempt-limited, race-safe check (lib/ride-otp.ts).
    const chk = await checkRideOtp(ride._id, 'otp', otp, String(payload.id))
    if (!chk.ok) {
      const { status, ok: _ok, ...body } = chk as any
      return withCors({ ...body, ...(chk.code === 'OTP_LOCKED' ? { otpLocked: true } : {}) }, status)
    }

    // Atomic on status, so two correct starts cannot both run.
    const started = await Ride.findOneAndUpdate(
      // unreachableCancelAt: the rider reported the driver unreachable and the
      // ride is being cancelled (rides/{id}/report-issue) — it must not start.
      { _id: ride._id, driverId: ride.driverId, status: { $in: ['accepted', 'arrived'] }, unreachableCancelAt: null },
      { $set: { status: 'ongoing', startedAt: new Date(), ...(stampArrived ? { arrivedAt: new Date() } : {}), ...(ride.service === 'outstation' ? { outstationPhase: 'enroute' } : {}) } },
      { returnDocument: 'after' },
    ).select('_id').lean()
    if (!started) {
      const now: any = await Ride.findById(ride._id).select('status unreachableCancelAt').lean()
      if (now?.status === 'cancelled' || now?.unreachableCancelAt) {
        return withCors({ error: 'This ride was cancelled', code: 'RIDE_CANCELLED' }, 409)
      }
      return withCors({ success: true, repeated: true })
    }
    // C10: the rider's "trip started" push.
    pushToUserAsync(ride.riderId, riderMsg({ key: 'start.title' }, { key: 'start.body' }, {
      channelId: 'ride_updates',
      data: { type: 'ride_started', rideId: String(ride._id) },
    }))
    // The rider's "Share my rides automatically" (lib/trip-share): the live
    // link to their trusted contacts, in the background.
    autoShareRideAsync(ride._id)
    return withCors({ success: true })
  } catch (e: any) {
    console.error('[api/rides/[id]/start]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
