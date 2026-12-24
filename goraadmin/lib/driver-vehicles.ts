// ─────────────────────────────────────────────────────────────────────────────
// A driver's vehicles ("My vehicles" in the driver app).
//
// Driver.vehicles[] holds every vehicle; Driver.activeVehicleId says which one
// the driver drives now. Dispatch, fares and every ride screen keep reading the
// flat fields (selectedVehicleTypeId/Name, vehicleType, vehicleNumber,
// vehicleRegistrationNumber, vehicleModel, vehicleYear): making a vehicle
// active copies it into them (dispatchFieldsFor).
//
// Rules (the client's, 2026-11; admin approval added 2026-12-23):
//   • a vehicle added in the app must meet its tier's rules
//     (lib/vehicle-tiers eligibilityProblems) and then waits for an admin to
//     check its documents (reviewStatus 'pending', lib/vehicle-review). Only
//     an approved vehicle can be made active, so dispatch (which reads the
//     flat fields) never uses the type of one nobody has checked. A missing
//     reviewStatus is approved (older vehicles, the registration vehicle); a
//     shared copy follows the owner's vehicle;
//   • one registration number, one account: a plate already on another live
//     account is refused (409 VEHICLE_ON_OTHER_ACCOUNT) and that account's
//     driver is told someone tried; once they delete it, it can be added here;
//   • not switched / the active one not deleted during a ride;
//   • the last vehicle is never deleted.
//
// Drivers from before the list existed have only the flat fields: ensureVehicles
// moves that vehicle into vehicles[0] (and makes it active) the first time the
// list is read.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import VehicleType from '@/models/VehicleType'
import PushNotification from '@/models/PushNotification'
import { pushToDriverAsync } from '@/lib/push'
import { driverLangOf, dt } from '@/lib/driver-i18n'
import { limitHit } from '@/lib/rate-limit'
import { ACTIVE_STATUSES } from '@/lib/ride-view'
import { categoryOf, rankOf, CATEGORY_LABELS } from '@/lib/vehicle-tiers'

export const MAX_VEHICLES = 10
/** One "someone tried to add your vehicle" notification per plate per window. */
export const CLAIM_NOTIFY_WINDOW_MS = 6 * 60 * 60_000
/** Alerts older than this are not shown in the app. */
export const ALERT_MAX_AGE_MS = 30 * 864e5

/** The fields every vehicles route reads. */
export const VEHICLE_SELECT = 'status registrationStep vehicles activeVehicleId selectedVehicleTypeId selectedVehicleTypeName vehicleType vehicleRegistrationNumber vehicleNumber vehicleModel vehicleYear createdAt rating vehicleClaimAttempts vehicleAlertsSeenAt'

/** "rj 19-ab 1234" → "RJ19AB1234": upper-case letters and digits only. */
export function normalisePlate(v: any): string {
  return String(v ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 15)
}

/** A plausible Indian registration number once normalised (4–15 letters / digits, at least one of each). */
export function plateLooksValid(plate: string): boolean {
  return /^[A-Z0-9]{4,15}$/.test(plate) && /[A-Z]/.test(plate) && /[0-9]/.test(plate)
}

/** Matches an older, un-normalised plate field ("RJ 19 AB-1234") for `plate`. */
export function legacyPlateRegex(plate: string): RegExp {
  // plate is [A-Z0-9] only (normalisePlate), so no escaping is needed.
  return new RegExp('^[^A-Za-z0-9]*' + plate.split('').join('[^A-Za-z0-9]*') + '[^A-Za-z0-9]*$', 'i')
}

/**
 * Moves an older driver's single vehicle (the flat fields) into vehicles[0]
 * and makes it active; repairs an activeVehicleId that points at nothing.
 * Takes a lean driver with VEHICLE_SELECT fields, persists, and returns it
 * with `vehicles` / `activeVehicleId` filled in.
 */
