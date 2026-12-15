export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import SubscriptionPlan from '@/models/SubscriptionPlan'
import { withCors, corsOptions } from '@/lib/cors'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { planError } from '@/lib/money-input'
import mongoose from 'mongoose'

export async function OPTIONS() { return corsOptions() }

// PUT /api/subscription-plans/[id] → update a plan (admin)
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'subscription_plan.update', String(params.id))
    await connectDB()
    const body = await req.json()
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Plan not found' }, 404)
    // Price ₹0–1,00,000, 1–3650 days, commission 0–100 % (lib/money-input).
    const bad = planError(body)
    if (bad) return withCors({ error: bad }, 400)
    const update: any = {}
    for (const k of ['name', 'price', 'durationDays', 'description', 'benefits',
      'commissionPercentWhileActive', 'services', 'vehicleTypes', 'isActive', 'sortOrder']) {
      if (body[k] !== undefined) update[k] = body[k]
    }
    const plan = await SubscriptionPlan.findByIdAndUpdate(params.id, update, { returnDocument: 'after', runValidators: true }).lean()
    if (!plan) return withCors({ error: 'Plan not found' }, 404)
    return withCors({ plan })
  } catch (e: any) {
    console.error('[api/subscription-plans/[id]]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}

// DELETE /api/subscription-plans/[id] → remove a plan (admin)
export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'subscription_plan.delete', String(params.id))
    await connectDB()
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Plan not found' }, 404)
    const gone = await SubscriptionPlan.findByIdAndDelete(params.id)
    if (!gone) return withCors({ error: 'Plan not found' }, 404)
    return withCors({ success: true })
  } catch (e: any) {
    console.error('[api/subscription-plans/[id]]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
