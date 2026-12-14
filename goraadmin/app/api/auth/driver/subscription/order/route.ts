export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import SubscriptionPlan from '@/models/SubscriptionPlan'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { createRazorpayOrder, razorpayGate } from '@/lib/razorpay'
import { isDemoAccount } from '@/lib/review-access'
import { planRules } from '@/lib/driver-gates'
import { captainPassSettings, passCharge, passTotalProblem } from '@/lib/captain-pass'

export async function OPTIONS() { return corsOptions() }

// POST /api/auth/driver/subscription/order  body: { planId }
// Creates a Razorpay order for the plan price plus the admin's Captain Pass GST
// (lib/captain-pass; stamped in the notes, so /buy and the webhook check the
// amount against the GST this order was made with).
export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) {
      console.log('[SubOrder] Unauthorized — no/invalid driver token')
      return withCors({ error: 'Unauthorized' }, 401)
    }

    if (!(await planRules()).captainPass) return withCors({ error: 'Captain Pass is not available right now.', code: 'PASS_OFF' }, 409)
    // Task 5 / C8: test mode in production is for demo accounts only; a demo
    // account makes no live payment (lib/razorpay razorpayModeRefusal).
    {
      const refusal = await razorpayGate(await isDemoAccount('driver', payload.id))
      if (refusal) return withCors({ error: refusal.error, code: refusal.code }, refusal.status)
    }
    const { planId, expectedTotal } = await req.json()
    if (!planId || !mongoose.isValidObjectId(String(planId))) return withCors({ error: 'planId required' }, 400)
    console.log(`[SubOrder] driver=${payload.id} planId=${planId}`)

    await connectDB()
    const plan: any = await SubscriptionPlan.findById(planId).lean()
    if (!plan || !plan.isActive) return withCors({ error: 'Plan not available' }, 404)

    const price = Number(plan.price) || 0
    if (price <= 0) return withCors({ error: 'Invalid plan price' }, 400)

    const charge = passCharge(price, (await captainPassSettings()).gstPercent)
    // The amount the driver saw must be the amount charged (lib/captain-pass).
    const mismatch = passTotalProblem(charge, expectedTotal)
    if (mismatch) return withCors(mismatch, 409)
    const receipt = `sub_${payload.id}_${Date.now()}`.slice(0, 40)
    const result = await createRazorpayOrder(charge.total, receipt, {
      driverId: String(payload.id), planId: String(plan._id), purpose: 'driver_subscription',
      gstPercent: String(charge.gstPercent),
      // The plan price this order was made for: /buy and the webhook activate
      // the pass at it even if the admin changes the price meanwhile.
      price: String(charge.price),
    })
    if (!result.ok) return withCors({ error: result.error }, 502)

    return withCors({
      orderId: result.order.id,
      keyId: result.keyId,
      amount: result.order.amount,
      currency: result.order.currency,
      price: charge.price, gstPercent: charge.gstPercent, gstAmount: charge.gstAmount, total: charge.total,
    })
  } catch (e: any) {
    console.error('[api/auth/driver/subscription/order]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
