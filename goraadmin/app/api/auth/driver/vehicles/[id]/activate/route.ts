export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { VEHICLE_SELECT, ensureVehicles, vehiclesView, activateVehicle, onActiveRide } from '@/lib/driver-vehicles'

export async function OPTIONS() { return corsOptions() }

// POST → make this vehicle the active one: dispatch, fares and the ride
// screens use it from now on (the flat selectedVehicleType* / vehicleNumber /
// vehicleModel / vehicleYear fields are set from it).
//   200 { success, driver: {those fields}, ...GET /vehicles }
//   404 NOT_FOUND · 409 ON_RIDE · 409 NOT_APPROVED · 409 TYPE_UNAVAILABLE
//   409 VEHICLE_NOT_APPROVED { reviewStatus: 'pending'|'rejected' }  waiting for /
//       turned down by the admin (lib/vehicle-review); `error` is plain English
//   409 VEHICLE_SHARE_REMOVED  a shared car whose owner removed the access
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    await connectDB()
    const d: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    await ensureVehicles(d)
    const r = await activateVehicle(d, params.id)
    if (!r.ok) return withCors({ error: r.error, code: r.code, ...(r.reviewStatus ? { reviewStatus: r.reviewStatus } : {}) }, r.status)
    const fresh: any = await Driver.findById(a.id)
      .select(`${VEHICLE_SELECT} acceptsDelivery`).lean()
    return withCors({
      success: true,
      unchanged: !!r.unchanged,
      driver: {
        selectedVehicleTypeId: fresh.selectedVehicleTypeId, selectedVehicleTypeName: fresh.selectedVehicleTypeName,
        vehicleType: fresh.vehicleType, vehicleNumber: fresh.vehicleNumber, vehicleRegistrationNumber: fresh.vehicleRegistrationNumber,
        vehicleModel: fresh.vehicleModel, vehicleYear: fresh.vehicleYear, acceptsDelivery: fresh.acceptsDelivery,
      },
      ...(await vehiclesView(fresh)),
      onRide: await onActiveRide(a.id),
    })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles/[id]/activate]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