export async function ensureVehicles(d: any): Promise<any> {
  if (!d?._id) return d
  const list: any[] = Array.isArray(d.vehicles) ? d.vehicles : []
  if (list.length) {
    if (!list.some(v => String(v._id) === String(d.activeVehicleId || ''))) {
      const plate = normalisePlate(d.vehicleRegistrationNumber || d.vehicleNumber)
      // An approved vehicle first (one waiting for the admin is never active).
      const ok = (v: any) => ownReview(v).status === 'approved'
      const pick = (plate && list.find(v => v.registrationNumber === plate && ok(v))) || list.find(ok)
        || (plate && list.find(v => v.registrationNumber === plate)) || list[0]
      await Driver.updateOne({ _id: d._id }, { $set: { activeVehicleId: String(pick._id) } })
      d.activeVehicleId = String(pick._id)
    }
    return d
  }
  const plate = normalisePlate(d.vehicleRegistrationNumber || d.vehicleNumber)
  const typeName = String(d.selectedVehicleTypeName || d.vehicleType || '')
  if (!plate && !typeName) return d // nothing chosen yet (registration not that far)
  const v = {
    _id: new mongoose.Types.ObjectId(),
    vehicleTypeId: String(d.selectedVehicleTypeId || ''),
    vehicleTypeName: typeName,
    model: String(d.vehicleModel || ''),
    year: Number.isInteger(d.vehicleYear) ? d.vehicleYear : null,
    registrationNumber: plate,
    addedAt: d.createdAt ? new Date(d.createdAt) : new Date(),
    source: 'registration',
  }
  const res = await Driver.updateOne(
    { _id: d._id, $or: [{ vehicles: { $exists: false } }, { vehicles: { $size: 0 } }, { vehicles: null }] },
    { $set: { vehicles: [v], activeVehicleId: String(v._id) } },
  )
  if (res.modifiedCount) {
    d.vehicles = [v]
    d.activeVehicleId = String(v._id)
    return d
  }
  // Moved by a request running at the same time: read what it wrote.
  const fresh: any = await Driver.findById(d._id).select('vehicles activeVehicleId').lean()
  d.vehicles = fresh?.vehicles || []
  d.activeVehicleId = fresh?.activeVehicleId || null
  return d
}

/** The vehicle type a vehicle points at: by id, else by its stored name. */
export async function vehicleTypeOf(v: any): Promise<any | null> {
  const id = String(v?.vehicleTypeId || '')
  if (mongoose.isValidObjectId(id)) {
    const vt = await VehicleType.findById(id).select('name services category rank requirements isActive imageUrl').lean()
    if (vt) return vt
  }
  const name = String(v?.vehicleTypeName || '')
  return name ? VehicleType.findOne({ name }).select('name services category rank requirements isActive imageUrl').lean() : null
}

/** The flat fields dispatch reads, for vehicle `v` of type `vt` (null = keep the stored name). */
export function dispatchFieldsFor(v: any, vt: any | null): Record<string, any> {
  const name = String(vt?.name || v.vehicleTypeName || '')
  const services: string[] = vt?.services || []
  // Same as register/vehicle: a delivery-only type (Mini Truck) gets no taxi
  // rides, so parcel requests are switched on or it would get nothing at all.
  const deliveryOnly = services.includes('delivery') && !services.includes('taxi')
  return {
    selectedVehicleTypeId: vt?._id ? String(vt._id) : String(v.vehicleTypeId || ''),
    selectedVehicleTypeName: name,
    vehicleType: name,
    vehicleRegistrationNumber: v.registrationNumber || '',
    vehicleNumber: v.registrationNumber || '',
    vehicleModel: v.model || '',
    vehicleYear: Number.isInteger(v.year) ? v.year : null,
    ...(deliveryOnly ? { acceptsDelivery: true } : {}),
  }
}

/** True while the driver has a ride accepted / arrived / ongoing. */
export async function onActiveRide(driverId: any): Promise<boolean> {
  return !!(await Ride.exists({ driverId, status: { $in: ACTIVE_STATUSES } }))
}

/**
 * Another live account (not `excludeId`) that OWNS `plate`: in its vehicle
 * list (a copy another driver shared with it does not count), or — for an
 * account whose list was never built — in the older flat fields.
 */
export async function findPlateOwner(plate: string, excludeId: any): Promise<any | null> {
  if (!plate) return null
  const rx = legacyPlateRegex(plate)
  const noList = { $or: [{ vehicles: { $exists: false } }, { vehicles: null }, { vehicles: { $size: 0 } }] }
  return Driver.findOne({
    _id: { $ne: excludeId },
    status: { $ne: 'deleted' },
    $or: [
      { vehicles: { $elemMatch: { registrationNumber: plate, $or: [{ sharedFrom: null }, { sharedFrom: { $exists: false } }, { sharedFrom: '' }] } } },
      { $and: [noList, { $or: [{ vehicleRegistrationNumber: rx }, { vehicleNumber: rx }] }] },
    ],
  }).select('_id name vehicles').lean()
}

