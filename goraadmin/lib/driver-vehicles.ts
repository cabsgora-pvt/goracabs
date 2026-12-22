// ─────────────────────────────────────────────────────────────────────────────
// A driver's vehicles ("My vehicles" in the driver app).
//
// Driver.vehicles[] holds every vehicle; Driver.activeVehicleId says which one
// the driver drives now. Dispatch, fares and every ride screen keep reading the
// flat fields (selectedVehicleTypeId/Name, vehicleType, vehicleNumber,
// vehicleRegistrationNumber, vehicleModel, vehicleYear): making a vehicle
// active copies it into them (dispatchFieldsFor).
//
// Rules (the client's, 2026-11):
//   • no admin approval — a vehicle that meets its tier's rules
//     (lib/vehicle-tiers eligibilityProblems) can be made active straight away;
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
      const pick = (plate && list.find(v => v.registrationNumber === plate)) || list[0]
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

export const MAX_CO_DRIVERS = 3

/**
 * A co-driver counts as driving the shared car only while their app is alive:
 * a location in this window (the same 15 min as lib/dispatch STALE_ONLINE), or
 * a trip at its pickup / under way. An "online" flag left behind by a dead
 * phone no longer locks the car for everyone else.
 */
export const CO_DRIVER_FRESH_MS = 15 * 60_000

/**
 * Going online: the active vehicle may not be one another driver is online
 * with right now (a shared car is driven by one person at a time), and a
 * borrowed vehicle needs the owner's share to still be in place.
 */
export async function vehicleOnlineProblem(d: any): Promise<{ code: string; error: string } | null> {
  const list: any[] = d?.vehicles || []
  const active = list.find(v => String(v._id) === String(d?.activeVehicleId || ''))
  const plate = active?.registrationNumber || normalisePlate(d?.vehicleRegistrationNumber || d?.vehicleNumber)
  if (!plate) return null
  if (active?.sharedFrom && !(await shareStillActive(active.sharedFrom, plate, d._id))) {
    return { code: 'VEHICLE_SHARE_REMOVED', error: `The owner of ${plate} has removed your access. Choose another vehicle in My vehicles.` }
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

/** What the app gets for a driver's vehicles: the list (active first marked), and the alerts. */
export async function vehiclesView(d: any) {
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
  | { ok: false; status: number; code: string; error: string }

const sameId = (a: any, b: any) => String(a ?? '') === String(b ?? '')

/** The other vehicle that takes over when the active one goes: the first whose type is still offered. */
async function successorOf(list: any[], goingId: any): Promise<{ v: any; vt: any | null } | null> {
  const others = list.filter(x => !sameId(x._id, goingId))
  let fallback: { v: any; vt: any | null } | null = null
  for (const v of others) {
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
  if (await onActiveRide(d._id)) return { ok: false, status: 409, code: 'ON_RIDE', error: 'Finish your ride before switching vehicles.' }
  const vt = await vehicleTypeOf(v)
  if (!vt || vt.isActive === false) {
    return { ok: false, status: 409, code: 'TYPE_UNAVAILABLE', error: `${v.vehicleTypeName || 'This vehicle type'} is not offered right now. Contact support.` }
  }
  const res = await Driver.updateOne(
    { _id: d._id, 'vehicles._id': v._id },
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
  const next = await successorOf(list, v._id)
  if (!next) return { ok: false, status: 409, code: 'LAST_VEHICLE', error: 'You need at least one vehicle. Add another vehicle before deleting this one.' }
  const res = await Driver.updateOne(
    { _id: d._id, activeVehicleId: String(v._id), 'vehicles._id': next.v._id, 'vehicles.1': { $exists: true } },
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
