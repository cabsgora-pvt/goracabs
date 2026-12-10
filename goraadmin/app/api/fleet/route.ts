import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import FleetOwner from '@/models/FleetOwner'
import Driver from '@/models/Driver'
import { requireAdminPassword } from '@/lib/admin-password'
import { guardAdmin } from '@/lib/admin-guard'

export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const fleet: any[] = await FleetOwner.find().sort({ createdAt: -1 }).lean()
    // Real counts from the drivers assigned to each owner (admin driver page →
    // Fleet owner), not the hand-typed numbers stored on the owner.
    const rows: any[] = await Driver.aggregate([
      { $match: { fleetOwnerId: { $in: fleet.map(f => f._id) }, status: { $ne: 'deleted' } } },
      { $group: { _id: '$fleetOwnerId', drivers: { $sum: 1 }, vehicles: { $sum: { $max: [1, { $size: { $ifNull: ['$vehicles', []] } }] } } } },
    ])
    const by = new Map(rows.map(r => [String(r._id), r]))
    return NextResponse.json({ fleet: fleet.map(f => ({ ...f, totalDrivers: by.get(String(f._id))?.drivers || 0, totalVehicles: by.get(String(f._id))?.vehicles || 0 })) })
  } catch (error: any) {
    console.error('[api/fleet]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await connectDB()
    const b = await req.json().catch(() => ({}))
    const name = String(b?.name || '').trim().slice(0, 80)
    const phone = String(b?.phone || '').replace(/\D/g, '').slice(-10)
    if (!name || phone.length !== 10) return NextResponse.json({ error: 'Name and a 10-digit phone are required' }, { status: 400 })
    const pct = Number(b?.commissionPercent)
    const owner = await FleetOwner.create({
      name, phone, email: String(b?.email || '').trim().slice(0, 120),
      commissionPercent: Number.isFinite(pct) ? Math.min(100, Math.max(0, pct)) : 0,
    })
    return NextResponse.json(owner, { status: 201 })
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
