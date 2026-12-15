export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import SupportTicket from '@/models/SupportTicket'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() { return corsOptions() }

/** A driver may report unpaid cash this long after the trip ended. */
const REPORT_WINDOW_MS = 48 * 3_600_000

// POST /api/rides/{id}/cash-not-paid   (driver token; fix round s2, C9)
// body: { note? }
// The driver of a completed CASH ride reports that the rider did not pay.
// Opens one support ticket (category 'cash_not_paid', with the ride, the
// driver and the rider) and marks the ride cashDispute { at, status:'open',
// ticketId }. No money moves — an admin follows the ticket up.
//   200 { ok:true, ticketId }            reported
//   200 { ok:true, already:true, ticketId? }   reported before
//   403 { code:'NOT_PARTICIPANT' }        not this ride's driver
//   409 { code:'NOT_COMPLETED' | 'NOT_CASH_RIDE' | 'TOO_LATE' }
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found', code: 'NOT_FOUND' }, 404)
    const b: any = await req.json().catch(() => ({}))
    const note = typeof b?.note === 'string' ? b.note.trim().slice(0, 500) : ''

    await connectDB()
    const ride: any = await Ride.findById(params.id)
      .select('driverId riderId riderName driverName status paymentMode completedAt amountDue totalFare cashDispute zoneId')
      .lean()
    if (!ride) return withCors({ error: 'Ride not found', code: 'NOT_FOUND' }, 404)
    if (!ride.driverId || String(ride.driverId) !== String(act.id)) {
      return withCors({ error: 'Not your ride', code: 'NOT_PARTICIPANT' }, 403)
    }
    if (ride.cashDispute?.at) return withCors({ ok: true, already: true, ...(ride.cashDispute.ticketId ? { ticketId: ride.cashDispute.ticketId } : {}) })
    if (ride.status !== 'completed') return withCors({ error: 'Only a completed trip can be reported', code: 'NOT_COMPLETED' }, 409)
    if (ride.paymentMode !== 'cash') return withCors({ error: 'This trip was not a cash trip', code: 'NOT_CASH_RIDE' }, 409)
    const ended = ride.completedAt ? new Date(ride.completedAt).getTime() : 0
    if (!ended || Date.now() - ended > REPORT_WINDOW_MS) {
      return withCors({ error: 'Unpaid cash can be reported up to 48 hours after the trip.', code: 'TOO_LATE' }, 409)
    }

    // The claim: only one report per ride, even with two taps at once.
    const now = new Date()
    const claimed = await Ride.updateOne(
      { _id: ride._id, driverId: ride.driverId, 'cashDispute.at': null },
      { $set: { cashDispute: { at: now, status: 'open' } } },
    )
    if (!claimed.modifiedCount) {
      const cur: any = await Ride.findById(ride._id).select('cashDispute').lean()
      return withCors({ ok: true, already: true, ...(cur?.cashDispute?.ticketId ? { ticketId: cur.cashDispute.ticketId } : {}) })
    }

    const drv: any = await Driver.findById(act.id).select('name phone zoneName').lean()
    const due = Number(ride.amountDue ?? ride.totalFare) || 0
    const ticket: any = await SupportTicket.create({
      role: 'driver',
      driverId: act.id,
      userId: ride.riderId || undefined,
      userName: drv?.name || ride.driverName || 'Driver',
      driverPhone: drv?.phone,
      zoneName: drv?.zoneName,
      subject: `Cash not paid · ₹${due}`,
      category: 'cash_not_paid',
      rideId: ride._id,
      priority: 'high',
      messages: [{
        sender: 'driver',
        message: [
          `The driver reports the rider did not pay the cash for this trip (₹${due}).`,
          note ? `Driver's note: ${note}` : '',
          `Rider: ${ride.riderName || ''} · Ride ${String(ride._id)}`,
        ].filter(Boolean).join('\n'),
      }],
    })
    await Ride.updateOne({ _id: ride._id }, { $set: { 'cashDispute.ticketId': String(ticket._id) } })
    return withCors({ ok: true, ticketId: String(ticket._id) })
  } catch (e: any) {
    console.error('[api/rides/[id]/cash-not-paid]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}