/** The owner's own vehicle with `plate` (null when it is not in their list). */
export function ownedVehicleOf(owner: any, plate: string): any | null {
  return (owner?.vehicles || []).find((v: any) => v.registrationNumber === plate && !v.sharedFrom) || null
}

/** Whether the owner still shares `plate` with `driverId`. */
export async function shareStillActive(ownerId: any, plate: string, driverId: any): Promise<boolean> {
  if (!ownerId) return false
  const o: any = await Driver.findOne({ _id: ownerId, status: { $ne: 'deleted' } }).select('vehicles').lean()
  const v = ownedVehicleOf(o, plate)
  return !!v && (v.sharedWith || []).map(String).includes(String(driverId))
}

// ── Admin approval of vehicles added in the app (2026-12-23) ─────────────────
export type ReviewStatus = 'pending' | 'approved' | 'rejected'
export type VehicleReview = { status: ReviewStatus; note: string | null; reviewedAt: Date | null }

/**
 * A vehicle's own review. A missing reviewStatus is approved: every vehicle
 * from before the approval step, and the registration vehicle (checked with
 * the driver's own approval).
 */
export function ownReview(v: any): VehicleReview {
  const s = v?.reviewStatus
  return {
    status: s === 'pending' || s === 'rejected' ? s : 'approved',
    note: v?.reviewNote ? String(v.reviewNote) : null,
    reviewedAt: v?.reviewedAt ? new Date(v.reviewedAt) : null,
  }
}

/**
 * The owner's own vehicle behind a shared copy (null when it is gone) and
 * whether it is still shared with `driverId`. A shared copy has no documents
 * or review of its own: the owner's vehicle decides.
 */
export async function shareSourceOf(v: any, driverId: any): Promise<{ ov: any | null; active: boolean }> {
  if (!v?.sharedFrom || !mongoose.isValidObjectId(String(v.sharedFrom))) return { ov: null, active: false }
  const o: any = await Driver.findOne({ _id: v.sharedFrom, status: { $ne: 'deleted' } }).select('vehicles').lean()
  const ov = ownedVehicleOf(o, v.registrationNumber)
  return { ov, active: !!ov && (ov.sharedWith || []).map(String).includes(String(driverId)) }
}

/** "photo blurred." → "photo blurred" (the reason is put inside a sentence). */
export function reasonInSentence(note: any): string {
  return String(note ?? '').trim().replace(/[\s.।!]+$/u, '')
}

/**
 * The 409 body for a vehicle that may not be used yet (made active / driven
 * online), or null when it is approved. Old captain apps show `error` as it
 * is, so it is plain English.
 */
export function notApprovedRefusal(review: VehicleReview, shared = false): { code: 'VEHICLE_NOT_APPROVED'; reviewStatus: ReviewStatus; error: string } | null {
  if (review.status === 'approved') return null
  const why = reasonInSentence(review.note)
  const error = review.status === 'pending'
    ? 'This vehicle is waiting for Gora to check its documents. You can use it once it is approved.'
    : shared
      ? `The owner's documents for this vehicle were not approved${why ? `: ${why}` : ''}. Ask the owner to upload them again.`
      : `This vehicle was not approved: ${why || 'its documents could not be accepted'}. Upload its documents again from My vehicles.`
  return { code: 'VEHICLE_NOT_APPROVED', reviewStatus: review.status, error }
}

/** Whether vehicle `v` of driver `driverId` may become the active one (approved; a shared one: still shared and the owner's approved). */
async function usableVehicle(v: any, driverId: any): Promise<boolean> {
  if (!v?.sharedFrom) return ownReview(v).status === 'approved'
  const src = await shareSourceOf(v, driverId)
  return src.active && ownReview(src.ov).status === 'approved'
}

export const MAX_CO_DRIVERS = 3

