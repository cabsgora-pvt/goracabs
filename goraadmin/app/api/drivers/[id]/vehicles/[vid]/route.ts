import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdmin } from '@/lib/auth'
import { auditAdmin } from '@/lib/admin-audit'
import { VEHICLE_SELECT, ensureVehicles, vehiclesView, deleteVehicle } from '@/lib/driver-vehicles'

// DELETE → support removes one of a driver's vehicles (e.g. a plate the
// driver does not own). Same rules as the driver app (lib/driver-vehicles
// deleteVehicle): never the last vehicle; the active one not during a ride,
// and another (approved) vehicle becomes active. Audited.
//   200 { success, vehicles, activeVehicleId, … } · 404 · 409 LAST_VEHICLE / ON_RIDE / NO_APPROVED_VEHICLE
export async function DELETE(req: NextRequest, { params }: { params: { id: string; vid: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    await connectDB()
    const d: any = await Driver.findById(params.id).select(VEHICLE_SELECT).lean()
    if (!d || d.status === 'deleted') return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    await ensureVehicles(d)
    const v = (d.vehicles || []).find((x: any) => String(x._id) === params.vid)
    const r = await deleteVehicle(d, params.vid)
    if (!r.ok) return NextResponse.json({ error: r.error, code: r.code }, { status: r.status })
    await auditAdmin(req, (await requireAdmin(req)), 'driver.vehicle.delete', {
      target: `driver:${params.id}`,
      summary: [
        `deleted vehicle ${v?.registrationNumber || params.vid} (${v?.vehicleTypeName || 'type ?'}${v?.model ? `, ${v.model}` : ''})`,
        r.active ? `active vehicle now ${r.active.registrationNumber}` : '',
      ].filter(Boolean).join('; '),
      details: { vehicleId: params.vid, vehicle: v ? { registrationNumber: v.registrationNumber, vehicleTypeName: v.vehicleTypeName, model: v.model, year: v.year } : null },
    })
    const fresh: any = await Driver.findById(params.id).select(`${VEHICLE_SELECT} vehicleNumber`).lean()
    return NextResponse.json({
      success: true,
      ...(await vehiclesView(fresh, { admin: true })),
      driver: {
        selectedVehicleTypeName: fresh.selectedVehicleTypeName, vehicleType: fresh.vehicleType, vehicleNumber: fresh.vehicleNumber,
        vehicleRegistrationNumber: fresh.vehicleRegistrationNumber, vehicleModel: fresh.vehicleModel, vehicleYear: fresh.vehicleYear,
        selectedVehicleTypeId: fresh.selectedVehicleTypeId, activeVehicleId: fresh.activeVehicleId,
      },
    })
  } catch (e: any) {
    console.error('[api/drivers/[id]/vehicles/[vid]]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
