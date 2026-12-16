export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import { signAppToken } from '@/lib/auth'
import { deviceIdFrom, rememberDevice } from '@/lib/device-ids'
import { withCors, corsOptions } from '@/lib/cors'
import { rateLimitAsync } from '@/lib/rate-limit'
import { afterOtpSignIn } from '@/lib/consent'
import { verifyGoogleIdToken, signGoogleLinkTicket } from '@/lib/google-signin'

export async function OPTIONS() { return corsOptions() }

// POST /api/auth/user/google   body: { idToken, consent? }
// "Continue with Google" (lib/google-signin).
//   200 { token, isNewUser: false, user, via: 'google' }  Google account linked → signed in
//   200 { needPhone: true, googleTicket, email?, name? }   not linked yet → the app does the
//        phone OTP and sends googleTicket with /auth/user/verify-otp, which links it
//   401 { code: 'GOOGLE_TOKEN_INVALID' }
export async function POST(req: NextRequest) {
  try {
    if (!(await rateLimitAsync(req, 'user-google', 30, 10 * 60_000))) {
      return withCors({ error: 'Too many attempts. Try again in a few minutes.' }, 429)
    }
    const body = await req.json().catch(() => null)
    const g = await verifyGoogleIdToken(body?.idToken)
    if (!g) return withCors({ error: 'Google sign-in failed. Please try again or use your phone number.', code: 'GOOGLE_TOKEN_INVALID' }, 401)

    await connectDB()
    const user: any = await User.findOne({ googleSub: g.sub, status: { $ne: 'deleted' } })
    if (!user) {
      return withCors({
        needPhone: true,
        googleTicket: signGoogleLinkTicket('user', g),
        ...(g.email ? { email: g.email } : {}),
        ...(g.name ? { name: g.name } : {}),
      })
    }

    // The same bookkeeping as an OTP sign-in.
    await afterOtpSignIn('rider', user._id, user.phone, body, req)
    await rememberDevice(user._id, deviceIdFrom(req))
    const token = signAppToken({ id: user._id, phone: user.phone, type: 'user', tv: Number(user.tokenVersion || 0) })

    return withCors({
      token,
      isNewUser: false,
      via: 'google',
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
    console.error('[api/auth/user/google]', err)
    return withCors({ error: 'Google sign-in failed' }, 500)
  }
}