/**
 * A co-driver counts as driving the shared car only while their app is alive:
 * a location in this window (the same 15 min as lib/dispatch STALE_ONLINE), or
 * a trip at its pickup / under way. An "online" flag left behind by a dead
 * phone no longer locks the car for everyone else.
 */
export const CO_DRIVER_FRESH_MS = 15 * 60_000

/**
 * Going online: the active vehicle must be approved by an admin (it always
 * is — activateVehicle refuses any other — but this is the last gate), may
 * not be one another driver is online with right now (a shared car is driven
 * by one person at a time), and a borrowed vehicle needs the owner's share to
 * still be in place (and the owner's vehicle to be approved).
 */
export async function vehicleOnlineProblem(d: any): Promise<{ code: string; error: string; reviewStatus?: ReviewStatus } | null> {
  const list: any[] = d?.vehicles || []
  const active = list.find(v => String(v._id) === String(d?.activeVehicleId || ''))
  if (active && !active.sharedFrom) {
    const no = notApprovedRefusal(ownReview(active))
    if (no) return no
  }
  const plate = active?.registrationNumber || normalisePlate(d?.vehicleRegistrationNumber || d?.vehicleNumber)
  if (!plate) return null
  if (active?.sharedFrom) {
    const src = await shareSourceOf(active, d._id)
    if (!src.active) {
      return { code: 'VEHICLE_SHARE_REMOVED', error: `The owner of ${plate} has removed your access. Choose another vehicle in My vehicles.` }
    }
    const no = notApprovedRefusal(ownReview(src.ov), true)
    if (no) return no
  }
  // Only a car shared through My vehicles is limited to one driver at a time.
  // Accounts that already carried the same plate before plates became unique
  // keep working as they always did.
  const shared = !!active?.sharedFrom || (active?.sharedWith || []).length > 0
  if (!shared) return null
  const online: any[] = await Driver.find({
    _id: { $ne: d._id }, isOnline: true, status: { $ne: 'deleted' },
    $or: [{ vehicleRegistrationNumber: legacyPlateRegex(plate) }, { vehicleNumber: legacyPlateRegex(plate) }],
  }).select('name locationUpdatedAt').limit(10).lean()
  const fresh = Date.now() - CO_DRIVER_FRESH_MS
  let busy: any = online.find(o => o.locationUpdatedAt && new Date(o.locationUpdatedAt).getTime() >= fresh)
  if (!busy && online.length) {
    const onTrip: any = await Ride.findOne({ driverId: { $in: online.map(o => o._id) }, status: { $in: ['arrived', 'ongoing'] } }).select('driverId').lean()
    if (onTrip) busy = online.find(o => String(o._id) === String(onTrip.driverId))
  }
  if (busy) return { code: 'VEHICLE_IN_USE', error: `${plate} is being driven by ${busy.name || 'another driver'} right now. Go online once they go offline.` }
  return null
}

/** "98xxxxxx12" → "98•••••12" */
function maskPhone(p: any): string {
  const s = String(p || '')
  return s.length >= 6 ? `${s.slice(0, 2)}${'•'.repeat(Math.max(0, s.length - 4))}${s.slice(-2)}` : s
}

/**
 * Tells the driver who has `plate` that someone tried to add it to another
 * account: an alert in My vehicles, an entry in their notifications and a push.
 * At most once per plate every CLAIM_NOTIFY_WINDOW_MS (a retry loop is not spam).
 */
export async function notifyClaimAttempt(ownerId: any, plate: string): Promise<boolean> {
  if (!(await limitHit(`vehicle-claim:${ownerId}:${plate}`, 1, CLAIM_NOTIFY_WINDOW_MS))) return false
  const now = new Date()
  // In the owner's app language (lib/driver-i18n), feed row and push alike.
  const lang = await driverLangOf(ownerId)
  const title = dt(lang, 'vehicle.claim.title')
  const message = dt(lang, 'vehicle.claim.body', { plate })
  await Driver.updateOne({ _id: ownerId }, {
    $push: { vehicleClaimAttempts: { $each: [{ registrationNumber: plate, at: now }], $slice: -10 } },
  }).catch(() => {})
  await PushNotification.create({
    title, message, target: 'specific', targetUserId: String(ownerId), sentAt: now, deliveredCount: 1,
  }).catch(() => {})
  pushToDriverAsync(ownerId, { title, body: message, channelId: 'general', data: { type: 'vehicle_claim', plate } })
  return true
}

