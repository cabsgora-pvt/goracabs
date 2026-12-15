export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import IncentiveRule from '@/models/IncentiveRule'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'

// PUT    /api/incentives/:id  → edit a rule (any subset of its fields)
// DELETE /api/incentives/:id  → remove it (rewards already paid stay paid)
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    await auditAdminBody(req, (await requireAdmin(req)), 'incentive.update', params.id)
    await connectDB()
    const b = await req.json().catch(() => ({}))
    const set: any = {}
    if ('title' in b) { const t = String(b.title || '').trim(); if (!t) return NextResponse.json({ error: 'Title is required' }, { status: 400 }); set.title = t.slice(0, 80) }
    if ('description' in b) set.description = String(b.description || '').slice(0, 300)
    if ('metric' in b) set.metric = b.metric === 'earnings' ? 'earnings' : 'rides'
    if ('target' in b) { const n = Number(b.target); if (!(n > 0)) return NextResponse.json({ error: 'Target must be above 0' }, { status: 400 }); set.target = n }
    if ('period' in b) set.period = ['day', 'week', 'month'].includes(b.period) ? b.period : 'day'
    if ('service' in b) set.service = ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'].includes(b.service) ? b.service : ''
    if ('vehicleTypeName' in b) set.vehicleTypeName = String(b.vehicleTypeName || '')
    if ('zoneId' in b) set.zoneId = String(b.zoneId || '')
    if ('startHour' in b) set.startHour = Math.min(23, Math.max(0, Math.floor(Number(b.startHour) || 0)))
    if ('endHour' in b) set.endHour = Math.min(23, Math.max(0, Math.floor(Number(b.endHour) || 0)))
    if ('rewardAmount' in b) { const n = Number(b.rewardAmount); if (!(n >= 0) || n > 100000) return NextResponse.json({ error: 'Reward must be ₹0–₹1,00,000' }, { status: 400 }); set.rewardAmount = Math.round(n) }
    if ('isActive' in b) set.isActive = b.isActive === true
    if ('validFrom' in b) set.validFrom = b.validFrom ? new Date(b.validFrom) : null
    if ('validTo' in b) set.validTo = b.validTo ? new Date(b.validTo) : null
    const rule = await IncentiveRule.findByIdAndUpdate(params.id, { $set: set }, { returnDocument: 'after' }).lean()
    if (!rule) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    return NextResponse.json(rule)
  } catch (e: any) {
    return NextResponse.json({ error: e.message }, { status: 400 })
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    await auditAdminBody(req, (await requireAdmin(req)), 'incentive.delete', params.id)
    await connectDB()
    const r = await IncentiveRule.deleteOne({ _id: params.id })
    if (!r.deletedCount) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    return NextResponse.json({ success: true })
  } catch (e: any) {
    return NextResponse.json({ error: e.message }, { status: 400 })
  }
}
