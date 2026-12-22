// ─────────────────────────────────────────────────────────────────────────────
// Expired driver documents (fix round s2, C8).
//
// A document "has an expiry" when its admin document type is active, required
// and needsExpiry. For each approved driver the hourly sweep (cron/dispatch
// step 'docsExpired') stores Driver.docsExpired = [{ type, name, expiry }] —
// the ones whose expiry day (IST) is over — and sends a reminder (in-app
// notification + push) 15, 7 and 1 days before a document expires, once each.
//
// While settings.drivers.blockOnExpiredDocs is on (default), a driver with an
// expired document cannot go online (409 DOCS_EXPIRED, computed fresh there)
// and dispatch skips them (Driver.docsExpired non-empty).
//
// Where the expiry is read from: the driver's registration documents
// (documents[].expiryDate 'yyyy-MM-dd'); for a vehicle document, the ACTIVE
// vehicle's own copy (vehicles[].documents[].expiry) when it has one.
// A document with no expiry date at all is not "expired" (missing documents
// are the registration review's business).
// ─────────────────────────────────────────────────────────────────────────────
import Driver from '@/models/Driver'
import DocumentType from '@/models/DocumentType'
import PushNotification from '@/models/PushNotification'
import { appliesTo, isVehicleDoc } from './doc-types'
import { pushToDriverAsync } from './push'
import { driverLangOf, dt } from './driver-i18n'
import { safetySettings } from './safety-settings'

export const DOCS_EXPIRED = 'DOCS_EXPIRED'
/** Registration refusal: a document's expiry date is today or past (2026-12-22). */
export const DOC_EXPIRED_DATE = 'DOC_EXPIRED_DATE'
export const REMINDER_DAYS = [15, 7, 1] as const
const IST_MS = 330 * 60_000
const DAY_MS = 86_400_000

export type ExpiredDoc = { type: string; name: string; expiry: string }

/** 'yyyy-MM-dd' (IST) of an expiry value, or null. Strings: 'yyyy-MM-dd…'
 *  (admin date inputs, ISO) or 'dd-MM-yyyy' — the driver app's own format
 *  (gora_driver core/widgets/date_field.dart; also with / or .). Any other
 *  string is not guessed at: new Date('01-12-2026') would read 12 January.
 *  Dates and timestamps: their IST day. */
export function expiryDay(v: any): string | null {
  if (v == null || v === '') return null
  if (typeof v === 'string') {
    const s = v.trim()
    let y: number, mo: number, d: number
    let k = /^(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)/.exec(s)
    if (k) { y = +k[1]; mo = +k[2]; d = +k[3] }
    else if ((k = /^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$/.exec(s))) { d = +k[1]; mo = +k[2]; y = +k[3] }
    else return null
    const dt = new Date(Date.UTC(y, mo - 1, d))
    if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) return null
    return `${y}-${String(mo).padStart(2, '0')}-${String(d).padStart(2, '0')}`
  }
  const t = new Date(v).getTime()
  if (!Number.isFinite(t)) return null
  return new Date(t + IST_MS).toISOString().slice(0, 10)
}

/** The instant the expiry day ends in IST (the document is valid through that day). */
export function expiryEnd(day: string): number {
  const [y, m, d] = day.split('-').map(Number)
  return Date.UTC(y, m - 1, d, 23, 59, 59, 999) - IST_MS
}

/**
 * The documents of a registration upload whose expiry date is today or
 * already past (IST), for the document types that ask for one (active,
 * needsExpiry — required or not). An unreadable date on such a type counts
 * too (it could never be checked). Types without an expiry, and documents of
 * no known type, are not checked.
 */
