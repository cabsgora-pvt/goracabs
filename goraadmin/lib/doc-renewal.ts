// ─────────────────────────────────────────────────────────────────────────────
// R2 (red fix 2026-12-22): a captain renews an expired / expiring document.
//
// An approved captain whose verified document with an expiry (lib/doc-expiry:
// DocumentType active + required + needsExpiry) is over, or ends within
// RENEW_WINDOW_DAYS, sends the renewed copy from the app:
//   GET  /api/auth/driver/documents/renewals → renewalList()
//   POST /api/auth/driver/documents/renewals → checkRenewalBody() + saveRenewal()
// It waits in Driver.docRenewals (one per type) until an admin decides on the
// driver page (POST /api/drivers/[id]/documents/renewals):
//   approve → approveRenewal(): the document becomes the renewed one, the
//             expiry block (docsExpired) and that type's reminders are redone
//   reject  → rejectRenewal(): status 'rejected' + reason; the captain may send
//             another
// Until it is approved the expired document stays as it is (the captain stays
// blocked from going online while it is expired).
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Driver from '@/models/Driver'
import DocumentType from '@/models/DocumentType'
import PushNotification from '@/models/PushNotification'
import { isVehicleDoc } from './doc-types'
import {
  docExpiries, docTypeAppliesToDriver, expiringDocTypes, expiryDay, expiryEnd, daysUntil, refreshDocsExpired,
  type ExpiredDoc,
} from './doc-expiry'
import { pushToDriverAsync } from './push'
import { driverLangOf, dt } from './driver-i18n'

/** A document is "expiring" (renewable) when it ends within this many days. */
export const RENEW_WINDOW_DAYS = 30
/** The latest new expiry accepted: this many years from today. */
export const MAX_EXPIRY_YEARS = 30
export const RENEWAL_LIMIT = { PER_HOUR: 20 }
export const RENEWAL_FIELDS = 'name status documents vehicles activeVehicleId selectedVehicleTypeName vehicleType driverOnly docRenewals docReminders docsExpired isDemo'

const IST_MS = 330 * 60_000

/** Today's IST calendar day, yyyy-MM-dd. */
export function istToday(now = Date.now()): string {
  return new Date(now + IST_MS).toISOString().slice(0, 10)
}

export type RenewalState = 'expired' | 'expiring'
export type RenewalView = { status: 'pending' | 'rejected'; expiryDate: string; uploadedAt: Date | null; reason: string }
export type RenewalDoc = {
  type: string; name: string
  expiry: string | null
  state: RenewalState
  daysLeft: number | null
  needsBack: boolean; needsNumber: boolean
  renewal: RenewalView | null
}

/** This driver's renewal of `type` (pending or rejected), or null. */
export function renewalOf(driver: any, type: string): any | null {
  const list: any[] = Array.isArray(driver?.docRenewals) ? driver.docRenewals : []
  return list.find(r => r && String(r.type) === type && (r.status === 'pending' || r.status === 'rejected')) || null
}

export function renewalView(r: any): RenewalView | null {
  if (!r) return null
  return {
    status: r.status === 'rejected' ? 'rejected' : 'pending',
    expiryDate: String(r.expiryDate || ''),
    uploadedAt: r.uploadedAt || null,
    reason: r.status === 'rejected' ? String(r.reason || '') : '',
  }
}

/**
 * The documents this captain can (or did) renew: every active, required,
 * needsExpiry type that applies to them (same rules as docExpiries) whose
 * expiry is over or at most RENEW_WINDOW_DAYS away, plus any type with a
 * renewal on file. Only an approved captain renews (a pending / rejected
 * registration fixes its documents through registration): [] otherwise.
 */
