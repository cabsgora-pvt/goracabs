export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import User from '@/models/User'
import { requireActiveRider, activeDenied } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { riderAmountDue } from '@/lib/settlement'
import { chargedAtBooking } from '@/lib/prepay'
import { pushToDriver } from '@/lib/push'

export async function OPTIONS() { return corsOptions() }

const MODES = ['cash', 'wallet', 'online'] as const
const OPEN = ['pending', 'accepted', 'arrived', 'ongoing']
const LABEL: Record<string, string> = { cash: 'Cash', wallet: 'Gora wallet', online: 'Online (UPI / card)' }

/**
 * POST { paymentMode: 'cash' | 'wallet' | 'online' } — the rider changes how
 * they will pay, any time before the ride ends. Nothing is charged here: the
 * ride settles at the end exactly as if it had been booked this way
 * (lib/settlement). → 200 { success, paymentMode }
 * Refused with 409:
 *   PREPAID              paid at booking (outstation wallet / online)
 *   PAYMENT_LOCKED       ended, cancelled, payment already requested / paid,
 *                        part-paid by a split, or an outstation trip (its
 *                        prepay rules are fixed at booking)
 *   INSUFFICIENT_WALLET  wallet below what the ride costs now
 *                        (+ walletBalance, amountDue)
 */
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const a = await requireActiveRider(req); if (!a.ok) return activeDenied(a)
    const b = await req.json().catch(() => ({}))
    const mode = String(b?.paymentMode || '')
    if (!(MODES as readonly string[]).includes(mode)) return withCors({ error: 'Choose cash, wallet or online', code: 'BAD_MODE' }, 400)
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found' }, 404)
    await connectDB()
    const ride: any = await Ride.findById(params.id).lean()
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    if (!ride.riderId || String(ride.riderId) !== String(a.id)) return withCors({ error: 'Not your ride', code: 'NOT_PARTICIPANT' }, 403)

    if (chargedAtBooking(String(ride.service || ''), String(ride.paymentMode || '')) && Number(ride.prepaidAmount) > 0) {
      return withCors({ error: 'This ride was paid when you booked it, so the payment method can’t be changed.', code: 'PREPAID' }, 409)
    }
    const locked = !OPEN.includes(ride.status) ? 'This ride has ended, so the payment method can’t be changed.'
      : ride.awaitingPayment || ride.paymentStatus === 'paid' ? 'Payment for this ride has already been requested.'
      : Number(ride.splitCollected) > 0 ? 'Part of this fare was already paid by a split, so the method can’t be changed.'
      : ride.service === 'outstation' ? 'The payment method of an outstation trip can’t be changed after booking.'
      : ''
    if (locked) return withCors({ error: locked, code: 'PAYMENT_LOCKED' }, 409)
    if (ride.paymentMode === mode) return withCors({ success: true, paymentMode: mode, unchanged: true })

    if (mode === 'wallet') {
      const amountDue = riderAmountDue(ride)
      const u: any = await User.findById(a.id).select('walletBalance').lean()
      const walletBalance = Math.floor(Number(u?.walletBalance) || 0)
      if (walletBalance < amountDue) {
        return withCors({
          error: `Your Gora wallet has ₹${walletBalance}; this ride needs ₹${amountDue}. Add money to pay from the wallet.`,
          code: 'INSUFFICIENT_WALLET', walletBalance, amountDue,
        }, 409)
      }
    }

    // Only while the ride is still open and unpaid (a parallel end / payment
    // request wins).
    const res = await Ride.updateOne(
      { _id: ride._id, status: { $in: OPEN }, awaitingPayment: { $ne: true }, paymentStatus: { $ne: 'paid' }, paymentMode: ride.paymentMode },
      { $set: { paymentMode: mode, paymentModeChangedAt: new Date() } },
    )
    if (!res.modifiedCount) return withCors({ error: 'The ride changed meanwhile. Please try again.', code: 'PAYMENT_LOCKED' }, 409)

    if (ride.driverId) {
      pushToDriver(ride.driverId, {
        title: 'Payment method changed',
        body: `The rider will now pay by ${LABEL[mode]}.`,
        data: { type: 'payment_mode', rideId: String(ride._id), paymentMode: mode },
      }).catch(() => {})
    }
    return withCors({ success: true, paymentMode: mode })
  } catch (e: any) {
    console.error('[api/rides/[id]/payment-mode]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}
