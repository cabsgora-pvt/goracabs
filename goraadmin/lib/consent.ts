import { NextRequest } from 'next/server'
import Driver from '@/models/Driver'
import User from '@/models/User'
import { getSettingsAsync } from '@/lib/settings'
import { legalVersions } from '@/lib/legal'
import { clientIp } from '@/lib/rate-limit'
import { isReviewPhone } from '@/lib/review-access'

// After every successful OTP sign-in (both verify-otp routes):
//   • C6 consent: { termsVersion, privacyVersion, at, ip } — the versions the
//     app sent in `consent: { terms, privacy }`, else the ones in force
//     (lib/legal legalVersions). Apps already show "By continuing you agree…".
//   • C8: a reviewer demo number (lib/review-access) marks the account isDemo.
// Never fails the sign-in.
const VER = (v: any) => (typeof v === 'string' && /^[\w.\-]{1,20}$/.test(v.trim()) ? v.trim() : '')

export async function afterOtpSignIn(kind: 'rider' | 'driver', id: any, phone: string, body: any, req: NextRequest): Promise<{ isDemo: boolean }> {
  try {
    const current = legalVersions(await getSettingsAsync().catch(() => ({})))
    const c = body?.consent && typeof body.consent === 'object' ? body.consent : {}
    const set: Record<string, any> = {
      consent: {
        termsVersion: VER(c.terms) || current.termsVersion,
        privacyVersion: VER(c.privacy) || current.privacyVersion,
        at: new Date(),
        ip: clientIp(req).slice(0, 64),
      },
    }
    const review = await isReviewPhone(phone, kind === 'driver' ? 'driver' : 'user')
    if (review.active) set.isDemo = true
    const Model: any = kind === 'driver' ? Driver : User
    await Model.updateOne({ _id: id }, { $set: set })
    return { isDemo: review.active }
  } catch (e) {
    console.error('[consent] not recorded', (e as any)?.message)
    return { isDemo: false }
  }
}