export function renewalList(driver: any, types: any[], now = Date.now()): RenewalDoc[] {
  if (!driver || driver.status !== 'approved') return []
  const expiries = new Map<string, ExpiredDoc>(docExpiries(driver, types).map(d => [d.type, d]))
  const out: RenewalDoc[] = []
  for (const t of types) {
    if (!docTypeAppliesToDriver(driver, t)) continue
    const e = expiries.get(t.key)
    const r = renewalOf(driver, t.key)
    const daysLeft = e ? daysUntil(e.expiry, now) : null
    const expired = !!e && expiryEnd(e.expiry) < now
    const due = !!e && (expired || (daysLeft as number) <= RENEW_WINDOW_DAYS)
    if (!due && !r) continue
    out.push({
      type: t.key, name: t.name,
      expiry: e ? e.expiry : null,
      state: expired ? 'expired' : 'expiring',
      daysLeft,
      needsBack: !!t.needsBack, needsNumber: t.needsNumber !== false,
      renewal: renewalView(r),
    })
  }
  return out
}

/** The captain's renewals list, read fresh (GET route, and POST's check). */
export async function loadRenewalList(driverId: string, now = Date.now()): Promise<{ driver: any; types: any[]; docs: RenewalDoc[] } | null> {
  const driver: any = await Driver.findById(driverId).select(RENEWAL_FIELDS).lean()
  if (!driver) return null
  const types = await expiringDocTypes()
  return { driver, types, docs: renewalList(driver, types, now) }
}

type Refusal = { status: number; code: string; error: string }

/**
 * The parts of a POST body that need no database: the document (must be on
 * the captain's list), the new expiry day (a real date after today IST and
 * after the current expiry, at most MAX_EXPIRY_YEARS ahead), the number.
 * Images are checked by the route (ownership needs the request).
 */
export function checkRenewalBody(body: any, docs: RenewalDoc[], now = Date.now()):
  { doc: RenewalDoc; day: string; number: string } | Refusal {
  const type = typeof body?.type === 'string' ? body.type.trim() : ''
  const doc = docs.find(d => d.type === type)
  if (!doc) return { status: 409, code: 'RENEWAL_NOT_ALLOWED', error: 'This document does not need renewing now.' }
  const day = typeof body?.expiryDate === 'string' ? expiryDay(body.expiryDate) : null
  const today = istToday(now)
  const [ty, tm, td] = today.split('-').map(Number)
  const latest = `${ty + MAX_EXPIRY_YEARS}-${String(tm).padStart(2, '0')}-${String(td).padStart(2, '0')}`
  if (!day || day <= today || day > latest || (doc.expiry && day <= doc.expiry)) {
    return {
      status: 400, code: 'BAD_EXPIRY',
      error: doc.expiry
        ? `Enter the new expiry date from the renewed document. It must be after today and after ${doc.expiry}.`
        : 'Enter the new expiry date from the renewed document. It must be after today.',
    }
  }
  const number = typeof body?.number === 'string' ? body.number.trim().slice(0, 60) : ''
  return { doc, day, number }
}

/** Stores the renewal, replacing an earlier pending / rejected one of that type (one atomic write). */
export async function saveRenewal(driverId: string, entry: {
  type: string; name: string; number?: string; frontUrl: string; backUrl?: string; expiryDate: string; uploadedAt: Date
}): Promise<boolean> {
  const row: any = { type: entry.type, name: entry.name, frontUrl: entry.frontUrl, expiryDate: entry.expiryDate, status: 'pending', uploadedAt: entry.uploadedAt }
  if (entry.number) row.number = entry.number
  if (entry.backUrl) row.backUrl = entry.backUrl
  // Pipeline update (Mongoose 9: through the collection). $literal, so a
  // value that starts with '$' is never read as a field path.
  const res = await Driver.collection.updateOne(
    { _id: new mongoose.Types.ObjectId(driverId) },
    [{
      $set: {
        docRenewals: {
          $concatArrays: [
            { $filter: { input: { $ifNull: ['$docRenewals', []] }, cond: { $ne: ['$$this.type', entry.type] } } },
            { $literal: [row] },
          ],
        },
        updatedAt: '$$NOW',
      },
    }],
  )
  return res.matchedCount === 1
}

type Done = { ok: true; name: string; docsExpired: ExpiredDoc[] }

