export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { checkVehicleDocs } from '@/lib/vehicle-docs'
import { VEHICLE_SELECT, ensureVehicles, vehiclesView, onActiveRide, deleteVehicle, ownReview, vehicleTypeOf } from '@/lib/driver-vehicles'
import { SENT_FOR_REVIEW_MESSAGE } from '@/lib/vehicle-review'

export async function OPTIONS() { return corsOptions() }

// PUT { documents: [{ type, frontUrl, backUrl?, number?, expiry? }] } → send a
// vehicle's documents again (same shape as POST /vehicles) while it waits for
// the admin or after the admin turned it down (lib/vehicle-review). The
// documents are checked for the vehicle's type (lib/vehicle-docs), stored, and
// the vehicle is pending again (the reject reason is cleared).
//   200 { success, vehicle, message, ...GET /vehicles }
//   400 DOCS_REQUIRED {missing:[{type,name}]}
//   404 NOT_FOUND
//   409 VEHICLE_ALREADY_APPROVED            approved vehicles keep their documents
//   409 NOT_OWNER                           a shared car: the owner sends them
//   409 NOT_APPROVED                        only an approved driver
//   429 RATE_LIMITED                        20 tries an hour
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    const body = await req.json().catch(() => ({} as any))
    if (!(await limitHit(`vehicle-resubmit:${a.id}`, 20, 60 * 60_000))) {
      return withCors({ error: 'Too many tries. Please try again later.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const d: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    if (d.status !== 'approved') {
      return withCors({ error: 'You can change vehicles once your account is approved.', code: 'NOT_APPROVED' }, 409)
    }
    await ensureVehicles(d)
    const v = (d.vehicles || []).find((x: any) => String(x._id) === String(params.id))
    if (!v) return withCors({ error: 'Vehicle not found', code: 'NOT_FOUND' }, 404)
    if (v.sharedFrom) {
      return withCors({ error: "This vehicle is shared with you. Its owner uploads its documents.", code: 'NOT_OWNER' }, 409)
    }
    const already = () => withCors({ error: 'This vehicle is already approved. Its documents cannot be changed here.', code: 'VEHICLE_ALREADY_APPROVED', reviewStatus: 'approved' }, 409)
    if (ownReview(v).status === 'approved') return already()

    const vt: any = await vehicleTypeOf(v)
    const vd = await checkVehicleDocs(body.documents, String(vt?.name || v.vehicleTypeName || ''), String(d._id))
    if ('missing' in vd) return withCors({ error: vd.error, code: 'DOCS_REQUIRED', missing: vd.missing }, 400)

    // Atomic: only while it is still pending / rejected (never an approved one,
    // which may be the active vehicle).
    const res = await Driver.updateOne(
      { _id: d._id, vehicles: { $elemMatch: { _id: v._id, reviewStatus: { $in: ['pending', 'rejected'] } } } },
      {
        $set: { 'vehicles.$.documents': vd.docs, 'vehicles.$.reviewStatus': 'pending', 'vehicles.$.reviewSubmittedAt': new Date() },
        $unset: { 'vehicles.$.reviewNote': 1 },
      },
    )
    if (!res.matchedCount) {
      const now: any = await Driver.findById(d._id).select('vehicles').lean()
      const cur = (now?.vehicles || []).find((x: any) => String(x._id) === String(v._id))
      if (!cur) return withCors({ error: 'Vehicle not found', code: 'NOT_FOUND' }, 404)
      if (ownReview(cur).status === 'approved') return already()
      return withCors({ error: 'Your vehicles changed. Please try again.', code: 'CONFLICT' }, 409)
    }
    const fresh: any = await Driver.findById(d._id).select(VEHICLE_SELECT).lean()
    const view = await vehiclesView(fresh)
    return withCors({
      success: true, vehicle: view.vehicles.find(x => x.id === String(v._id)), message: SENT_FOR_REVIEW_MESSAGE,
      ...view, onRide: await onActiveRide(d._id),
    })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles/[id]] PUT', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

// DELETE → remove one of the driver's vehicles.
//   200 { success, ...GET /vehicles }   deleting the active one makes another (approved) one active
//   404 NOT_FOUND
//   409 LAST_VEHICLE                    the only vehicle is never deleted
//   409 NO_APPROVED_VEHICLE             the active one, while every other waits for the admin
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
