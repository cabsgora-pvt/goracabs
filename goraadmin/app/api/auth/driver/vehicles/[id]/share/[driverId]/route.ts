export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { VEHICLE_SELECT, ensureVehicles, vehiclesView, onActiveRide } from '@/lib/driver-vehicles'

export async function OPTIONS() { return corsOptions() }

// DELETE → the owner stops sharing this vehicle with that co-driver. Their
// copy stays in their list marked "access removed" (they cannot go online
// with it — lib/driver-vehicles vehicleOnlineProblem — and can delete it).
export async function DELETE(req: NextRequest, { params }: { params: { id: string; driverId: string } }) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    await connectDB()
    const d: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    await ensureVehicles(d)
    const v = (d.vehicles || []).find((x: any) => String(x._id) === String(params.id))
    if (!v) return withCors({ error: 'Vehicle not found', code: 'NOT_FOUND' }, 404)
    if (v.sharedFrom) return withCors({ error: 'Only the owner can change sharing.', code: 'NOT_OWNER' }, 409)
    await Driver.updateOne({ _id: d._id, 'vehicles._id': v._id }, { $pull: { 'vehicles.$.sharedWith': String(params.driverId) } })
    const fresh: any = await Driver.findById(d._id).select(VEHICLE_SELECT).lean()
    return withCors({ success: true, ...(await vehiclesView(fresh)), onRide: await onActiveRide(d._id) })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles/[id]/share/[driverId]]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
