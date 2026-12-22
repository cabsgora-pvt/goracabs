import bcrypt from 'bcryptjs'
import { connectDB } from '@/lib/mongodb'
import Otp from '@/models/Otp'
import OtpSendLog from '@/models/OtpSendLog'
import Settings from '@/models/Settings'
import User from '@/models/User'
import Driver from '@/models/Driver'
import { sendOtpSms, generateOtp } from '@/lib/sms'
import { isReviewPhone } from '@/lib/review-access'

const OTP_TTL_MS = 5 * 60 * 1000 // 5 minutes
export const RESEND_COOLDOWN_MS = 30 * 1000 // 30 seconds
// The longest send-otp waits for the SMS gateway (2026-12-22): a slow gateway
// made the app time out ("server not found") although the SMS arrived, and the
// retry then hit the cooldown. After this the answer is success with
// `pending: true` and the send carries on; a late failure clears the cooldown
// so the next tap sends again.
export const OTP_GATEWAY_WAIT_MS = 4000
const MAX_ATTEMPTS = 5
// Daily send caps (rolling 24h), counted in OtpSendLog. Callers also apply an
// in-memory per-IP burst limit (lib/rate-limit) before calling issueOtp.
export const MAX_SENDS_PER_PHONE_PER_DAY = 10
export const MAX_SENDS_PER_IP_PER_DAY = 30

// Global OTP SMS caps (cost guard): every SMS-sending OTP request in the last
// hour / 24 hours, across all numbers. Over a cap, send-otp answers 503 with
// code SMS_CAP_HOURLY / SMS_CAP_DAILY and the admin sees it (Settings → SMS,
// the alerts bell). settings.sms.otpHourlyCap / otpDailyCap; 0 or blank = the
// default. SOS SMS never count and are never capped.
export const SMS_CAP_DEFAULTS = { hourly: 300, daily: 2000 }
export const SMS_CAP_MAX = 100000
// A flood of unknown numbers fills the caps and would lock real users out of
// login. A phone that already has a (not blocked / not deleted) account of this
// role — accounts are only created after a verified OTP — is refused only at
// this multiple of the cap, which stays a hard cost ceiling. Per-phone and
// per-IP daily limits still apply to everyone.
export const KNOWN_PHONE_CAP_FACTOR = 2

async function isKnownAccountPhone(phone: string, role: 'user' | 'driver'): Promise<boolean> {
  const q = { phone, status: { $nin: ['blocked', 'deleted'] } }
  return !!(role === 'driver' ? await Driver.exists(q) : await User.exists(q))
}

export function smsCaps(sms: any): { hourly: number; daily: number } {
  const n = (v: any, d: number) => { const x = Number(v); return Number.isInteger(x) && x > 0 && x <= SMS_CAP_MAX ? x : d }
  return { hourly: n(sms?.otpHourlyCap, SMS_CAP_DEFAULTS.hourly), daily: n(sms?.otpDailyCap, SMS_CAP_DEFAULTS.daily) }
}

/** OTP SMS sent (attempted) in the last hour / 24 h — reviewer numbers excluded. */
export async function smsUsage(now = Date.now()): Promise<{ lastHour: number; last24h: number }> {
  await connectDB()
  const real = { noSms: { $ne: true } }
  const [lastHour, last24h] = await Promise.all([
    OtpSendLog.countDocuments({ ...real, createdAt: { $gt: new Date(now - 3600_000) } }),
    OtpSendLog.countDocuments({ ...real, createdAt: { $gt: new Date(now - 24 * 3600_000) } }),
  ])
  return { lastHour, last24h }
}

let capNotedAt = 0
async function noteCapHit(scope: 'hourly' | 'daily', count: number, cap: number) {
  // A flood must not become a write flood: at most one try every 5 s per
  // process, and the stored note is rewritten at most once a minute.
  if (Date.now() - capNotedAt < 5_000) return
  capNotedAt = Date.now()
  const r = await Settings.updateOne(
    { key: 'global', $or: [{ smsCapHit: null }, { 'smsCapHit.at': { $lt: new Date(Date.now() - 60_000) } }] },
    { $set: { smsCapHit: { at: new Date(), scope, count, cap } } },
  ).catch(() => null)
  if (r?.modifiedCount) console.error(`[otp] global SMS ${scope} cap reached (${count}/${cap}) — OTP sends refused`)
}