/**
 * Admin approves the captain's renewal of `type`. The document becomes the
 * renewed one: the registration copy (documents[]) — status verified — and,
 * for a vehicle document, the ACTIVE vehicle's own copy when it has one. A
 * vehicle added later keeps its documents on itself: then only its copy
 * changes (the registration copy belongs to the sign-up vehicle). The renewal
 * is removed, that type's reminders start again, docsExpired is redone and
 * the captain is told.
 */
export async function approveRenewal(driverId: string, type: string, now = new Date()): Promise<Done | Refusal> {
  const d: any = await Driver.findById(driverId).select(RENEWAL_FIELDS).lean()
  if (!d) return { status: 404, code: 'NOT_FOUND', error: 'Driver not found' }
  const r = renewalOf(d, type)
  if (!r) return { status: 404, code: 'NO_RENEWAL', error: 'There is no renewal of this document to approve.' }
  // A rejected renewal stays rejected: the captain sends a new one (2026-12-22 review).
  if (r.status !== 'pending') return { status: 409, code: 'RENEWAL_NOT_PENDING', error: 'This renewal was already decided.' }
  const day = expiryDay(r.expiryDate)
  if (!day || !r.frontUrl) return { status: 409, code: 'BAD_RENEWAL', error: 'This renewal is incomplete. Reject it so the captain sends it again.' }
  const t: any = await DocumentType.findOne({ key: type }).lean()
  const name = String(t?.name || r.name || type)

  const active: any = t && isVehicleDoc(t) && Array.isArray(d.vehicles)
    ? d.vehicles.find((v: any) => String(v?._id) === String(d.activeVehicleId || '')) : null
  const vDocs: any[] | null = Array.isArray(active?.documents) ? active.documents : null
  const vIdx = vDocs ? vDocs.findIndex(x => x && String(x.type) === type) : -1
  const updateVehicle = vIdx >= 0 && !active.sharedFrom
  const updateRegistration = !updateVehicle || active.source === 'registration'

  const set: any = {
    // Reminders for this type start again for the new expiry.
    docReminders: (Array.isArray(d.docReminders) ? d.docReminders : []).filter((k: any) => !String(k).startsWith(`${type}:`)),
  }
  if (updateRegistration) {
    const docs: any[] = (Array.isArray(d.documents) ? d.documents : []).map((x: any) => ({ ...x }))
    const i = docs.findIndex(x => x && String(x.type) === type)
    const fields = {
      number: r.number || (i >= 0 ? docs[i].number : '') || '',
      fileUrl: r.frontUrl, frontUrl: r.frontUrl, backUrl: r.backUrl || '',
      expiryDate: day, status: 'verified', uploadedAt: r.uploadedAt || now, verifiedAt: now,
    }
    if (i >= 0) docs[i] = { ...docs[i], ...fields }
    else docs.push({ name, type, ...fields })
    set.documents = docs
  }
  if (updateVehicle) {
    set['vehicles.$[v].documents'] = (vDocs as any[]).map((x, k) => {
      if (k !== vIdx) return x
      const y: any = { ...x, frontUrl: r.frontUrl, expiry: new Date(expiryEnd(day)) }
      if (r.backUrl) y.backUrl = r.backUrl; else delete y.backUrl
      if (r.number) y.number = r.number
      delete y.expiryDate
      return y
    })
  }
  // Only the renewal that was read (a captain sending a new one meanwhile is not approved unseen).
  const res = await Driver.updateOne(
    { _id: d._id, docRenewals: { $elemMatch: { type, uploadedAt: r.uploadedAt, status: 'pending' } } },
    { $set: set, $pull: { docRenewals: { type } } },
    updateVehicle ? { arrayFilters: [{ 'v._id': active._id }] } : {},
  )
  if (!res.modifiedCount) return { status: 409, code: 'RENEWAL_CHANGED', error: 'The renewal changed meanwhile. Reload the page and check it again.' }

  const docsExpired = await refreshDocsExpired(d._id)
  // In the captain's app language (lib/driver-i18n); document names as set.
  const lang = await driverLangOf(d._id)
  const title = dt(lang, 'renewal.approved.title', { name })
  const others = docsExpired.map(x => x.name).join(', ')
  const message = docsExpired.length
    ? dt(lang, docsExpired.length === 1 ? 'renewal.approved.bodyStillOne' : 'renewal.approved.bodyStillMany', { name, others })
    : dt(lang, 'renewal.approved.body', { name })
  await notify(d._id, title, message, type, 'approved')
  return { ok: true, name, docsExpired }
}

