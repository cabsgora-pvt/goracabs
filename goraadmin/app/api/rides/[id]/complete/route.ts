export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import { requireDriverAuth, requireActiveDriver, requireAdmin, requireRiderSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { completeRide, type Actor } from '@/lib/settlement'
import { guardAdmin } from '@/lib/admin-guard'

export async function OPTIONS() { return corsOptions() }

// POST → end an ONGOING ride and settle it (lib/settlement.ts has the rules).
//   driver  (assigned)            → any payment mode
//   admin   (x-admin-override: 1) → any payment mode (force-complete)
//   rider                         → online rides only, and only as "the driver
//                                   ended it": the ride stays unpaid until a
//                                   verified Razorpay payment arrives.
// Response: { success, paymentStatus, paymentMode, amountDue, couponDiscount,
//   awaitingPayment, paymentSwitchedToCash?, cashToCollect?, fare,
//   commissionPercent, adminProfit, driverEarning, driverWalletBalance, codSettled }
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found' }, 404)
    const asDriver = requireDriverAuth(req) as any
    const asRider = (await requireRiderSession(req)) as any
    const asAdmin = req.headers.get('x-admin-override') === '1' ? (await requireAdmin(req)) as any : null
    let actor: Actor | null = null
    if (asDriver?.id) {
      // A live driver account only: blocked / deleted / a revoked session
      // (signed in on another phone) cannot end — and settle — a ride.
      const act = await requireActiveDriver(req)
      if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
      actor = { kind: 'driver', id: String(asDriver.id) }
    }
    else if (asAdmin?.id) {
      // Admin override (force-complete): a live admin session, audited.
      const denied = await guardAdmin(req)
      if (denied) return withCors({ error: 'Unauthorized' }, 401)
      actor = { kind: 'admin', id: String(asAdmin.id) }
    }
    else if (asRider?.id) actor = { kind: 'rider', id: String(asRider.id) }
    if (!actor) return withCors({ error: 'Unauthorized' }, 401)

    await connectDB()
    const out = await completeRide(params.id, actor)
    return withCors(out.body, out.status)
  } catch (e: any) {
    console.error('[api/rides/[id]/complete]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
