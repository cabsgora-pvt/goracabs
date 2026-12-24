// ─────────────────────────────────────────────────────────────────────────────
// Admin approval of vehicles captains add in the app (2026-12-23).
//
// POST /api/auth/driver/vehicles stores a vehicle the captain adds as
// reviewStatus 'pending' (models/Driver DriverVehicleSchema). It cannot be made
// active — and so never reaches the flat fields dispatch reads — until an
// admin approves it here (lib/driver-vehicles activateVehicle /
// vehicleOnlineProblem / successorOf refuse any vehicle that is not approved).
//
//   reviewVehicle()   approve / reject a pending vehicle, atomically (only
//                     while it is still pending), and tell the captain (feed
//                     row + push in their language, lib/driver-i18n). Used by
//                     the super admin (api/drivers/[id]/vehicles/[vid]/review)
//                     and a zone admin for drivers of their zones
//                     (api/zone-admin/drivers/[id]/vehicles/[vid]/review).
//   approving never makes the vehicle active: the captain chooses.
//   rejected → the captain sends the documents again (PUT
//              /api/auth/driver/vehicles/[id]) and it is pending again.
//
// A missing reviewStatus is approved (every vehicle from before this step and
// the registration vehicle). A shared copy stores none: it follows the
// owner's vehicle, which is the one reviewed.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Driver from '@/models/Driver'
import PushNotification from '@/models/PushNotification'
import { pushToDriverAsync } from '@/lib/push'
import { cleanDriverLang, dt } from '@/lib/driver-i18n'
import { reasonInSentence } from '@/lib/driver-vehicles'

export const REVIEW_NOTE_MIN = 3
export const REVIEW_NOTE_MAX = 300
/** What the captain is told when a vehicle is sent for review (add / re-submit). */
export const SENT_FOR_REVIEW_MESSAGE = 'Sent to Gora for approval. You can use this vehicle once its documents are approved.'

export type ReviewAction = 'approve' | 'reject'
export type ReviewDone = { ok: true; vehicle: any; driver: any; status: 'approved' | 'rejected' }
export type ReviewRefusal = { ok: false; status: number; code: string; error: string; reviewStatus?: string }

/** The request body checked: { action, note } or an error (a reject needs a 3–300 character reason). */
export function checkReviewBody(b: any): { action: ReviewAction; note: string } | { error: string; code: string } {
  const action = b?.action === 'approve' || b?.action === 'reject' ? b.action as ReviewAction : null
  if (!action) return { error: "Send action 'approve' or 'reject'", code: 'BAD_REQUEST' }
  const note = typeof b?.note === 'string' ? b.note.trim() : ''
  if (action === 'reject' && (note.length < REVIEW_NOTE_MIN || note.length > REVIEW_NOTE_MAX)) {
    return { error: `Write the reason for rejecting (${REVIEW_NOTE_MIN} to ${REVIEW_NOTE_MAX} characters). The captain sees it.`, code: 'NOTE_REQUIRED' }
  }
  if (note.length > REVIEW_NOTE_MAX) return { error: `The note can be at most ${REVIEW_NOTE_MAX} characters`, code: 'NOTE_TOO_LONG' }
  return { action, note }
}

/**
 * Approves or rejects vehicle `vehicleId` of driver `driverId` while it is
 * pending (409 NOT_PENDING otherwise — a second click, another admin first).
 * `by` is stored as reviewedBy. `scope` narrows the driver (a zone admin's
 * zones). Tells the captain in their app language.
 */