export async function expiredOnArrival(docs: { type?: string; name?: string; expiryDate?: string }[], now = Date.now()):
  Promise<{ type: string; name: string; expiryDate: string }[]> {
  const keys = Array.from(new Set(docs.map(d => String(d?.type || '')).filter(Boolean)))
  if (!keys.length) return []
  const types: any[] = await DocumentType.find({ key: { $in: keys }, isActive: true, needsExpiry: true }).select('key name').lean()
  const byKey = new Map(types.map(t => [String(t.key), t]))
  const today = new Date(now + IST_MS).toISOString().slice(0, 10)
  const out: { type: string; name: string; expiryDate: string }[] = []
  for (const d of docs) {
    const t = byKey.get(String(d?.type || ''))
    if (!t) continue
    const raw = String(d.expiryDate || '').trim()
    if (!raw) continue   // missing: the required-documents check says so
    const day = expiryDay(raw)
    if (!day || day <= today) out.push({ type: String(t.key), name: String(t.name || d.name || t.key), expiryDate: raw })
  }
  return out
}

/** The admin's document types that carry an expiry (active, required, needsExpiry). */
export async function expiringDocTypes(): Promise<any[]> {
  return DocumentType.find({ isActive: true, required: { $ne: false }, needsExpiry: true }).sort({ order: 1 }).lean()
}

/** Does the document type `t` apply to this driver (a vehicle document not
 *  for a driver-only account; the type's vehicle types)? */
export function docTypeAppliesToDriver(driver: any, t: any): boolean {
  if (isVehicleDoc(t) && driver?.driverOnly === true) return false
  return appliesTo(t, driver?.selectedVehicleTypeName || driver?.vehicleType || null)
}

/** Every applicable document with an expiry: { type, name, expiry (day) }. */
export function docExpiries(driver: any, types: any[]): ExpiredDoc[] {
  const out: ExpiredDoc[] = []
  const active = Array.isArray(driver?.vehicles)
    ? driver.vehicles.find((v: any) => String(v?._id) === String(driver.activeVehicleId || '')) : null
  for (const t of types) {
    const vehicleDoc = isVehicleDoc(t)
    if (!docTypeAppliesToDriver(driver, t)) continue
    let day: string | null = null
    if (vehicleDoc && Array.isArray(active?.documents)) {
      const vd = active.documents.find((x: any) => x && String(x.type) === t.key)
      if (vd) day = expiryDay(vd.expiry ?? vd.expiryDate)
    }
    if (!day) {
      const d = (driver?.documents || []).find((x: any) => x && String(x.type) === t.key)
      if (d) day = expiryDay(d.expiryDate)
    }
    if (day) out.push({ type: t.key, name: t.name, expiry: day })
  }
  return out
}

/** The documents whose expiry day is over at `now`. */
export function expiredDocs(driver: any, types: any[], now = Date.now()): ExpiredDoc[] {
  return docExpiries(driver, types).filter(d => expiryEnd(d.expiry) < now)
}

const DRIVER_FIELDS = 'status documents vehicles activeVehicleId selectedVehicleTypeName vehicleType driverOnly docsExpired docReminders isDemo'

/** Recomputes and stores Driver.docsExpired now (unset when nothing is
 *  expired) — after an admin approved a renewed document. Returns the list. */
export async function refreshDocsExpired(driverId: any, now = Date.now()): Promise<ExpiredDoc[]> {
  const d: any = await Driver.findById(driverId).select(DRIVER_FIELDS).lean()
  if (!d) return []
  const docs = expiredDocs(d, await expiringDocTypes(), now)
  await storeExpired(d, docs)
  return docs
}

/**
 * The online gate (auth/driver/online): the expired documents of this driver,
 * computed now and stored; null when none or the rule is off.
 */
export async function expiredDocsRefusal(driverId: any): Promise<{ error: string; code: string; docs: ExpiredDoc[] } | null> {
  if (!(await safetySettings()).drivers.blockOnExpiredDocs) return null
  const d: any = await Driver.findById(driverId).select(DRIVER_FIELDS).lean()
  if (!d || d.isDemo === true) return null
  const docs = expiredDocs(d, await expiringDocTypes())
  await storeExpired(d, docs)
  if (!docs.length) return null
  return {
    error: `Your ${docs.map(x => x.name).join(', ')} ${docs.length === 1 ? 'has' : 'have'} expired. Upload the renewed document to go online.`,
    code: DOCS_EXPIRED,
    docs,
  }
}

