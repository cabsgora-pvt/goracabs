export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { requireRiderSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { uiPhaseFor } from '@/lib/ride-phase'
import { ACTIVE_STATUSES, blocksNewBooking, isUpcoming, rideStartsAt } from '@/lib/ride-view'

export async function OPTIONS() { return corsOptions() }

const FIELDS = [
  'status', 'service', 'vehicleType', 'pickupAddress', 'dropAddress', 'pickupLat', 'pickupLng', 'dropLat', 'dropLng',
  'fare', 'tip', 'totalFare', 'finalFare', 'paymentMode', 'paymentStatus', 'awaitingPayment', 'amountDue',
  'driverId', 'driverName', 'driverPhone', 'otp', 'scheduledAt', 'departureAt', 'hireStartAt', 'createdAt', 'acceptedAt', 'startedAt',
  'needsReview', 'needsReviewAt', 'reviewReason', 'offeredTo', 'rentalPhase', 'hirePhase', 'deliveryPhase', 'outstationPhase',
  'otpLocked', 'arrivedAt', 'prepaidShortfall', 'prepaidAmount', 'reassignCount',
].join(' ')

// GET /api/rides/active — the rider's ONE current ride, small: the newest ride
// that is pending / accepted / arrived / ongoing, or one still awaiting
// payment. { ride: {...} | null, blocksBooking }. The rider home polls this
// instead of downloading the whole history (/rides/user).
// `blocksBooking` is lib/ride-view blocksNewBooking (a ride flagged needsReview
// over 30 min ago, or one booked for later, does not stop a new booking).
// C2: a ride booked for later ranks after every other ride and carries
// `upcoming: true` and `startsAt` (its earliest due time, ISO or null).
// C5: `reassigned: true` while a ride a driver cancelled is finding another.
export async function GET(req: NextRequest) {
  try {
    const u = (await requireRiderSession(req)) as any
    if (!u?.id) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()
    const rows: any[] = await Ride.find({
      riderId: u.id,
      $or: [
        { status: { $in: ['pending', ...ACTIVE_STATUSES] } },
        { awaitingPayment: true, status: { $ne: 'cancelled' }, paymentStatus: { $ne: 'paid' } },
      ],
    }).sort({ createdAt: -1 }).limit(5).select(FIELDS).lean()
    // Live trips first, then pending, then an unpaid one; a ride booked for
    // later after all of them (C2).
    const now = new Date()
    const rank = (r: any) => (isUpcoming(r, now) ? 3 : ['ongoing', 'arrived', 'accepted'].includes(r.status) ? 0 : r.status === 'pending' ? 1 : 2)
    rows.sort((a, b) => rank(a) - rank(b) || new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime())
    const r = rows[0]
    if (!r) return withCors({ ride: null, blocksBooking: false })
    const live = ACTIVE_STATUSES.includes(r.status)
    const { _id, offeredTo, driverPhone, reassignCount, ...rest } = r
    const ui = uiPhaseFor(r)
    const startsAt = rideStartsAt(r)
    return withCors({
      ride: {
        id: _id, _id, ...rest,
        ...(live ? { driverPhone } : {}),
        searching: r.status === 'pending',
        uiPhase: ui.phase, uiPhaseLabel: ui.label,
        upcoming: isUpcoming(r, now),
        startsAt: startsAt ? startsAt.toISOString() : null,
        ...(r.status === 'pending' && Number(reassignCount) > 0 ? { reassigned: true } : {}),
      },
      blocksBooking: rows.some(x => blocksNewBooking(x, now)),
    })
  } catch (e: any) {
    console.error('[api/rides/active]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
