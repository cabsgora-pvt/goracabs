export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import VehicleType from '@/models/VehicleType'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { eligibilityProblems, vehicleFamilyOf, CATEGORY_LABELS } from '@/lib/vehicle-tiers'
import { checkVehicleDocs } from '@/lib/vehicle-docs'
import {
  VEHICLE_SELECT, MAX_VEHICLES, ensureVehicles, vehiclesView, normalisePlate, plateLooksValid,
  findPlateOwner, notifyClaimAttempt, onActiveRide, ownedVehicleOf,
} from '@/lib/driver-vehicles'
import { SENT_FOR_REVIEW_MESSAGE } from '@/lib/vehicle-review'

export async function OPTIONS() { return corsOptions() }

// GET → { vehicles: [{ id, vehicleTypeId, vehicleTypeName, model, year,
//         registrationNumber, addedAt, active, vehicleType,
//         reviewStatus: 'pending'|'approved'|'rejected', reviewNote: string|null,
//         reviewedAt: ISO|null }], activeVehicleId,
//         alerts: [{ type: 'claim_attempt', registrationNumber, at }], onRide, maxVehicles }
// reviewStatus: admin approval (lib/vehicle-review) — only an approved vehicle
// can be made active; a missing value (older vehicles, the registration one)
// is 'approved'; a shared copy shows the owner's vehicle's.
// A driver from before this list existed gets their vehicle moved into it here.
export async function GET(req: NextRequest) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    await connectDB()
    const d: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    await ensureVehicles(d)
    return withCors({ ...(await vehiclesView(d)), onRide: await onActiveRide(d._id) })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