/** Writes docsExpired only when it changed (a driver with nothing expired is never touched). */
async function storeExpired(d: any, docs: ExpiredDoc[]): Promise<void> {
  const before = Array.isArray(d.docsExpired) ? d.docsExpired.map((x: any) => ({ type: x.type, name: x.name, expiry: x.expiry })) : []
  if (JSON.stringify(before) === JSON.stringify(docs)) return
  await Driver.updateOne({ _id: d._id }, docs.length ? { $set: { docsExpired: docs } } : { $unset: { docsExpired: 1 } })
}

/** Which reminder (15 / 7 / 1 days) is due for a document expiring on `day`, or null. */
export function reminderDue(day: string, now = Date.now()): number | null {
  const left = expiryEnd(day) - now
  if (left < 0) return null
  const days = Math.ceil(left / DAY_MS)
  let due: number | null = null
  for (const r of REMINDER_DAYS) if (days <= r) due = r   // the smallest threshold reached
  return due
}

/** Sends one reminder, once (claimed on Driver.docReminders). */
/** Calendar days (IST) from today to the expiry day: 0 today, 1 tomorrow… */
export function daysUntil(day: string, now = Date.now()): number {
  const today = new Date(now + IST_MS).toISOString().slice(0, 10)
  return Math.round((Date.parse(day) - Date.parse(today)) / DAY_MS)
}

async function remind(driverId: any, doc: ExpiredDoc, days: number, now = Date.now()): Promise<boolean> {
  const key = `${doc.type}:${doc.expiry}:${days}`
  const claimed = await Driver.updateOne(
    { _id: driverId, docReminders: { $ne: key } },
    { $push: { docReminders: { $each: [key], $slice: -50 } } },
  )
  if (!claimed.modifiedCount) return false
  // `days` is the reminder step (15 / 7 / 1, part of the key); the title
  // says how many days are really left.
  const left = daysUntil(doc.expiry, now)
  // In the captain's app language (lib/driver-i18n), feed row and push alike;
  // the document's name is the admin's, as set.
  const lang = await driverLangOf(driverId)
  const title = left <= 0 ? dt(lang, 'doc.expiresToday', { name: doc.name })
    : left === 1 ? dt(lang, 'doc.expiresTomorrow', { name: doc.name })
    : dt(lang, 'doc.expiresInDays', { name: doc.name, days: left })
  const message = dt(lang, 'doc.expiresBody', { name: doc.name, date: doc.expiry })
  await PushNotification.create({
    title, message, target: 'specific', targetUserId: String(driverId),
    source: 'doc_expiry', status: 'sent', sentAt: new Date(), deliveredCount: 1,
  }).catch(() => {})
  pushToDriverAsync(driverId, { title, body: message, channelId: 'general', data: { type: 'doc_expiry', docType: doc.type, expiry: doc.expiry } })
  return true
}

/**
 * The hourly sweep (cron/dispatch 'docsExpired'): stores docsExpired on every
 * approved driver and sends the due reminders. Returns counts.
 */
export async function sweepDocExpiry(now = Date.now(), opts: { ids?: string[] } = {}): Promise<{ checked: number; expired: number; reminders: number }> {
  const types = await expiringDocTypes()
  let checked = 0, expired = 0, reminders = 0
  const q: any = { status: 'approved', isDemo: { $ne: true } }
  if (opts.ids) q._id = { $in: opts.ids.filter(x => /^[a-f0-9]{24}$/i.test(x)) }
  const cursor = Driver.find(q).select(DRIVER_FIELDS).lean().cursor()
  for await (const d of cursor as any) {
    checked++
    const all = docExpiries(d, types)
    const gone = all.filter(x => expiryEnd(x.expiry) < now)
    if (gone.length) expired++
    await storeExpired(d, gone)
    for (const doc of all) {
      const due = reminderDue(doc.expiry, now)
      if (due != null && (await remind(d._id, doc, due, now))) reminders++
    }
  }
  return { checked, expired, reminders }
}