export interface OtpActionResult {
  ok: boolean
  status: number
  error?: string
  code?: string
  /** Seconds until a new OTP can be asked for (cooldown / limits). */
  retryAfter?: number
  /** Cooldown: an OTP was sent moments ago and is still valid — open the OTP screen. */
  otpSent?: boolean
  /** Success: the SMS gateway had not answered within OTP_GATEWAY_WAIT_MS; still sending. */
  pending?: boolean
}

export const OTP_COOLDOWN = 'OTP_COOLDOWN'
export const OTP_RATE_LIMIT = 'OTP_RATE_LIMIT'
const secsUntil = (ms: number) => Math.max(1, Math.ceil((ms - Date.now()) / 1000))

// Generate, store (hashed) and SMS an OTP for a phone+role.
// `phone` must already be normalised (lib/phone normalizePhone).
export async function issueOtp(phone: string, role: 'user' | 'driver', ip = ''): Promise<OtpActionResult> {
  await connectDB()

  const dayAgo = new Date(Date.now() - 24 * 3600 * 1000)
  const [byPhone, byIp] = await Promise.all([
    OtpSendLog.countDocuments({ phone, createdAt: { $gt: dayAgo } }),
    ip ? OtpSendLog.countDocuments({ ip, createdAt: { $gt: dayAgo } }) : Promise.resolve(0),
  ])
  // Rolling 24 h: free again when the oldest send of the window ages out.
  const freeAt = async (q: Record<string, any>) => {
    const oldest: any = await OtpSendLog.findOne({ ...q, createdAt: { $gt: dayAgo } }).sort({ createdAt: 1 }).select('createdAt').lean()
    return secsUntil((oldest ? new Date(oldest.createdAt).getTime() : Date.now()) + 24 * 3600 * 1000)
  }
  if (byPhone >= MAX_SENDS_PER_PHONE_PER_DAY) {
    return { ok: false, status: 429, code: OTP_RATE_LIMIT, retryAfter: await freeAt({ phone }), error: 'Too many OTP requests for this number today. Try again tomorrow.' }
  }
  if (ip && byIp >= MAX_SENDS_PER_IP_PER_DAY) {
    return { ok: false, status: 429, code: OTP_RATE_LIMIT, retryAfter: await freeAt({ ip }), error: 'Too many OTP requests. Try again later.' }
  }

  const existing: any = await Otp.findOne({ phone, role })
  if (existing?.lastSentAt && Date.now() - new Date(existing.lastSentAt).getTime() < RESEND_COOLDOWN_MS) {
    // An OTP went out moments ago and is still valid (lastSentAt is cleared
    // when its SMS failed): the app can open the OTP screen.
    return {
      ok: false, status: 429, code: OTP_COOLDOWN, otpSent: true,
      retryAfter: secsUntil(new Date(existing.lastSentAt).getTime() + RESEND_COOLDOWN_MS),
      error: 'Please wait a few seconds before requesting another OTP',
    }
  }

  // Reviewer demo number (lib/review-access): the admin's fixed OTP, no SMS,
  // not counted against the global SMS caps.
  const review = await isReviewPhone(phone, role)
  if (review.active && review.otpHash) {
    await OtpSendLog.create({ phone, role, ip, noSms: true })
    await Otp.findOneAndUpdate(
      { phone, role },
      { phone, role, otpHash: review.otpHash, attempts: 0, lastSentAt: new Date(), expiresAt: new Date(Date.now() + OTP_TTL_MS) },
      { upsert: true, returnDocument: 'after' },
    )
    return { ok: true, status: 200 }
  }

  // Global cost guard (see SMS_CAP_DEFAULTS).
  const smsCfg: any = (await Settings.findOne({ key: 'global' }).select('sms').lean() as any)?.sms || {}
  const caps = smsCaps(smsCfg)
  const used = await smsUsage()
  const over = (f: number) => used.lastHour >= caps.hourly * f || used.last24h >= caps.daily * f
  if (over(1)) {
    const scope = used.lastHour >= caps.hourly ? 'hourly' : 'daily'
    await noteCapHit(scope, scope === 'hourly' ? used.lastHour : used.last24h, scope === 'hourly' ? caps.hourly : caps.daily)
    const knownInHeadroom = !over(KNOWN_PHONE_CAP_FACTOR) && await isKnownAccountPhone(phone, role)
    if (!knownInHeadroom) {
      return {
        ok: false, status: 503, code: scope === 'hourly' ? 'SMS_CAP_HOURLY' : 'SMS_CAP_DAILY',
        error: 'We cannot send OTPs right now because of very high demand. Please try again in a while.',
      }
    }
  }

  await OtpSendLog.create({ phone, role, ip })

  const otp = generateOtp()
  const otpHash = await bcrypt.hash(otp, 10)
  const expiresAt = new Date(Date.now() + OTP_TTL_MS)

  await Otp.findOneAndUpdate(
    { phone, role },
    { phone, role, otpHash, attempts: 0, lastSentAt: new Date(), expiresAt },
    { upsert: true, returnDocument: 'after' }
  )

  // The send failed: no cooldown for this OTP (only if it is still the latest).
  const clearCooldown = () => Otp.updateOne({ phone, role, otpHash }, { $unset: { lastSentAt: 1 } }).catch(() => {})
  const send = sendOtpSms(phone, otp)
    .catch((e: any) => ({ success: false, message: e?.message || 'Failed to send OTP' }))
  let timer: any
  const timeout = new Promise<'slow'>(r => { timer = setTimeout(() => r('slow'), OTP_GATEWAY_WAIT_MS) })
  const first = await Promise.race([send, timeout])
  clearTimeout(timer)
  if (first === 'slow') {
    // The gateway is slow: answer now, let the send finish on its own.
    void send.then(async (sms: any) => {
      if (!sms?.success) {
        console.error(`[otp] slow SMS send failed after the reply: ${String(sms?.message || '').slice(0, 200)}`)
        await clearCooldown()
      }
    })
    return { ok: true, status: 200, pending: true }
  }
  if (!(first as any).success) {
    await clearCooldown()
    return { ok: false, status: 502, error: (first as any).message || 'Failed to send OTP' }
  }
  return { ok: true, status: 200 }
}

