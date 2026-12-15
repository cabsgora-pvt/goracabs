export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { signAppToken, invalidateAccountCache, APP_TOKEN_TTL_SECONDS } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { checkOtp } from '@/lib/otp'
import { normalizePhone } from '@/lib/phone'
import { rateLimitAsync } from '@/lib/rate-limit'
import { DRIVER_PRIVATE_SELECT, publicDriver } from '@/lib/driver-public'
import { afterOtpSignIn } from '@/lib/consent'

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

    // C6 consent record (+ C8 reviewer demo flag) — never fails the sign-in.
    // Optional body.consent: { terms, privacy } = the versions the app showed.
    await afterOtpSignIn('driver', driver._id, phone, body, req)

    // One phone per account: signing in ends every other session of this
    // driver (their tokens carry the old tokenVersion, so the next request
    // from that phone answers SESSION_REVOKED). tv: the new tokenVersion —
    // also bumped on block / delete / "log out from all devices".
    const bumped: any = await Driver.findByIdAndUpdate(driver._id, { $inc: { tokenVersion: 1 } }, { returnDocument: 'after' }).select('tokenVersion').lean()
    invalidateAccountCache('driver', String(driver._id))
    const tv = Number(bumped?.tokenVersion ?? (Number(driver.tokenVersion || 0) + 1))
    // C12: 30 days, renewable up to 180 days from this sign-in (authAt).
    const token = signAppToken({ id: driver._id, phone, type: 'driver', tv })
    // Never the face template or internal keys (same as GET /auth/driver/profile).
    driver = publicDriver(driver)

    // Set cookie
    const response = withCors(
      driver.status === 'approved'
        ? { token, driver, isApproved: true }
        : driver.status === 'rejected'
        ? { token, driver, isRejected: true, rejectionReason: driver.rejectionReason }
        : driver.registrationStep === 'submitted'
        ? { token, driver, registrationStep: 'submitted' }
        : { token, driver, registrationStep: driver.registrationStep || 'otp' }
    )

    response.cookies.set('driver_token', token, {
      httpOnly: true, secure: process.env.NODE_ENV === 'production', sameSite: 'lax', path: '/', maxAge: APP_TOKEN_TTL_SECONDS,
    })
    return response
  } catch (error: any) {
    console.error('[api/auth/driver/verify-otp]', error)
    return withCors({ error: 'Server error' }, 500)
  }
}
