export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import { signAppToken } from '@/lib/auth'
import { deviceIdFrom, rememberDevice } from '@/lib/device-ids'
import { withCors, corsOptions } from '@/lib/cors'
import { checkOtp } from '@/lib/otp'
import { normalizePhone } from '@/lib/phone'
import { rateLimitAsync } from '@/lib/rate-limit'
import { afterOtpSignIn } from '@/lib/consent'
import { linkGoogleAfterOtp } from '@/lib/google-signin'

export async function OPTIONS() { return corsOptions() }

export async function POST(req: NextRequest) {
  try {
    if (!(await rateLimitAsync(req, 'user-verify-otp', 30, 10 * 60_000))) {
      return withCors({ error: 'Too many attempts. Try again in a few minutes.' }, 429)
    }
    const body = await req.json().catch(() => null)
    const phone = normalizePhone(body?.phone)
    const otp = body?.otp
    if (!phone || !otp) return withCors({ error: 'Valid 10-digit mobile number and OTP are required' }, 400)
    if (!/^\d{4,8}$/.test(String(otp))) return withCors({ error: 'Invalid OTP' }, 401)

    const verify = await checkOtp(phone, String(otp), 'user')
    if (!verify.ok) return withCors({ error: verify.error }, verify.status)

    await connectDB()

    let user = await User.findOne({ phone })
    let isNewUser = false

    if (!user) {
      user = await User.create({ phone, status: 'active' })
      isNewUser = true
    }

    // C6 consent record (+ C8 reviewer demo flag) — never fails the sign-in.
    // Optional body.consent: { terms, privacy } = the versions the app showed.
    await afterOtpSignIn('rider', user._id, phone, body, req)

    // C11: remember this phone's install id (x-device-id), best effort.
    await rememberDevice(user._id, deviceIdFrom(req))

    // "Continue with Google" for a Google account not linked yet: the app did
    // this OTP with the link ticket from /auth/user/google (lib/google-signin).
    const google = body?.googleTicket ? await linkGoogleAfterOtp(User, user._id, body.googleTicket, 'user') : undefined
    if (google === 'linked') user = (await User.findById(user._id)) || user

    // tv: the account's tokenVersion — bumped on block / delete to revoke.
    // C12: 30 days, renewable up to 180 days from this sign-in (authAt).
    const token = signAppToken({ id: user._id, phone: user.phone, type: 'user', tv: Number(user.tokenVersion || 0) })

    return withCors({
      token,
      isNewUser,
      ...(google && google !== 'none' ? { google } : {}),
      user: {
        id: user._id,
        name: user.name,
        phone: user.phone,
        email: user.email,
        status: user.status,
        walletBalance: user.walletBalance,
      },
    })
  } catch (err) {
    console.error('[api/auth/user/verify-otp]', err)
    return withCors({ error: 'Verification failed' }, 500)
  }
}
