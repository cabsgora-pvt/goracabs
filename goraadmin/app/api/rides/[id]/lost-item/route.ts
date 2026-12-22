export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { requireRider, requireRiderSession, requireActiveRider, requireActiveDriver, activeDenied } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { markRideCheckCapable } from '@/lib/ride-check'
import {
  LOST_ITEM, LOST_OPEN_STATUSES, findLostItem, lostItemEligibility, lostItemView, lostItemWindowEndsAt, reportLostItem,
} from '@/lib/lost-item'

export async function OPTIONS() { return corsOptions() }

// /api/rides/{id}/lost-item — "Lost an item?" on a completed ride (lib/lost-item).
//
// GET, rider token (the ride's rider):
//   → { canReport, code?, reason?, windowEndsAt, maxDescription, lostItem }
//     canReport: the ride qualifies (completed taxi / rental / outstation,
//     ended ≤ 7 days ago) and has no open report; code / reason say why not.
// GET, driver token (the ride's driver) → { lostItem }
//   lostItem: null, or { ticketId, rideId, status: 'reported' | 'found' |
//   'not_found', ticketStatus, open, description, reportedAt, answer, note,
//   answeredAt, photo (rider) | riderName (driver) } — never a phone number.
//
// POST, rider token: { description (required, ≤ 300), photo? } — photo: one
//   image the rider uploaded (POST /api/upload private=1 purpose=support).
//   → 201 { success, created: true, lostItem }: a support ticket (category
//     'lost_item', the ride and its driver linked) and the driver is pushed;
//   → 200 { success, created: false, lostItem }: an open report already
//     exists for this ride (nothing new is sent);
//   → 4xx { error, code }: RIDE_NOT_FOUND, LOST_NOT_COMPLETED, LOST_NOT_AVAILABLE,
//     LOST_NO_DRIVER, LOST_WINDOW_PASSED, LOST_DESCRIPTION_REQUIRED, LOST_DESCRIPTION_TOO_LONG,
//     LOST_BAD_PHOTO, RATE_LIMITED.
// The driver answers with POST /api/rides/{id}/lost-item/answer.
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found' }, 404)
    if (requireRider(req)) {
      const p = await requireRiderSession(req)
      if (!p?.id) return withCors({ error: 'Unauthorized' }, 401)
      await connectDB()
      const ride: any = await Ride.findOne({ _id: params.id, riderId: p.id }).select('status service driverId completedAt').lean()
      if (!ride) return withCors({ error: 'Ride not found', code: 'RIDE_NOT_FOUND' }, 404)
      // Only rider apps 1.8.3+ have this screen, and they show RideCheck (lib/ride-check).
      await markRideCheckCapable(p.id)
      const t = await findLostItem(ride._id, { riderId: p.id })
      const elig = lostItemEligibility(ride)
      const open = !!t && LOST_OPEN_STATUSES.includes(t.status)
      return withCors({
        canReport: elig.ok && !open,
        ...(elig.ok ? {} : { code: elig.code, reason: elig.error }),
        windowEndsAt: lostItemWindowEndsAt(ride),
        maxDescription: LOST_ITEM.MAX_DESCRIPTION,
        lostItem: t ? lostItemView(t, 'rider') : null,
      })
    }
    const act = await requireActiveDriver(req)
    if (!act.ok) return activeDenied(act)
    await connectDB()
    const t = await findLostItem(params.id, { driverId: act.id })
    return withCors({ lostItem: t ? lostItemView(t, 'driver') : null })
  } catch (err) {
    console.error('[api/rides/[id]/lost-item]', err)
    return withCors({ error: 'Server error' }, 500)
  }
}

export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const a = await requireActiveRider(req); if (!a.ok) return activeDenied(a)
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found', code: 'RIDE_NOT_FOUND' }, 404)
    const b = await req.json().catch(() => ({}))
    if (!(await limitHit(`lost-item:user:${a.id}`, 5, 10 * 60_000))) {
      return withCors({ error: 'Too many reports. Please wait a few minutes.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const r = await reportLostItem({ rideId: params.id, riderId: a.id, description: b?.description, photo: b?.photo })
    if (!r.ok) return withCors({ error: r.error, code: r.code }, r.status)
    return withCors({ success: true, created: r.created, lostItem: lostItemView(r.ticket, 'rider') }, r.created ? 201 : 200)
  } catch (err) {
    console.error('[api/rides/[id]/lost-item]', err)
    return withCors({ error: 'Server error' }, 500)
  }
}
