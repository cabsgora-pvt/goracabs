export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { withCors, corsOptions } from '@/lib/cors'
import { rateLimitAsync } from '@/lib/rate-limit'
import { DRIVER_PRIVATE_SELECT } from '@/lib/driver-public'
import { driverSignInResponse } from '@/lib/driver-signin'
import { verifyGoogleIdToken, signGoogleLinkTicket } from '@/lib/google-signin'

export async function OPTIONS() {
  return corsOptions()
}

// POST /api/auth/driver/google   body: { idToken, consent? }
// "Continue with Google" (lib/google-signin).
//   200 same body as verify-otp (+ via: 'google')        Google account linked → signed in
//   200 { needPhone: true, googleTicket, email?, name? }  not linked yet → the app does the
//        phone OTP and sends googleTicket with /auth/driver/verify-otp, which links it
//   401 { code: 'GOOGLE_TOKEN_INVALID' }
export async function POST(req: NextRequest) {
  try {
    if (!(await rateLimitAsync(req, 'driver-google', 30, 10 * 60_000))) {
      return withCors({ error: 'Too many attempts. Try again in a few minutes.' }, 429)
    }
    const body = await req.json().catch(() => null)
    const g = await verifyGoogleIdToken(body?.idToken)
    if (!g) return withCors({ error: 'Google sign-in failed. Please try again or use your phone number.', code: 'GOOGLE_TOKEN_INVALID' }, 401)

    await connectDB()
    const driver: any = await Driver.findOne({ googleSub: g.sub, status: { $ne: 'deleted' } }).select(DRIVER_PRIVATE_SELECT).lean()
    if (!driver) {
      return withCors({
        needPhone: true,
        googleTicket: signGoogleLinkTicket('driver', g),
        ...(g.email ? { email: g.email } : {}),
        ...(g.name ? { name: g.name } : {}),
      })
    }

    return await driverSignInResponse(driver, driver.phone, body, req, { via: 'google' })
  } catch (error: any) {
    console.error('[api/auth/driver/google]', error)
    return withCors({ error: 'Server error' }, 500)
  }
}