/** Name → type for the vehicles' types, in one query. */
async function typesFor(list: any[]): Promise<{ byId: Map<string, any>; byName: Map<string, any> }> {
  const ids = list.map(v => String(v.vehicleTypeId || '')).filter(id => mongoose.isValidObjectId(id))
  const names = list.map(v => String(v.vehicleTypeName || '')).filter(Boolean)
  const rows: any[] = ids.length || names.length
    ? await VehicleType.find({ $or: [{ _id: { $in: ids } }, { name: { $in: names } }] }).select('name imageUrl category rank capacity services').lean()
    : []
  return {
    byId: new Map(rows.map(t => [String(t._id), t])),
    byName: new Map(rows.map(t => [String(t.name), t])),
  }
}

/**
 * What the app gets for a driver's vehicles: the list (active first marked),
 * and the alerts. Each vehicle carries its review (reviewStatus always one of
 * pending / approved / rejected; a shared copy shows the owner's vehicle's).
 * `admin`: also who reviewed it and when it was sent (admin pages only).
 */
export async function vehiclesView(d: any, opts: { admin?: boolean } = {}) {
  const list: any[] = Array.isArray(d?.vehicles) ? d.vehicles : []
  const { byId, byName } = await typesFor(list)
  // Names for co-drivers (on owned vehicles) and owners (on borrowed ones).
  const otherIds = Array.from(new Set(list.flatMap(v => [...(v.sharedWith || []), ...(v.sharedFrom ? [v.sharedFrom] : [])]).map(String)))
    .filter(id => mongoose.isValidObjectId(id))
  const others: any[] = otherIds.length ? await Driver.find({ _id: { $in: otherIds } }).select('name phone vehicles status').lean() : []
  const byOther = new Map(others.map(o => [String(o._id), o]))
  const vehicles = list.map(v => {
    const t = byId.get(String(v.vehicleTypeId || '')) || byName.get(String(v.vehicleTypeName || ''))
    const category = t ? categoryOf(t) : ''
    const review = v.sharedFrom ? (() => {
      const o = byOther.get(String(v.sharedFrom))
      const ov = o && o.status !== 'deleted' ? ownedVehicleOf(o, v.registrationNumber) : null
      return ownReview(ov || v)
    })() : ownReview(v)
    return {
      id: String(v._id),
      vehicleTypeId: String(v.vehicleTypeId || ''),
      vehicleTypeName: String(t?.name || v.vehicleTypeName || ''),
      model: v.model || '',
      year: Number.isInteger(v.year) ? v.year : null,
      registrationNumber: v.registrationNumber || '',
      addedAt: v.addedAt || null,
      source: v.source || 'app',
      documents: Array.isArray(v.documents) ? v.documents : [],
      active: String(v._id) === String(d.activeVehicleId || ''),
      owned: !v.sharedFrom,
      sharedWith: v.sharedFrom ? [] : (v.sharedWith || []).map((id: any) => {
        const o = byOther.get(String(id))
        return { id: String(id), name: o?.name || 'Driver', phoneMasked: maskPhone(o?.phone) }
      }),
      sharedFrom: v.sharedFrom ? { id: String(v.sharedFrom), name: byOther.get(String(v.sharedFrom))?.name || 'Owner' } : null,
      shareActive: v.sharedFrom ? (() => {
        const o = byOther.get(String(v.sharedFrom))
        const ov = o && o.status !== 'deleted' ? ownedVehicleOf(o, v.registrationNumber) : null
        return !!ov && (ov.sharedWith || []).map(String).includes(String(d._id))
      })() : true,
      vehicleType: t ? {
        _id: String(t._id), name: t.name, imageUrl: t.imageUrl || '', capacity: t.capacity,
        services: t.services || [], category, categoryLabel: CATEGORY_LABELS[category] || category, rank: rankOf(t),
      } : null,
      reviewStatus: review.status,
      reviewNote: review.note,
      reviewedAt: review.reviewedAt ? review.reviewedAt.toISOString() : null,
      ...(opts.admin ? {
        reviewedBy: v.sharedFrom ? null : (v.reviewedBy || null),
        reviewSubmittedAt: v.reviewSubmittedAt ? new Date(v.reviewSubmittedAt).toISOString() : null,
      } : {}),
    }
  })
  const seen = d?.vehicleAlertsSeenAt ? new Date(d.vehicleAlertsSeenAt).getTime() : 0
  const oldest = Date.now() - ALERT_MAX_AGE_MS
  const alerts = (Array.isArray(d?.vehicleClaimAttempts) ? d.vehicleClaimAttempts : [])
    .filter((a: any) => a?.at && new Date(a.at).getTime() > Math.max(seen, oldest))
    .map((a: any) => ({ type: 'claim_attempt', registrationNumber: a.registrationNumber || '', at: a.at }))
    .reverse()
  return { vehicles, activeVehicleId: d?.activeVehicleId || null, alerts, maxVehicles: MAX_VEHICLES }
}

