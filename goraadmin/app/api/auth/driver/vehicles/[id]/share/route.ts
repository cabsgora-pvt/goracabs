export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import PushNotification from '@/models/PushNotification'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { normalizePhone } from '@/lib/phone'
import { pushToDriverAsync } from '@/lib/push'
import { driverLangOf, dt, renderDriverText } from '@/lib/driver-i18n'
import { VEHICLE_SELECT, MAX_CO_DRIVERS, ensureVehicles, vehiclesView, onActiveRide } from '@/lib/driver-vehicles'

export async function OPTIONS() { return corsOptions() }

// POST { phone } → share this (own) vehicle with another Gora Captain, for
// shift taxis: one car, two drivers. They can then add the plate in their
// own My vehicles; only one of them can be online with it at a time.
//   200 { success, ...GET /vehicles }
//   404 NOT_FOUND / DRIVER_NOT_FOUND · 400 BAD_PHONE / SELF
//   409 NOT_OWNER (a vehicle shared with you) · ALREADY_SHARED · SHARE_LIMIT
//   429 RATE_LIMITED
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    const b = await req.json().catch(() => ({} as any))
    const phone = normalizePhone(b?.phone)
    if (!phone) return withCors({ error: 'Enter a valid 10-digit mobile number', code: 'BAD_PHONE' }, 400)
    if (!(await limitHit(`vehicle-share:${a.id}`, 20, 60 * 60_000))) {
      return withCors({ error: 'Too many tries. Please try again later.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const d: any = await Driver.findById(a.id).select(`${VEHICLE_SELECT} name`).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    await ensureVehicles(d)
    const v = (d.vehicles || []).find((x: any) => String(x._id) === String(params.id))
    if (!v) return withCors({ error: 'Vehicle not found', code: 'NOT_FOUND' }, 404)
    if (v.sharedFrom) return withCors({ error: 'Only the owner can share this vehicle.', code: 'NOT_OWNER' }, 409)

    const co: any = await Driver.findOne({ phone, status: { $ne: 'deleted' } }).select('_id name').lean()
    if (!co) return withCors({ error: 'No Gora Captain has this number. Ask them to sign up first.', code: 'DRIVER_NOT_FOUND' }, 404)
    if (String(co._id) === String(d._id)) return withCors({ error: 'That is your own number.', code: 'SELF' }, 400)
    const current: string[] = (v.sharedWith || []).map(String)
    if (current.includes(String(co._id))) return withCors({ error: `${v.registrationNumber} is already shared with ${co.name || 'this driver'}.`, code: 'ALREADY_SHARED' }, 409)
    if (current.length >= MAX_CO_DRIVERS) return withCors({ error: `A vehicle can be shared with up to ${MAX_CO_DRIVERS} co-drivers.`, code: 'SHARE_LIMIT' }, 409)

    const res = await Driver.updateOne(
      { _id: d._id, vehicles: { $elemMatch: { _id: v._id, [`sharedWith.${MAX_CO_DRIVERS - 1}`]: { $exists: false } } } },
      { $addToSet: { 'vehicles.$.sharedWith': String(co._id) } },
    )
    if (!res.modifiedCount) return withCors({ error: 'Could not share the vehicle. Please try again.', code: 'CONFLICT' }, 409)

    // In the co-driver's app language (lib/driver-i18n), feed row and push alike.
    const lang = await driverLangOf(co._id)
    const title = dt(lang, 'vehicle.shared.title')
    const message = renderDriverText(lang, { key: 'vehicle.shared.body', params: { name: d.name || { key: 'vehicle.shared.someone' }, plate: v.registrationNumber } })
    await PushNotification.create({ title, message, target: 'specific', targetUserId: String(co._id), sentAt: new Date(), deliveredCount: 1 }).catch(() => {})
    pushToDriverAsync(co._id, { title, body: message, channelId: 'general', data: { type: 'vehicle_shared', plate: v.registrationNumber } })

    const fresh: any = await Driver.findById(d._id).select(VEHICLE_SELECT).lean()
    return withCors({ success: true, ...(await vehiclesView(fresh)), onRide: await onActiveRide(d._id) })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles/[id]/share]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
