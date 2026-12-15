import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import VehicleType from '@/models/VehicleType'
import { cleanTierFields, warmVehicleTiers, tierView } from '@/lib/vehicle-tiers'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import mongoose from 'mongoose'
import { checkVehicleTypeName, cascadeVehicleTypeRename } from '@/lib/vehicle-type-rename'

export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'vehicle_type.update', String(params.id))
    await connectDB()
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Vehicle type not found' }, { status: 404 })
    const body = cleanTierFields(await req.json())
    if (!body || typeof body !== 'object' || Array.isArray(body)) return NextResponse.json({ error: 'Invalid request' }, { status: 400 })
    delete body._id
    const before: any = await VehicleType.findById(params.id).select('name').lean()
    if (!before) return NextResponse.json({ error: 'Vehicle type not found' }, { status: 404 })
    if ('name' in body) {
      const c = await checkVehicleTypeName(body.name, params.id)
      if ('error' in c) return NextResponse.json({ error: c.error }, { status: c.status })
      body.name = c.name
    }
    const type: any = await VehicleType.findByIdAndUpdate(params.id, body, { returnDocument: 'after' }).lean()
    if (!type) return NextResponse.json({ error: 'Vehicle type not found' }, { status: 404 })
    // A rename is copied to every stored copy of the name (lib/vehicle-type-rename).
    const renamed = before.name !== type.name ? await cascadeVehicleTypeRename(params.id, before.name, type.name) : null
    await warmVehicleTiers(true)
    return NextResponse.json(renamed ? { ...type, renamed: { from: before.name, to: type.name, updated: renamed } } : type)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'vehicle_type.delete', String(params.id))
    await connectDB()
    await VehicleType.findByIdAndDelete(params.id)
    return NextResponse.json({ success: true })
  } catch (error: any) {
    console.error('[api/vehicles/types/[id]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}