export async function reviewVehicle(
  driverId: string, vehicleId: string, action: ReviewAction, note: string, by: string,
  scope: Record<string, any> = {},
): Promise<ReviewDone | ReviewRefusal> {
  if (!mongoose.isValidObjectId(driverId)) return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Driver not found' }
  if (!mongoose.isValidObjectId(vehicleId)) return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Vehicle not found' }
  const vid = new mongoose.Types.ObjectId(vehicleId)
  const now = new Date()
  const status = action === 'approve' ? 'approved' : 'rejected'
  const update = action === 'approve'
    ? { $set: { 'vehicles.$.reviewStatus': status, 'vehicles.$.reviewedAt': now, 'vehicles.$.reviewedBy': by }, $unset: { 'vehicles.$.reviewNote': 1 } }
    : { $set: { 'vehicles.$.reviewStatus': status, 'vehicles.$.reviewNote': note, 'vehicles.$.reviewedAt': now, 'vehicles.$.reviewedBy': by } }
  const driver: any = await Driver.findOneAndUpdate(
    { ...scope, _id: driverId, status: { $ne: 'deleted' }, vehicles: { $elemMatch: { _id: vid, reviewStatus: 'pending' } } },
    update,
    { returnDocument: 'after' },
  ).select('name phone status appLanguage zoneId vehicles activeVehicleId').lean()
  if (!driver) {
    const d: any = await Driver.findOne({ ...scope, _id: driverId }).select('status vehicles').lean()
    if (!d || d.status === 'deleted') return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Driver not found' }
    const v = (d.vehicles || []).find((x: any) => String(x._id) === vehicleId)
    if (!v) return { ok: false, status: 404, code: 'NOT_FOUND', error: 'Vehicle not found' }
    const cur = v.sharedFrom ? 'shared' : (v.reviewStatus === 'pending' || v.reviewStatus === 'rejected' ? v.reviewStatus : 'approved')
    return {
      ok: false, status: 409, code: 'NOT_PENDING', reviewStatus: cur,
      error: cur === 'shared'
        ? "This is another captain's vehicle shared with this one: review the owner's vehicle."
        : `This vehicle is not waiting for review (it is ${cur}). Reload the page.`,
    }
  }
  const vehicle = (driver.vehicles || []).find((x: any) => String(x._id) === vehicleId)
  const plate = vehicle?.registrationNumber || 'Your vehicle'
  // In the captain's app language, feed row and push alike.
  const lang = cleanDriverLang(driver.appLanguage)
  const title = dt(lang, action === 'approve' ? 'vehicle.review.approved.title' : 'vehicle.review.rejected.title')
  const message = action === 'approve'
    ? dt(lang, 'vehicle.review.approved.body', { plate })
    : dt(lang, 'vehicle.review.rejected.body', { plate, reason: reasonInSentence(note) })
  await PushNotification.create({
    title, message, target: 'specific', targetUserId: String(driver._id),
    source: 'vehicle_review', status: 'sent', sentAt: now, deliveredCount: 1,
  }).catch(() => {})
  pushToDriverAsync(driver._id, { title, body: message, channelId: 'general', data: { type: 'vehicle_review', vehicleId, status } })
  return { ok: true, vehicle, driver, status }
}

/** Drivers with at least one vehicle waiting for an admin. */
export const PENDING_VEHICLES_QUERY = { status: { $ne: 'deleted' }, 'vehicles.reviewStatus': 'pending' }

/** How many vehicles wait for an admin (alerts badge, drivers list); `scope` narrows the drivers. */
export async function pendingVehicleCount(scope: Record<string, any> = {}): Promise<number> {
  const r = await Driver.aggregate([
    { $match: { ...scope, ...PENDING_VEHICLES_QUERY } },
    { $project: { n: { $size: { $filter: { input: '$vehicles', cond: { $eq: ['$$this.reviewStatus', 'pending'] } } } } } },
    { $group: { _id: null, n: { $sum: '$n' } } },
  ])
  return Number(r[0]?.n || 0)
}

/** Vehicles waiting for an admin, longest waiting first. */
export async function pendingVehicles(limit = 50, skip = 0, scope: Record<string, any> = {}): Promise<{ total: number; rows: any[] }> {
  const drivers: any[] = await Driver.find({ ...scope, ...PENDING_VEHICLES_QUERY })
    .select('name phone zoneName status vehicles activeVehicleId selectedVehicleTypeName vehicleNumber').limit(2000).lean()
  const rows = drivers.flatMap(d => (d.vehicles || [])
    .filter((v: any) => v?.reviewStatus === 'pending')
    .map((v: any) => ({
      driverId: String(d._id), driverName: d.name || '', driverPhone: d.phone || '', zoneName: d.zoneName || '', driverStatus: d.status,
      currentVehicle: [d.selectedVehicleTypeName, d.vehicleNumber].filter(Boolean).join(' · '),
      vehicleId: String(v._id), registrationNumber: v.registrationNumber || '', vehicleTypeName: v.vehicleTypeName || '',
      model: v.model || '', year: Number.isInteger(v.year) ? v.year : null,
      documents: Array.isArray(v.documents) ? v.documents : [],
      addedAt: v.addedAt || null, submittedAt: v.reviewSubmittedAt || v.addedAt || null,
    })))
    .sort((a, b) => new Date(a.submittedAt || 0).getTime() - new Date(b.submittedAt || 0).getTime())
  return { total: rows.length, rows: rows.slice(skip, skip + limit) }
}
