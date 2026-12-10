export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { VEHICLE_SELECT, ensureVehicles, vehiclesView, onActiveRide, deleteVehicle } from '@/lib/driver-vehicles'

export async function OPTIONS() { return corsOptions() }

// DELETE → remove one of the driver's vehicles.
//   200 { success, ...GET /vehicles }   deleting the active one makes another active
//   404 NOT_FOUND
//   409 LAST_VEHICLE                    the only vehicle is never deleted
//   409 ON_RIDE                         not the active vehicle during a ride
export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    await connectDB()
    const d: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    await ensureVehicles(d)
    const r = await deleteVehicle(d, params.id)
    if (!r.ok) return withCors({ error: r.error, code: r.code }, r.status)
    const fresh: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    return withCors({ success: true, ...(await vehiclesView(fresh)), onRide: await onActiveRide(a.id) })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles/[id]]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