// Verify an entered OTP for a phone+role. On success the record is deleted.
// The attempt is counted atomically BEFORE the bcrypt compare, so N parallel
// guesses can never get more than MAX_ATTEMPTS compares between them.
export async function checkOtp(phone: string, otp: string, role: 'user' | 'driver'): Promise<OtpActionResult> {
  await connectDB()

  const now = new Date()
  const rec: any = await Otp.findOneAndUpdate(
    { phone, role, expiresAt: { $gt: now }, attempts: { $lt: MAX_ATTEMPTS } },
    { $inc: { attempts: 1 } },
    { returnDocument: 'after' },
  ).lean()

  if (!rec) {
    const any: any = await Otp.findOne({ phone, role }).lean()
    if (!any) return { ok: false, status: 401, error: 'OTP expired or not requested. Please request a new one.' }
    await Otp.deleteOne({ _id: any._id })
    if (new Date(any.expiresAt).getTime() <= now.getTime()) {
      return { ok: false, status: 401, error: 'OTP expired. Please request a new one.' }
    }
    return { ok: false, status: 429, error: 'Too many wrong attempts. Please request a new OTP.' }
  }

  const match = await bcrypt.compare(String(otp), rec.otpHash)
  if (!match) return { ok: false, status: 401, error: 'Invalid OTP' }

  // Single use: only the caller that actually deletes the record wins.
  const del = await Otp.deleteOne({ _id: rec._id, otpHash: rec.otpHash })
  if (!del.deletedCount) return { ok: false, status: 401, error: 'OTP already used. Please request a new one.' }
  return { ok: true, status: 200 }
}
