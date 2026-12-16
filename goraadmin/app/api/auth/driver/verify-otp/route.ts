export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { withCors, corsOptions } from '@/lib/cors'
import { checkOtp } from '@/lib/otp'
import { normalizePhone } from '@/lib/phone'
import { rateLimitAsync } from '@/lib/rate-limit'
import { DRIVER_PRIVATE_SELECT } from '@/lib/driver-public'
import { driverSignInResponse } from '@/lib/driver-signin'
import { linkGoogleAfterOtp } from '@/lib/google-signin'

export async function OPTIONS() {
  return corsOptions()
}

export async function POST(req: NextRequest) {
  try {
    if (!(await rateLimitAsync(req, 'driver-verify-otp', 30, 10 * 60_000))) {
      return withCors({ error: 'Too many attempts. Try again in a few minutes.' }, 429)
    }
    const body = await req.json().catch(() => null)
    const phone = normalizePhone(body?.phone)
    const otp = body?.otp
    if (!phone || !otp) return withCors({ error: 'Valid 10-digit mobile number and OTP are required' }, 400)
    if (!/^\d{4,8}$/.test(String(otp))) return withCors({ error: 'Invalid OTP' }, 401)

    const verify = await checkOtp(phone, String(otp), 'driver')
    if (!verify.ok) return withCors({ error: verify.error }, verify.status)

    await connectDB()

    // Find or create driver
    let driver = await Driver.findOne({ phone }).select(DRIVER_PRIVATE_SELECT).lean() as any
    if (!driver) {
      const created = await Driver.create({ phone, registrationStep: 'otp', status: 'pending' })
      driver = created.toObject()
    }

    // "Continue with Google" for a Google account not linked yet: the app did
    // this OTP with the link ticket from /auth/driver/google (lib/google-signin).
    const google = body?.googleTicket ? await linkGoogleAfterOtp(Driver, driver._id, body.googleTicket, 'driver') : undefined
    if (google === 'linked') driver = (await Driver.findById(driver._id).select(DRIVER_PRIVATE_SELECT).lean()) || driver

    return await driverSignInResponse(driver, phone, body, req, google && google !== 'none' ? { google } : {})
  } catch (error: any) {
    console.error('[api/auth/driver/verify-otp]', error)
    return withCors({ error: 'Server error' }, 500)
  }
}