/** Admin does not accept the renewal: status 'rejected' + reason; the captain may send another. */
export async function rejectRenewal(driverId: string, type: string, reason: string, now = new Date()): Promise<Done | Refusal> {
  const why = String(reason || '').trim().slice(0, 300)
  const res = await Driver.updateOne(
    { _id: driverId, docRenewals: { $elemMatch: { type, status: 'pending' } } },
    { $set: { 'docRenewals.$.status': 'rejected', 'docRenewals.$.reason': why, 'docRenewals.$.reviewedAt': now } },
  )
  if (!res.modifiedCount) {
    const d: any = await Driver.findById(driverId).select('docRenewals').lean()
    if (!d) return { status: 404, code: 'NOT_FOUND', error: 'Driver not found' }
    return renewalOf(d, type)
      ? { status: 409, code: 'RENEWAL_NOT_PENDING', error: 'This renewal was already decided.' }
      : { status: 404, code: 'NO_RENEWAL', error: 'There is no renewal of this document to reject.' }
  }
  const t: any = await DocumentType.findOne({ key: type }).select('name').lean()
  const name = String(t?.name || type)
  const lang = await driverLangOf(driverId)
  const title = dt(lang, 'renewal.rejected.title', { name })
  const message = why
    ? dt(lang, 'renewal.rejected.bodyReason', { name, reason: why })
    : dt(lang, 'renewal.rejected.body', { name })
  await notify(driverId, title, message, type, 'rejected')
  return { ok: true, name, docsExpired: [] }
}

/** In-app notification + push. Source / push type 'doc_expiry': the app opens
 *  its Documents page for it, like the expiry reminders. */
async function notify(driverId: any, title: string, message: string, docType: string, outcome: 'approved' | 'rejected') {
  await PushNotification.create({
    title, message, target: 'specific', targetUserId: String(driverId),
    source: 'doc_expiry', status: 'sent', sentAt: new Date(), deliveredCount: 1,
  }).catch(() => {})
  pushToDriverAsync(driverId, { title, body: message, channelId: 'general', data: { type: 'doc_expiry', docType, renewal: outcome } })
}

/** Pending renewals across captains, oldest first (admin Needs review). */
export async function pendingRenewals(limit = 50, skip = 0): Promise<{ total: number; rows: any[] }> {
  const drivers: any[] = await Driver.find(PENDING_RENEWALS_QUERY).select('name phone zoneName docRenewals').limit(2000).lean()
  const rows = drivers.flatMap(d => (d.docRenewals || [])
    .filter((r: any) => r?.status === 'pending')
    .map((r: any) => ({
      driverId: String(d._id), driverName: d.name || '', driverPhone: d.phone || '', zoneName: d.zoneName || '',
      type: r.type, name: r.name || r.type, expiryDate: r.expiryDate || '', uploadedAt: r.uploadedAt || null,
    })))
    .sort((a, b) => new Date(a.uploadedAt || 0).getTime() - new Date(b.uploadedAt || 0).getTime())
  return { total: rows.length, rows: rows.slice(skip, skip + limit) }
}

/** Drivers with at least one renewal waiting for an admin. */
export const PENDING_RENEWALS_QUERY = { status: { $ne: 'deleted' }, 'docRenewals.status': 'pending' }

/** How many renewals wait for an admin (alerts badge / Needs review tab). */
export async function pendingRenewalCount(): Promise<number> {
  const r = await Driver.aggregate([
    { $match: PENDING_RENEWALS_QUERY },
    { $project: { n: { $size: { $filter: { input: '$docRenewals', cond: { $eq: ['$$this.status', 'pending'] } } } } } },
    { $group: { _id: null, n: { $sum: '$n' } } },
  ])
  return Number(r[0]?.n || 0)
}
