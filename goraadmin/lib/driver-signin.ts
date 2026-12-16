import { NextRequest } from 'next/server'
import Driver from '@/models/Driver'
import { signAppToken, invalidateAccountCache, APP_TOKEN_TTL_SECONDS } from '@/lib/auth'
import { withCors } from '@/lib/cors'
import { publicDriver } from '@/lib/driver-public'
import { afterOtpSignIn } from '@/lib/consent'

/**
 * The driver session after a proven sign-in (phone OTP, or a linked Google
 * account): consent record, ends every other session of this driver, and the
 * response the app routes on (approved / rejected / registration step).
 * `driver` is a lean doc selected with DRIVER_PRIVATE_SELECT.
 */
export async function driverSignInResponse(
  driver: any,
  phone: string,
  body: any,
  req: NextRequest,
  extra: Record<string, any> = {},
) {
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
  const pub: any = publicDriver(driver)

  const response = withCors({
    ...(pub.status === 'approved'
      ? { token, driver: pub, isApproved: true }
      : pub.status === 'rejected'
      ? { token, driver: pub, isRejected: true, rejectionReason: pub.rejectionReason }
      : pub.registrationStep === 'submitted'
      ? { token, driver: pub, registrationStep: 'submitted' }
      : { token, driver: pub, registrationStep: pub.registrationStep || 'otp' }),
    ...extra,
  })

  response.cookies.set('driver_token', token, {
    httpOnly: true, secure: process.env.NODE_ENV === 'production', sameSite: 'lax', path: '/', maxAge: APP_TOKEN_TTL_SECONDS,
  })
  return response
}