// POST { vehicleTypeId, model, year, registrationNumber, documents? } → add a vehicle.
//   documents: [{ type, frontUrl, backUrl?, number?, expiry? }] — the admin's
//   vehicle documents for its type (lib/vehicle-docs); not for a shared car.
//   400 DOCS_REQUIRED {missing:[{type,name}]}
//   201 { vehicle, message, ...GET }        stored as reviewStatus 'pending': usable
//                                           (POST …/{id}/activate) once an admin approves
//                                           its documents. A shared car follows the
//                                           owner's vehicle (usable at once if approved).
//   400 BAD_PLATE / BAD_MODEL / BAD_YEAR / BAD_TYPE
//   400 VEHICLE_NOT_ELIGIBLE {problems}     the tier's rules (lib/vehicle-tiers)
//   409 NOT_APPROVED                        only an approved driver adds vehicles
//   409 VEHICLE_ALREADY_ADDED               already in this driver's list
//   409 VEHICLE_ON_OTHER_ACCOUNT            on another live account — whose driver is told
//   409 VEHICLE_LIMIT                       MAX_VEHICLES already
//   429 RATE_LIMITED                        20 tries an hour
export async function POST(req: NextRequest) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    const body = await req.json().catch(() => ({} as any))

    const plate = normalisePlate(body.registrationNumber)
    if (!plateLooksValid(plate)) return withCors({ error: 'Enter a valid registration number', code: 'BAD_PLATE' }, 400)
    const model = typeof body.model === 'string' ? body.model.trim().slice(0, 60) : ''
    if (!model) return withCors({ error: 'Enter the vehicle model', code: 'BAD_MODEL' }, 400)
    const thisYear = new Date().getFullYear()
    const year = typeof body.year === 'number' ? body.year : /^\d{4}$/.test(String(body.year ?? '').trim()) ? Number(body.year) : NaN
    if (!Number.isInteger(year) || year < 1990 || year > thisYear + 1) {
      return withCors({ error: `Enter a model year between 1990 and ${thisYear + 1}`, code: 'BAD_YEAR' }, 400)
    }
    const typeId = String(body.vehicleTypeId ?? body.selectedVehicleTypeId ?? '')
    if (!(await limitHit(`vehicle-add:${a.id}`, 20, 60 * 60_000))) {
      return withCors({ error: 'Too many tries. Please try again later.', code: 'RATE_LIMITED' }, 429)
    }

    await connectDB()
    const vt: any = mongoose.isValidObjectId(typeId)
      ? await VehicleType.findById(typeId).select('name services category rank requirements isActive').lean() : null
    if (!vt?.name || vt.isActive === false) return withCors({ error: 'Choose a valid vehicle type', code: 'BAD_TYPE' }, 400)

    const d: any = await Driver.findById(a.id).select(VEHICLE_SELECT).lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    if (d.status !== 'approved') {
      return withCors({ error: 'You can add vehicles once your account is approved.', code: 'NOT_APPROVED' }, 409)
    }
    await ensureVehicles(d)
    const list: any[] = d.vehicles || []
    if (list.some(v => v.registrationNumber === plate)) {
      return withCors({ error: 'This vehicle is already in your list.', code: 'VEHICLE_ALREADY_ADDED' }, 409)
    }
    if (list.length >= MAX_VEHICLES) {
      return withCors({ error: `You can have up to ${MAX_VEHICLES} vehicles. Delete one to add another.`, code: 'VEHICLE_LIMIT' }, 409)
    }

    const otherAccount = () => withCors({
      error: 'This vehicle is already registered on another account. We have told that account. Once it is removed there, you can add it here — or ask the owner to share it with you in My vehicles.',
      code: 'VEHICLE_ON_OTHER_ACCOUNT',
    }, 409)
    // Another account owns this plate: allowed only when that owner has
    // shared it with this driver (shift taxis). The car's details are the
    // owner's; tier rules still apply to this driver.
    let sharedFrom: string | null = null
    let useVt: any = vt, useModel = model, useYear = year
    const owner: any = await findPlateOwner(plate, d._id)
    if (owner) {
      const ov = ownedVehicleOf(owner, plate)
      if (!ov || !(ov.sharedWith || []).map(String).includes(String(d._id))) {
        await notifyClaimAttempt(owner._id, plate)
        return otherAccount()
      }
      sharedFrom = String(owner._id)
      const ownerVt: any = (mongoose.isValidObjectId(String(ov.vehicleTypeId || '')) ? await VehicleType.findById(ov.vehicleTypeId).select('name services category rank requirements isActive').lean() : null)
        || await VehicleType.findOne({ name: ov.vehicleTypeName }).select('name services category rank requirements isActive').lean()
      if (!ownerVt || ownerVt.isActive === false) return withCors({ error: "This vehicle's type is not offered right now.", code: 'TYPE_UNAVAILABLE' }, 409)
      useVt = ownerVt; useModel = ov.model || model; useYear = Number.isInteger(ov.year) ? ov.year : year
    }

    // Same family as the vehicles already on the account (a car driver adds
    // cars, a bike driver bikes — scooters count as bikes). Older accounts
    // with mixed vehicles may add any of the families they already have.
    if (list.length) {
      const ids = list.map(v => String(v.vehicleTypeId || '')).filter(id => mongoose.isValidObjectId(id))
      const names = list.map(v => String(v.vehicleTypeName || '')).filter(Boolean)
      const have: any[] = await VehicleType.find({ $or: [{ _id: { $in: ids } }, { name: { $in: names } }] }).select('name category').lean()
      const families = new Set<string>(have.length ? have.map(vehicleFamilyOf) : names.map(n => vehicleFamilyOf({ name: n })))
      const fam = vehicleFamilyOf(useVt)
      if (families.size && !families.has(fam)) {
        const label = (k: string) => CATEGORY_LABELS[k] || (k.charAt(0).toUpperCase() + k.slice(1))
        const mine = Array.from(families).map(label).join(' / ')
        return withCors({
          error: `You drive a ${mine}. You can add another ${mine} only, not a ${label(fam)}.`,
          code: 'VEHICLE_CATEGORY_MISMATCH', allowed: Array.from(families),
        }, 409)
      }
    }

    const problems = eligibilityProblems(useVt, { vehicleModel: useModel, vehicleYear: useYear, rating: d.rating })
    if (problems.length) return withCors({ error: problems[0], code: 'VEHICLE_NOT_ELIGIBLE', problems }, 400)

    // The vehicle's own documents (RC, insurance… as the admin set them up).
    // A shared car is the owner's, whose documents are on their account.
    let documents: any[] | undefined
    if (!sharedFrom) {
      const vd = await checkVehicleDocs(body.documents, useVt.name, String(d._id))
      if ('missing' in vd) return withCors({ error: vd.error, code: 'DOCS_REQUIRED', missing: vd.missing }, 400)
      if (vd.docs.length) documents = vd.docs
    }

    // Admin approval (lib/vehicle-review): the captain's own vehicle waits for
    // an admin to check its documents. A shared car has no review of its own:
    // it follows the owner's vehicle (lib/driver-vehicles shareSourceOf).
    const now = new Date()
    const v = {
      _id: new mongoose.Types.ObjectId(),
      vehicleTypeId: String(useVt._id), vehicleTypeName: useVt.name, model: useModel, year: useYear,
      registrationNumber: plate, addedAt: now, source: sharedFrom ? 'shared' : 'app',
      ...(sharedFrom ? { sharedFrom } : { reviewStatus: 'pending', reviewSubmittedAt: now }),
      ...(documents ? { documents } : {}),
    }
    const res = await Driver.updateOne(
      { _id: d._id, status: 'approved', 'vehicles.registrationNumber': { $ne: plate }, [`vehicles.${MAX_VEHICLES - 1}`]: { $exists: false } },
      { $push: { vehicles: v } },
    )
    if (!res.modifiedCount) return withCors({ error: 'Could not add the vehicle. Please try again.', code: 'CONFLICT' }, 409)
    // Two accounts adding the same plate at the same moment: whoever is not
    // first takes theirs back out.
    const race: any = sharedFrom ? null : await findPlateOwner(plate, d._id)
    if (race) {
      await Driver.updateOne({ _id: d._id }, { $pull: { vehicles: { _id: v._id } } })
      return otherAccount()
    }

    const fresh: any = await Driver.findById(d._id).select(VEHICLE_SELECT).lean()
    const view = await vehiclesView(fresh)
    const added: any = view.vehicles.find(x => x.id === String(v._id))
    const st = added?.reviewStatus || 'pending'
    const message = !sharedFrom ? SENT_FOR_REVIEW_MESSAGE
      : st === 'approved' ? 'Vehicle added. You can use it now.'
      : st === 'pending' ? "Vehicle added. Gora is still checking the owner's documents for it. You can use it once they are approved."
      : "Vehicle added. The owner's documents for it were not approved yet. You can use it once they are."
    return withCors({ success: true, vehicle: added, message, ...view }, 201)
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
