import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import ZoneAdmin from '@/models/ZoneAdmin'
import DriverSubscription from '@/models/DriverSubscription'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { requireAdmin } from '@/lib/auth'
import { auditAdmin } from '@/lib/admin-audit'
import { zoneReader, canReadZone, cleanZoneBody } from '@/lib/zone-access'

// GET → the zone in full: super admin, or the zone admin of this zone.
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const who = await zoneReader(req)
    if (!who) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
    if (!mongoose.isValidObjectId(params.id) || !canReadZone(who, params.id)) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    await connectDB()
    const zone = await Zone.findById(params.id).lean()
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    return NextResponse.json(zone)
  } catch (error: any) {
    console.error('[zones/[id] GET]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

// PUT → edit the allowed fields only (name, city, type, isActive, boundary,
// centre, peak settings, support phone). Pricing and rental packages change
// only through their own routes (password, validation, version check).
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    await connectDB()
    const c = cleanZoneBody(await req.json().catch(() => null))
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    if (!Object.keys(c.fields).length) return NextResponse.json({ error: 'Nothing to update' }, { status: 400 })
    const zone = await Zone.findByIdAndUpdate(params.id, { $set: c.fields }, { returnDocument: 'after', runValidators: true }).lean()
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    return NextResponse.json(zone)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

// DELETE → removes the zone for good. Needs the admin's password and is
// refused while anything still points at it: drivers, rides not finished
// (searching, scheduled or live), a zone admin, or an active Captain Pass
// bought in it. Audited.
export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    await connectDB()
    const zone: any = await Zone.findById(params.id).select('name city').lean()
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    const zid = new mongoose.Types.ObjectId(params.id)
    const [drivers, rides, zoneAdmins, passes] = await Promise.all([
      Driver.countDocuments({ zoneId: String(params.id), status: { $ne: 'deleted' } }),
      Ride.countDocuments({ zoneId: zid, status: { $in: ['pending', 'accepted', 'arrived', 'ongoing'] } }),
      ZoneAdmin.countDocuments({ zoneIds: zid }),
      DriverSubscription.countDocuments({ zoneId: zid, status: 'active' }),
    ])
    const inUse = [
      drivers && `${drivers} driver${drivers === 1 ? '' : 's'}`,
      rides && `${rides} unfinished ride${rides === 1 ? '' : 's'}`,
      zoneAdmins && `${zoneAdmins} zone admin${zoneAdmins === 1 ? '' : 's'}`,
      passes && `${passes} active Captain Pass${passes === 1 ? '' : 'es'}`,
    ].filter(Boolean)
    if (inUse.length) {
      return NextResponse.json({
        error: `${zone.name || 'This zone'} is still in use (${inUse.join(', ')}). Move or end them first, or deactivate the zone instead.`,
        code: 'ZONE_IN_USE', inUse: { drivers, rides, zoneAdmins, passes },
      }, { status: 409 })
    }
    await Zone.deleteOne({ _id: zid })
    await auditAdmin(req, await requireAdmin(req), 'zone.delete', { target: `zone:${params.id}`, summary: `Deleted zone ${zone.name || ''} (${zone.city || ''})` })
    return NextResponse.json({ success: true })
  } catch (error: any) {
    console.error('[zones/[id] DELETE]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}
