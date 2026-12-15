export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import ParkingSpot from '@/models/ParkingSpot'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanSpot, _clearParkingCache, parkingDefaults, feesOf } from '@/lib/parking'

// PUT    { …the whole area, as POST /api/parking-spots }  or  { isActive } alone
// DELETE → removes the area (rides already booked keep their parking).
// Both change what riders pay: admin password + audit.
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Invalid id' }, { status: 400 })
    const body = await req.json().catch(() => null)
    await connectDB()
    const prev: any = await ParkingSpot.findById(params.id).lean()
    if (!prev) return NextResponse.json({ error: 'Parking area not found' }, { status: 404 })
    let set: any
    if (body && typeof body === 'object' && Object.keys(body).length === 1 && typeof body.isActive === 'boolean') {
      set = { isActive: body.isActive }                       // on / off switch
    } else {
      const c = cleanSpot(body)
      if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
      set = c.value
    }
    const spot: any = await ParkingSpot.findByIdAndUpdate(params.id, { $set: set }, { returnDocument: 'after' }).lean()
    _clearParkingCache()
    const d = await parkingDefaults()
    const brief = (s: any) => ({ name: s.name, kind: s.kind, ...feesOf(s, d), useDefaultFees: !!s.useDefaultFees, vehicleTypes: s.vehicleTypes, isActive: s.isActive !== false, points: (s.polygonPath || []).length })
    const was = feesOf(prev, d), now = feesOf(spot, d)
    await auditAdmin(req, (await requireAdmin(req)), 'parking_spot.update', {
      target: `parking:${params.id}`,
      summary: 'isActive' in set && Object.keys(set).length === 1
        ? `${prev.name}: ${set.isActive ? 'on' : 'off'}`
        : `${spot.name}: pickup ₹${was.pickupFee} → ₹${now.pickupFee}, drop ₹${was.dropFee} → ₹${now.dropFee}${spot.useDefaultFees ? ' (default rates)' : ''}`,
      details: { before: brief(prev), after: brief(spot) },
    })
    return NextResponse.json(spot)
  } catch (err) {
    console.error('[api/parking-spots/[id]]', err)
    return NextResponse.json({ error: 'Could not save the parking area' }, { status: 500 })
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Invalid id' }, { status: 400 })
    await connectDB()
    const prev: any = await ParkingSpot.findByIdAndDelete(params.id).lean()
    if (!prev) return NextResponse.json({ error: 'Parking area not found' }, { status: 404 })
    _clearParkingCache()
    await auditAdmin(req, (await requireAdmin(req)), 'parking_spot.delete', {
      target: `parking:${params.id}`,
      summary: `${prev.name} removed`,
    })
    return NextResponse.json({ success: true })
  } catch (err) {
    console.error('[api/parking-spots/[id]]', err)
    return NextResponse.json({ error: 'Could not remove the parking area' }, { status: 500 })
  }
}
