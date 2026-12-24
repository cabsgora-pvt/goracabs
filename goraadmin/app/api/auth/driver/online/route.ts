export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth, requireActiveDriver } from '@/lib/auth'
import { holdOf, holdMessage } from '@/lib/account-hold'
import { maybeAutoSwitchZone } from '@/lib/zone-auto'
import { isTeleport } from '@/lib/geo-guard'
import { vehicleOnlineProblem } from '@/lib/driver-vehicles'
import { onlinePlanProblem, onlineWalletProblem, walletBlockProblem } from '@/lib/driver-gates'
import { withCors, corsOptions } from '@/lib/cors'
import { mockLocationRefusal } from '@/lib/mock-location'
import { expiredDocsRefusal } from '@/lib/doc-expiry'
import { cancelLimitRefusal } from '@/lib/cancel-limit'
import { busyRideFilter, cachedGlobalSettings } from '@/lib/dispatch'
import Ride from '@/models/Ride'

export async function OPTIONS() { return corsOptions() }

export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const body: any = await req.json().catch(() => ({} as any))
    const { isOnline, lat, lng } = body || {}
    // Going online needs a live account (not blocked / deleted, session not
    // revoked). Going offline works except during a trip (C6, below).
    if (isOnline) {
      const act = await requireActiveDriver(req)
      if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    }
    await connectDB()

    // C6: no going offline in the middle of a trip — a ride the driver is on
    // or about to start (lib/dispatch busyRideFilter: arrived / ongoing, or
    // accepted and due within the hour; a booking accepted for tomorrow does
    // not keep anyone online). The stale-location sweep and the admin are not
    // affected; neither is logout.
    if (!isOnline) {
      const live: any = await Ride.findOne({ driverId: payload.id, ...busyRideFilter() }).select('_id status').lean()
      if (live) {
        return withCors({
          error: 'You have a ride in progress. Finish or cancel it before going offline.',
          code: 'ACTIVE_RIDE', rideId: String(live._id),
        }, 409)
      }
    }

    // A client could skip the app's own lock screen — this is the real gate.
    if (isOnline) {
      // C7: a fake-GPS fix while going online.
      const mock = await mockLocationRefusal(payload.id, body)
      if (mock) return withCors(mock, 403)
      const existing: any = await Driver.findById(payload.id).select('faceVerificationRequired faceVerificationReason accountHold status isDemo').lean()
      if (existing?.accountHold?.active) {
        const hold = holdOf(existing)
        return withCors({ error: holdMessage(hold), accountHold: true, holdKind: hold.kind, holdReason: hold.reason }, 403)
      }
      // Reviewer demo drivers (C8) are not face-gated.
      if (existing?.faceVerificationRequired && existing.isDemo !== true) {
        return withCors({
          error: 'Face verification required before going online',
          faceVerificationRequired: true,
          faceVerificationReason: existing.faceVerificationReason || 'mismatch',
        }, 403)
      }
      // The active vehicle must be approved by an admin (409 VEHICLE_NOT_APPROVED
      // {reviewStatus}); shift taxis: a car is driven by one person at a time,
      // and a borrowed car needs its owner's share to still be in place
      // (lib/driver-vehicles vehicleOnlineProblem).
      const vd: any = await Driver.findById(payload.id).select('vehicles activeVehicleId vehicleRegistrationNumber vehicleNumber').lean()
      const vp = vd ? await vehicleOnlineProblem(vd) : null
      if (vp) return withCors({ error: vp.error, code: vp.code, ...(vp.reviewStatus ? { reviewStatus: vp.reviewStatus } : {}) }, 409)
      // Admin rules (lib/driver-gates): Captain Pass / commission modes, and a
      // wallet that covers at least one of the driver's services.
      const gd: any = await Driver.findById(payload.id)
        .select('walletBalance activeService driverOnly allowTaxi acceptsTaxi acceptsRental allowRental acceptsOutstation allowOutstation acceptsDelivery allowDelivery acceptsHireDriver allowHireDriver subscriptionActive subscriptionExpiresAt zoneId subscriptionZoneId')
        .lean()
      const pp = gd ? await onlinePlanProblem(gd) : null
      if (pp) return withCors(pp, 409)
      const wp = gd ? await onlineWalletProblem(gd) : null
      if (wp) return withCors(wp, 409)
      // B7: below the wallet block no ride can be accepted — not online either.
      const wb = gd ? walletBlockProblem(gd, await cachedGlobalSettings()) : null
      if (wb) return withCors(wb, 409)
      // C8: an expired document keeps the driver offline (drivers.blockOnExpiredDocs).
      const ex = await expiredDocsRefusal(payload.id)
      if (ex) return withCors(ex, 409)
      // Batch D8: today's driver-cancel limit (drivers.maxCancelsPerDay).
      const cl = await cancelLimitRefusal(payload.id)
      if (cl) return withCors(cl, 409)
    }

    const update: any = { isOnline: !!isOnline }
    // Stamp freshness here too. The ETA engine and dispatch both require a
    // recent locationUpdatedAt, so without this a driver who just tapped
    // "go online" stays invisible until their first 15s location push.
    // Only a real fix while going online counts. Driver app builds before
    // 1.1.2 send 0,0 when going offline, which parked the driver in the
    // Atlantic with a fresh timestamp.
    const la = Number(lat), ln = Number(lng)
    const realFix = isOnline && lat != null && lng != null && Number.isFinite(la) && Number.isFinite(ln)
      && !(la === 0 && ln === 0) && Math.abs(la) <= 90 && Math.abs(ln) <= 180
    // A fix that jumps impossibly far from the last one is not stored (going
    // online still works) — same guard as auth/driver/location.
    let jump = false
    if (realFix) {
      const prev: any = await Driver.findById(payload.id).select('currentLat currentLng locationUpdatedAt').lean()
      jump = isTeleport(prev, la, ln)
    }
    if (realFix && !jump) {
      update.currentLat = la
      update.currentLng = ln
      update.locationUpdatedAt = new Date()
    }

    // The driver's own choice replaces an automatic offline (lib/dispatch
    // STALE_ONLINE): a later ping does not bring back one who went offline.
    const driver: any = await Driver.findByIdAndUpdate(payload.id, { $set: update, $unset: { autoOfflineAt: 1 } }, { returnDocument: 'after' }).lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    const zoneChangedTo = realFix && !jump ? await maybeAutoSwitchZone(String(driver._id), la, ln).catch(() => null) : null

    return withCors({ success: true, isOnline: driver.isOnline, ...(zoneChangedTo ? { zoneChangedTo } : {}) })
  } catch (e: any) {
    console.error('[api/auth/driver/online]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
