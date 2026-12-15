export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import { guardAdmin } from '@/lib/admin-guard'
import { RENTAL_FIELDS, keptAdminRef } from '@/lib/zone-features'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { pricingRowError } from '@/lib/money-input'
import { zoneReader, canReadZone } from '@/lib/zone-access'
import mongoose from 'mongoose'

// GET all rental packages for a zone: super admin, or this zone's zone admin.
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const who = await zoneReader(req)
    if (!who) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
    if (!mongoose.isValidObjectId(params.id) || !canReadZone(who, params.id)) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    await connectDB()
    const zone: any = await Zone.findById(params.id).select('rentalPackages').lean()
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    return NextResponse.json({ packages: zone.rentalPackages || [] })
  } catch (e: any) {
    console.error('[api/zones/[id]/rental-packages]', e)
    return NextResponse.json({ error: e.message }, { status: 500 })
  }
}

// PUT replace the full rental packages array (frontend sends edited list)
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'zone.rental_packages.update', String(params.id))
    await connectDB()
    const { packages } = await req.json()
    // Rates ₹0 and up, commission 0–100 % (lib/money-input).
    for (const p of Array.isArray(packages) ? packages : []) {
      const bad = pricingRowError(p, RENTAL_FIELDS, String(p?.vehicleTypeName || 'A package'))
      if (bad) return NextResponse.json({ error: bad }, { status: 400 })
    }
    // New fares reset the reference zone admin limits use; untouched ones keep it.
    const current: any = await Zone.findById(params.id).select('rentalPackages').lean()
    const byId = new Map<string, any>((current?.rentalPackages || []).map((p: any) => [String(p._id), p]))
    const rows = Array.isArray(packages)
      ? packages.map(({ adminRef: _r, ...p }: any) => ({ ...p, adminRef: keptAdminRef(byId.get(String(p._id)), p, RENTAL_FIELDS) }))
      : packages
    const zone: any = await Zone.findByIdAndUpdate(
      params.id,
      { rentalPackages: rows },
      { returnDocument: 'after' }
    ).lean()
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    return NextResponse.json({ packages: zone.rentalPackages })
  } catch (e: any) {
    return NextResponse.json({ error: e.message }, { status: 400 })
  }
}