export type VehicleOutcome =
  | { ok: true; unchanged?: boolean; active?: any }
  | { ok: false; status: number; code: string; error: string; reviewStatus?: ReviewStatus }

const sameId = (a: any, b: any) => String(a ?? '') === String(b ?? '')

/**
 * The other vehicle that takes over when the active one goes: the first
 * approved one (usableVehicle) whose type is still offered. Never one waiting
 * for the admin, so its type cannot reach dispatch this way either.
 */
async function successorOf(list: any[], goingId: any, driverId: any): Promise<{ v: any; vt: any | null } | null> {
  const others = list.filter(x => !sameId(x._id, goingId))
  let fallback: { v: any; vt: any | null } | null = null
  for (const v of others) {
    if (!(await usableVehicle(v, driverId))) continue
    const vt = await vehicleTypeOf(v)
    if (vt && vt.isActive !== false) return { v, vt }
    fallback ??= { v, vt }
  }
  return fallback
}

/**
 * Makes vehicle `vehicleId` of driver `d` (lean, VEHICLE_SELECT, after
 * ensureVehicles) the active one and copies it into the dispatch fields.
 * Refused during a ride, for a type that is no longer offered, and for a
 * driver who is not approved.
 */
export async function activateVehicle(d: any, vehicleId: any): Promise<VehicleOutcome> {
  const list: any[] = d?.vehicles || []
  const v = list.find(x => sameId(x._id, vehicleId))
  if (!v) return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Vehicle not found' }
  if (sameId(d.activeVehicleId, v._id)) return { ok: true, unchanged: true, active: v }
  if (d.status !== 'approved') return { ok: false, status: 409, code: 'NOT_APPROVED', error: 'You can switch vehicles once your account is approved.' }
  // Admin approval: a vehicle waiting for its documents to be checked (or
  // turned down) never becomes active. A shared one needs the owner's share
  // to still be in place and the owner's vehicle to be approved.
  if (v.sharedFrom) {
    const src = await shareSourceOf(v, d._id)
    if (!src.active) {
      return { ok: false, status: 409, code: 'VEHICLE_SHARE_REMOVED', error: `The owner of ${v.registrationNumber} has removed your access. Choose another vehicle in My vehicles.` }
    }
    const no = notApprovedRefusal(ownReview(src.ov), true)
    if (no) return { ok: false, status: 409, ...no }
  } else {
    const no = notApprovedRefusal(ownReview(v))
    if (no) return { ok: false, status: 409, ...no }
  }
  if (await onActiveRide(d._id)) return { ok: false, status: 409, code: 'ON_RIDE', error: 'Finish your ride before switching vehicles.' }
  const vt = await vehicleTypeOf(v)
  if (!vt || vt.isActive === false) {
    return { ok: false, status: 409, code: 'TYPE_UNAVAILABLE', error: `${v.vehicleTypeName || 'This vehicle type'} is not offered right now. Contact support.` }
  }
  // Atomic on the review too: only while the vehicle is not pending / rejected.
  const res = await Driver.updateOne(
    { _id: d._id, vehicles: { $elemMatch: { _id: v._id, reviewStatus: { $nin: ['pending', 'rejected'] } } } },
    { $set: { activeVehicleId: String(v._id), ...dispatchFieldsFor(v, vt), 'vehicles.$.vehicleTypeName': vt.name } },
  )
  if (!res.matchedCount) return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Vehicle not found' }
  return { ok: true, active: v }
}

