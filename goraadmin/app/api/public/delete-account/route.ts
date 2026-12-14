export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import jwt from 'jsonwebtoken'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import Driver from '@/models/Driver'
import AccountRequest from '@/models/AccountRequest'
import { issueOtp, checkOtp } from '@/lib/otp'
import { normalizePhone } from '@/lib/phone'
import { clientIp, limitHit } from '@/lib/rate-limit'
import { deletionInfo, createDeletionRequest, type PersonKind } from '@/lib/account-deletion'
import { DELETE_REASONS, publicRequest } from '@/lib/account-requests'

// ─────────────────────────────────────────────────────────────────────────────
// Public account deletion (goracabs.com/delete-account — the link Google Play
// and the App Store require). No login: phone → OTP → reason (→ wallet ack)
// → the same request the apps create (lib/account-deletion, source 'web').
//
// POST { action: 'send-otp', phone, app: 'rider' | 'driver' }
//   → always { success, sent: true } (does not reveal whether the number has
//     an account; an OTP is only sent when it does). OTP rules are the app's
//     (lib/otp: per-number / per-IP / global caps, reviewer numbers get no SMS).
// POST { action: 'verify', phone, app, otp }
//   → { success, token, deletion, reasons, pending } — `token` is a 15-minute
//     step token for THIS page only: signed with a different key and typed
//     'web_delete', so no app or admin route accepts it. Never a login token.
// POST { action: 'request', token, reason, note?, walletAck }
//   → the app route's answer (201 created / 200 already pending /
//     400 WALLET_ACK_REQUIRED).
// Every action is rate limited per IP.
// ─────────────────────────────────────────────────────────────────────────────

const STEP_TTL = '15m'
const WRONG_OTP = 'Wrong or expired OTP. Check it, or ask for a new one.'
const LIMITS: Record<string, [number, number]> = {
  'send-otp': [5, 10 * 60_000],
  verify: [10, 10 * 60_000],
  request: [10, 10 * 60_000],
}

function stepSecret(): string {
  return `${process.env.JWT_SECRET || ''}|web-delete-step`
}

type Step = { type: 'web_delete'; kind: PersonKind; id: string }

function readStep(token: unknown): Step | null {
  if (typeof token !== 'string' || !token) return null
  try {
    const p: any = jwt.verify(token, stepSecret())
    return p?.type === 'web_delete' && (p.kind === 'rider' || p.kind === 'driver') && p.id ? { type: 'web_delete', kind: p.kind, id: String(p.id) } : null
  } catch { return null }
}

async function findAccount(kind: PersonKind, phone: string): Promise<any> {
  const Model: any = kind === 'driver' ? Driver : User
  return Model.findOne({ phone, status: { $ne: 'deleted' } }).select('_id status').lean()
}

const json = (body: any, status = 200) => NextResponse.json(body, { status, headers: { 'Cache-Control': 'no-store' } })

export async function POST(req: NextRequest) {
  try {
    const b = await req.json().catch(() => null)
    if (!b || typeof b !== 'object') return json({ error: 'Invalid request' }, 400)
    const action = String(b.action || '')
    const lim = LIMITS[action]
    if (!lim) return json({ error: 'Unknown action' }, 400)
    const ip = clientIp(req)
    if (!(await limitHit(`web-delete:${action}:${ip}`, lim[0], lim[1]))) {
      return json({ error: 'Too many attempts. Please wait a few minutes and try again.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()

    if (action === 'send-otp' || action === 'verify') {
      const kind: PersonKind = b.app === 'driver' ? 'driver' : 'rider'
      const role = kind === 'driver' ? 'driver' : 'user'
      const phone = normalizePhone(b.phone)
      if (!phone) return json({ error: 'Enter a valid 10-digit mobile number' }, 400)

      if (action === 'send-otp') {
        const acct = await findAccount(kind, phone)
        if (acct) {
          const r = await issueOtp(phone, role, ip)
          // Only the global SMS limit is shown: per-number answers (cooldown,
          // daily cap) would tell whether the number has an account.
          if (!r.ok && r.status === 503) return json({ error: r.error, ...(r.code ? { code: r.code } : {}) }, r.status)
        }
        return json({ success: true, sent: true, message: 'If this number has a Gora account, an OTP is on its way.' })
      }

      const otp = String(b.otp || '').trim()
      if (!/^\d{4,8}$/.test(otp)) return json({ error: 'Enter the OTP you received' }, 400)
      const acct = await findAccount(kind, phone)
      // One answer for no account / no OTP / wrong OTP / too many tries, so
      // this page never tells whether a number has an account.
      if (!acct) return json({ error: WRONG_OTP }, 401)
      const c = await checkOtp(phone, otp, role)
      if (!c.ok) return json({ error: WRONG_OTP }, 401)
      const token = jwt.sign({ type: 'web_delete', kind, id: String(acct._id) }, stepSecret(), { expiresIn: STEP_TTL } as jwt.SignOptions)
      const pending: any = await AccountRequest.findOne({ userType: kind, userId: String(acct._id), kind: 'delete', status: 'pending' }).lean()
      return json({
        success: true, token,
        deletion: await deletionInfo(kind, acct._id),
        reasons: DELETE_REASONS,
        pending: pending ? publicRequest(pending) : null,
      })
    }

    // action === 'request'
    const step = readStep(b.token)
    if (!step) return json({ error: 'Your session has expired. Please verify your number again.', code: 'STEP_EXPIRED' }, 401)
    const out = await createDeletionRequest(step.kind, step.id, {
      reason: b.reason, note: b.note,
      // The web page always asks: a positive balance needs the tick.
      walletAck: b.walletAck === true,
      source: 'web',
    }, publicRequest)
    return json(out.status < 300 ? { ...out.body, deletion: await deletionInfo(step.kind, step.id) } : out.body, out.status)
  } catch (e) {
    console.error('[api/public/delete-account]', e)
    return json({ error: 'Something went wrong. Please try again.' }, 500)
  }
}
