export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { withCors, corsOptions } from '@/lib/cors'
import { issueOtp, OTP_RATE_LIMIT } from '@/lib/otp'
import { normalizePhone } from '@/lib/phone'
import { rateLimitAsync, clientIp, windowId } from '@/lib/rate-limit'

export async function OPTIONS() { return corsOptions() }

const BURST = { limit: 5, windowMs: 10 * 60_000 }

// POST { phone } →
//   200 { success, message, pending? }  pending: the SMS gateway was slow; it is still sending
//   429 { error, code: 'OTP_COOLDOWN', retryAfter, otpSent: true }  an OTP was sent moments
//       ago and is still valid — open the OTP screen, allow a resend after retryAfter s
//   429 { error, code: 'OTP_RATE_LIMIT', retryAfter }  burst / daily limits
//   503 { error, code: 'SMS_CAP_HOURLY' | 'SMS_CAP_DAILY' }, 502 { error } (gateway refused)
export async function POST(req: NextRequest) {
  try {
    // Burst limit per IP (Mongo-backed, survives restarts); daily per-IP / per-phone caps live in issueOtp.
    if (!(await rateLimitAsync(req, 'driver-send-otp', BURST.limit, BURST.windowMs))) {
      const retryAfter = Math.max(1, Math.ceil((windowId(`driver-send-otp:${clientIp(req)}`, BURST.windowMs).endsAt - Date.now()) / 1000))
      return withCors({ error: 'Too many OTP requests. Try again in a few minutes.', code: OTP_RATE_LIMIT, retryAfter }, 429)
    }
    const body = await req.json().catch(() => null)
    const phone = normalizePhone(body?.phone)
    if (!phone) return withCors({ error: 'Valid 10-digit mobile number required' }, 400)

    const result = await issueOtp(phone, 'driver', clientIp(req))
    if (!result.ok) {
      return withCors({
        error: result.error,
        ...(result.code ? { code: result.code } : {}),
        ...(result.retryAfter != null ? { retryAfter: result.retryAfter } : {}),
        ...(result.otpSent ? { otpSent: true } : {}),
      }, result.status)
    }

    return withCors({ success: true, message: 'OTP sent', ...(result.pending ? { pending: true } : {}) })
  } catch (err) {
    console.error('[api/auth/driver/send-otp]', err)
    return withCors({ error: 'Failed to send OTP' }, 500)
  }
}
