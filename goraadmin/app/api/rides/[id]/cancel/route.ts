export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { withCors, corsOptions } from '@/lib/cors'
import { pushToUserAsync, pushToDriverAsync } from '@/lib/push'
import { riderMsg } from '@/lib/rider-i18n'
import { driverMsg } from '@/lib/driver-i18n'
import { guardRideActor, guardAdmin } from '@/lib/admin-guard'
import { cancelRide } from '@/lib/refunds'
import { redispatchRide } from '@/lib/redispatch'
import { enforceCancelLimit } from '@/lib/cancel-limit'
import { requireRider, requireDriverAuth, requireAdmin, requireRiderSession } from '@/lib/auth'

export async function OPTIONS() { return corsOptions() }

// POST { cancelledBy, reason } → cancel ride
//
// Now applies the per-service cancellationFee that admin has always been able
// to configure but which nothing ever read: a rider cancelling after a driver
// had already accepted and started driving to them cost them nothing, and the
// driver was compensated nothing.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const { cancelledBy, reason } = await req.json().catch(() => ({} as any))
    await connectDB()

    // Only this ride's rider, its assigned driver, or an admin may act on it.
    const _r: any = await Ride.findById(params.id).select('riderId driverId driverCancels status').lean()
    if (!_r) return withCors({ error: 'Ride not found' }, 404)
    const _denied = guardRideActor(req, _r)
    if (_denied) {
      // C5: a repeat of this driver's cancel that already sent the ride back
      // to dispatch (they are no longer its driver) — answer as before.
      const d0 = requireDriverAuth(req) as any
      if (d0?.id && (_r.driverCancels || []).some((e: any) => e?.by === 'driver' && String(e.driverId) === String(d0.id))) {
        return withCors({ success: true, alreadyCancelled: true, reassigned: true, cancellationFee: 0, refundedAmount: 0 })
      }
      const j: any = await _denied.json()
      return withCors(_denied.status === 403 ? { ...j, code: 'NOT_PARTICIPANT' } : j, _denied.status)
    }

    // Who cancelled decides the fee and the refund, so it comes from the
    // caller's token, never from the body: a rider sending cancelledBy:'admin'
    // used to skip the fee (and would now get a full prepaid refund too).
    const asDriver = requireDriverAuth(req) as any
    // A rider whose session was revoked (logged out, blocked) is not the rider.
    const asUser = (await requireRiderSession(req)) as any
    const asAdmin = (await requireAdmin(req)) as any
    let by: string
    if (asDriver?.id && _r.driverId && String(_r.driverId) === String(asDriver.id)) by = 'driver'
    else if (asUser?.id && _r.riderId && String(_r.riderId) === String(asUser.id)) by = 'rider'
    else if (asAdmin) {
      // An admin / system cancel: guardAdmin re-checks the session (a logged-out
      // token is refused) and writes the audit row.
      const denied = await guardAdmin(req)
      if (denied) return withCors({ error: 'Unauthorized' }, 401)
      by = ['admin', 'system'].includes(String(cancelledBy)) ? String(cancelledBy) : 'admin'
    }
    else if (!asUser && requireRider(req)) return withCors({ error: 'Your session has ended. Please sign in again.', code: 'SESSION_REVOKED' }, 401)
    else return withCors({ error: 'Not a participant in this ride', code: 'NOT_PARTICIPANT' }, 403)

    // C5: a driver dropping a ride before the trip (accepted / arrived) sends it
    // back to dispatch instead of cancelling the rider's booking (lib/redispatch;
    // counted on the driver like a cancel; no fee, no refund — the ride is
    // still on). Not possible (switch off, 3rd reassignment, paid split share…)
    // → the normal cancel below.
    if (by === 'driver' && ['accepted', 'arrived'].includes(_r.status)) {
      const rd = await redispatchRide(params.id, asDriver.id, { by: 'driver', reason: String(reason || '').trim() || 'driver_cancelled' })
      if (rd.reassigned) {
        const cl = await cancelLimitAfter(asDriver.id)
        return withCors({ success: true, reassigned: true, cancellationFee: 0, refundedAmount: 0, ...cl })
      }
    }

    const out = await cancelRide(params.id, by, reason)
    if (out.error) return withCors({ error: out.error, ...(out.code ? { code: out.code } : {}) }, out.status || 400)
    if (out.alreadyCancelled) return withCors({ success: true, alreadyCancelled: true })
    const { ride, cancellationFee, review, refundedAmount } = out

    // Notify whoever did NOT press cancel. A driver already driving to a pickup
    // is the case that matters — without this they find out by watching the
    // ride vanish from a poll, or not at all if the screen is backgrounded.
    if (by === 'rider') {
      if (ride.driverId) {
        pushToDriverAsync(ride.driverId, driverMsg(
          { key: 'cancel.title' },
          reason ? { key: 'cancel.byRiderReason', params: { reason } } : { key: 'cancel.byRider' },
          { channelId: 'ride_updates', data: { type: 'ride_cancelled', rideId: String(ride._id), cancelledBy: 'rider' } },
        ))
      }
    } else {
      pushToUserAsync(ride.riderId, riderMsg(
        { key: 'cancel.title' },
        reason ? { key: 'cancel.bodyReason', params: { reason } } : { key: 'cancel.body' },
        { channelId: 'ride_updates', data: { type: 'ride_cancelled', rideId: String(ride._id), cancelledBy: String(by) } },
      ))
    }

    const cl = by === 'driver' && ride.driverId ? await cancelLimitAfter(ride.driverId) : {}
    return withCors({ success: true, cancellationFee, refundedAmount, ...cl, ...(ride.cancellationFeeUncollected ? { cancellationFeeUncollected: ride.cancellationFeeUncollected } : {}), ...(review ? { refundReview: review } : {}) })
  } catch (e: any) {
    console.error('[api/rides/[id]/cancel]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

/**
 * Batch D8: after a driver cancel, a driver at today's cancel limit goes
 * offline for the rest of the day (lib/cancel-limit). Never fails the cancel.
 */
async function cancelLimitAfter(driverId: any): Promise<Record<string, any>> {
  try {
    const r = await enforceCancelLimit(driverId)
    if (!r) return {}
    pushToDriverAsync(driverId, driverMsg(
      { key: 'cancelLimit.title' },
      // Same English as r.error (lib/cancel-limit cancelLimitMessage).
      r.cancelsToday === 1 ? { key: 'cancelLimit.bodyOne', params: { limit: r.limit } } : { key: 'cancelLimit.body', params: { count: r.cancelsToday, limit: r.limit } },
      { channelId: 'ride_updates', data: { type: 'cancel_limit', cancelsToday: String(r.cancelsToday), limit: String(r.limit) } },
    ))
    return { cancelLimitReached: true, wentOffline: true, cancelLimitMessage: r.error }
  } catch (e) {
    console.error('[cancel] cancel limit check failed', e)
    return {}
  }
}
