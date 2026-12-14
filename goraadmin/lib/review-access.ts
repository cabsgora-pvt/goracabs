import bcrypt from 'bcryptjs'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { normalizePhone } from '@/lib/phone'

// ─────────────────────────────────────────────────────────────────────────────
// Reviewer demo login (contract C8). Play / App Store reviewers sign in with a
// listed phone and a fixed OTP the admin set, without any SMS.
//
// settings.reviewAccess = { enabled, expiresAt, riderPhones[], driverPhones[],
//   otpHash, updatedAt, updatedBy } — saved only through
//   /api/settings/review-access (admin password). The OTP is stored as a bcrypt
//   hash and never returned.
//
// For a listed phone while enabled and not expired:
//   • send-otp stores the fixed OTP's hash and sends NO SMS (lib/otp)
//   • verify-otp works as normal and marks the account isDemo (sticky)
// isDemo is copied to the rides the account books; dispatch, payments,
// payouts, SOS SMS, face checks, dashboards and finance treat it apart.
// ─────────────────────────────────────────────────────────────────────────────

export type ReviewRole = 'user' | 'driver'
export const REVIEW_MAX_PHONES = 10
export const REVIEW_MAX_DAYS = 180
export const DEMO_REFUSAL = { error: 'This is a demo account: real payments and payouts are turned off.', code: 'DEMO_ACCOUNT' }

export async function loadReviewAccess(): Promise<any> {
  await connectDB()
  const s: any = await Settings.findOne({ key: 'global' }).select('reviewAccess').lean()
  return s?.reviewAccess || {}
}

/** Is `phone` a reviewer number for `role` right now (enabled, not expired, OTP set)? */
export function reviewPhoneActive(ra: any, phone: string, role: ReviewRole, now = Date.now()): boolean {
  if (!ra || ra.enabled !== true || !ra.otpHash) return false
  const exp = ra.expiresAt ? new Date(ra.expiresAt).getTime() : 0
  if (!exp || exp <= now) return false
  const list: any[] = role === 'driver' ? ra.driverPhones : ra.riderPhones
  return Array.isArray(list) && list.map(p => normalizePhone(p)).includes(phone)
}

export async function isReviewPhone(phone: string, role: ReviewRole): Promise<{ active: boolean; otpHash?: string }> {
  try {
    const ra = await loadReviewAccess()
    return reviewPhoneActive(ra, phone, role) ? { active: true, otpHash: String(ra.otpHash) } : { active: false }
  } catch { return { active: false } }
}

function phoneList(raw: any): { list: string[] } | { error: string } {
  const items = (Array.isArray(raw) ? raw : String(raw || '').split(/[,;\s]+/)).map((p: any) => String(p || '').trim()).filter(Boolean)
  const out: string[] = []
  for (const p of items) {
    const n = normalizePhone(p)
    if (!n) return { error: `Not a valid mobile number: ${p}` }
    if (!out.includes(n)) out.push(n)
  }
  if (out.length > REVIEW_MAX_PHONES) return { error: `At most ${REVIEW_MAX_PHONES} numbers per app` }
  return { list: out }
}

/** Validates a save from the admin card. `otp` '' keeps the stored hash. */
export async function cleanReviewAccess(body: any, current: any): Promise<{ value: any } | { error: string }> {
  const b = body && typeof body === 'object' ? body : {}
  const riders = phoneList(b.riderPhones); if ('error' in riders) return riders
  const drivers = phoneList(b.driverPhones); if ('error' in drivers) return drivers
  const both = riders.list.filter(p => drivers.list.includes(p))
  if (both.length) return { error: `A number cannot be both a rider and a driver reviewer: ${both.join(', ')}` }
  const enabled = b.enabled === true
  let expiresAt: Date | null = null
  if (b.expiresAt) {
    const t = new Date(b.expiresAt).getTime()
    if (!Number.isFinite(t)) return { error: 'Expiry date is not valid' }
    expiresAt = new Date(t)
  }
  if (enabled) {
    if (!expiresAt || expiresAt.getTime() <= Date.now()) return { error: 'Set an expiry date in the future' }
    if (expiresAt.getTime() > Date.now() + REVIEW_MAX_DAYS * 864e5) return { error: `Expiry can be at most ${REVIEW_MAX_DAYS} days ahead` }
    if (!riders.list.length && !drivers.list.length) return { error: 'Add at least one reviewer number' }
  }
  const otp = typeof b.otp === 'string' ? b.otp.trim() : ''
  let otpHash = current?.otpHash || ''
  if (otp) {
    if (!/^\d{6}$/.test(otp)) return { error: 'The reviewer OTP must be 6 digits' }
    otpHash = await bcrypt.hash(otp, 10)
  }
  if (enabled && !otpHash) return { error: 'Set the reviewer OTP' }
  return { value: { enabled, expiresAt, riderPhones: riders.list, driverPhones: drivers.list, otpHash } }
}

/** What the admin card may see: never the hash. */
export function publicReviewAccess(ra: any) {
  const r = ra || {}
  const exp = r.expiresAt ? new Date(r.expiresAt) : null
  return {
    enabled: r.enabled === true,
    expiresAt: exp,
    expired: !!exp && exp.getTime() <= Date.now(),
    active: r.enabled === true && !!exp && exp.getTime() > Date.now() && !!r.otpHash,
    riderPhones: Array.isArray(r.riderPhones) ? r.riderPhones : [],
    driverPhones: Array.isArray(r.driverPhones) ? r.driverPhones : [],
    otpSet: !!r.otpHash,
    updatedAt: r.updatedAt || null,
    updatedBy: r.updatedBy || '',
  }
}

/** Whether the rider / driver account is a reviewer demo account. */
export async function isDemoAccount(kind: 'rider' | 'driver', id: any): Promise<boolean> {
  if (!id) return false
  try {
    await connectDB()
    const Model: any = kind === 'driver' ? (await import('@/models/Driver')).default : (await import('@/models/User')).default
    const d: any = await Model.findById(id).select('isDemo').lean()
    return d?.isDemo === true
  } catch { return false }
}

/** Mongo filter: rides / accounts on the same side of the demo line as `isDemo`. */
export function demoSide(isDemo: any): any {
  return isDemo === true ? true : { $ne: true }
}

/** Leaves demo rows out of a dashboard / finance query. */
export const NOT_DEMO = { isDemo: { $ne: true } }

/** The demo side for an app request that may carry a rider token (fare
 *  estimate, rental packages, nearby drivers): a demo rider sees demo drivers
 *  only, everyone else never sees one. */
export async function requestDemoSide(req: { headers: { get(n: string): string | null } }): Promise<any> {
  try {
    const { requireRider } = await import('@/lib/auth')
    const p: any = requireRider(req as any)
    return demoSide(p?.id ? await isDemoAccount('rider', p.id) : false)
  } catch { return demoSide(false) }
}
