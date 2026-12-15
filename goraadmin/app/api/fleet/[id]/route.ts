import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import FleetOwner from '@/models/FleetOwner'
import Driver from '@/models/Driver'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'

export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Fleet owner not found' }, { status: 404 })
    await connectDB()
    const owner = await FleetOwner.findById(params.id).lean()
    if (!owner) return NextResponse.json({ error: 'Fleet owner not found' }, { status: 404 })
    return NextResponse.json(owner)
  } catch (error: any) {
    console.error('[api/fleet/[id]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

// PUT → name / phone / email / commission % / status only. The balance moves
// only through rides and recorded payouts (lib/fleet). Money terms → password.
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Fleet owner not found' }, { status: 404 })
    await auditAdminBody(req, (await requireAdmin(req)), 'fleet.update', params.id)
    await connectDB()
    const b = await req.json().catch(() => ({}))
    const set: any = {}
    if ('name' in b) { const n = String(b.name || '').trim().slice(0, 80); if (!n) return NextResponse.json({ error: 'Name is required' }, { status: 400 }); set.name = n }
    if ('phone' in b) { const p = String(b.phone || '').replace(/\D/g, '').slice(-10); if (p.length !== 10) return NextResponse.json({ error: 'Enter a 10-digit phone' }, { status: 400 }); set.phone = p }
    if ('email' in b) set.email = String(b.email || '').trim().slice(0, 120)
    if ('commissionPercent' in b) { const c = Number(b.commissionPercent); if (!Number.isFinite(c) || c < 0 || c > 100) return NextResponse.json({ error: 'Commission must be 0–100%' }, { status: 400 }); set.commissionPercent = c }
    if ('status' in b) set.status = b.status === 'blocked' ? 'blocked' : 'active'
    const owner = await FleetOwner.findByIdAndUpdate(params.id, { $set: set }, { returnDocument: 'after' }).lean()
    if (!owner) return NextResponse.json({ error: 'Fleet owner not found' }, { status: 404 })
    return NextResponse.json(owner)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

// DELETE → only an owner with nothing owed and no drivers assigned.
export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Fleet owner not found' }, { status: 404 })
    await connectDB()
    const owner: any = await FleetOwner.findById(params.id).select('balance').lean()
    if (!owner) return NextResponse.json({ error: 'Fleet owner not found' }, { status: 404 })
    if ((owner.balance || 0) > 0) return NextResponse.json({ error: `Pay out the ₹${owner.balance} owed first` }, { status: 409 })
    if (await Driver.exists({ fleetOwnerId: owner._id, status: { $ne: 'deleted' } })) {
      return NextResponse.json({ error: 'Move this owner’s drivers to another owner (or none) first' }, { status: 409 })
    }
    await auditAdminBody(req, (await requireAdmin(req)), 'fleet.delete', params.id)
    await FleetOwner.deleteOne({ _id: owner._id })
    return NextResponse.json({ success: true })
  } catch (error: any) {
    console.error('[api/fleet/[id]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}