/**
 * Deletes vehicle `vehicleId` of driver `d`. The last vehicle is never
 * deleted. Deleting the active one makes another active (copied into the
 * dispatch fields) and is refused during a ride. Shared by the driver app and
 * the admin's driver page.
 */
export async function deleteVehicle(d: any, vehicleId: any): Promise<VehicleOutcome> {
  const list: any[] = d?.vehicles || []
  const v = list.find(x => sameId(x._id, vehicleId))
  if (!v) return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Vehicle not found' }
  if (list.length <= 1) {
    return { ok: false, status: 409, code: 'LAST_VEHICLE', error: 'You need at least one vehicle. Add another vehicle before deleting this one.' }
  }
  if (!sameId(d.activeVehicleId, v._id)) {
    const res = await Driver.updateOne(
      { _id: d._id, activeVehicleId: { $ne: String(v._id) }, 'vehicles.1': { $exists: true } },
      { $pull: { vehicles: { _id: v._id } } },
    )
    if (!res.modifiedCount) return { ok: false, status: 409, code: 'CONFLICT', error: 'Your vehicles changed. Please try again.' }
    return { ok: true }
  }
  if (await onActiveRide(d._id)) {
    return { ok: false, status: 409, code: 'ON_RIDE', error: 'You are on a ride with this vehicle. Delete it after the ride.' }
  }
  const next = await successorOf(list, v._id, d._id)
  // The others are all waiting for the admin (or turned down): one of them
  // must be approved before the vehicle in use can go.
  if (!next) {
    return { ok: false, status: 409, code: 'NO_APPROVED_VEHICLE', error: 'This is the vehicle in use. Another vehicle has to be approved before this one can be deleted.' }
  }
  const res = await Driver.updateOne(
    { _id: d._id, activeVehicleId: String(v._id), vehicles: { $elemMatch: { _id: next.v._id, reviewStatus: { $nin: ['pending', 'rejected'] } } }, 'vehicles.1': { $exists: true } },
    {
      $pull: { vehicles: { _id: v._id } },
      $set: { activeVehicleId: String(next.v._id), ...dispatchFieldsFor(next.v, next.vt) },
    },
  )
  if (!res.modifiedCount) return { ok: false, status: 409, code: 'CONFLICT', error: 'Your vehicles changed. Please try again.' }
  return { ok: true, active: next.v }
}

/**
 * The flat vehicle fields were edited directly (the admin's driver form, a
 * registration re-done after a rejection): copy them into the active vehicle
 * of the list so the two never disagree. `d` is the driver after the edit.
 * Admin approval: this only writes flat → list (the flat fields were set by
 * the admin, or by the registration the admin's driver approval checks); it
 * never moves a vehicle waiting for review into the dispatch fields, and the
 * active vehicle is always an approved one (activateVehicle / successorOf).
 */
export async function syncActiveFromFlat(d: any): Promise<void> {
  if (!d?._id || !Array.isArray(d.vehicles) || !d.vehicles.length) return
  const active = d.vehicles.find((v: any) => String(v._id) === String(d.activeVehicleId || ''))
  if (!active) return
  const plate = normalisePlate(d.vehicleRegistrationNumber || d.vehicleNumber)
  const typeName = String(d.selectedVehicleTypeName || d.vehicleType || active.vehicleTypeName || '')
  // The admin form sets the type by NAME only: the id follows the name.
  const vt: any = typeName ? await VehicleType.findOne({ name: typeName }).select('_id').lean() : null
  const typeId = vt?._id ? String(vt._id) : String(d.selectedVehicleTypeId || active.vehicleTypeId || '')
  await Driver.updateOne(
    { _id: d._id },
    {
      $set: {
        ...(vt?._id && String(d.selectedVehicleTypeId || '') !== typeId ? { selectedVehicleTypeId: typeId } : {}),
        'vehicles.$[a].vehicleTypeId': typeId,
        'vehicles.$[a].vehicleTypeName': typeName,
        'vehicles.$[a].model': String(d.vehicleModel ?? active.model ?? ''),
        'vehicles.$[a].year': Number.isInteger(d.vehicleYear) ? d.vehicleYear : null,
        'vehicles.$[a].registrationNumber': plate || active.registrationNumber || '',
      },
    },
    { arrayFilters: [{ 'a._id': active._id }] },
  )
}
