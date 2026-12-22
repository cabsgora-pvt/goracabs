export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { ownImageRef } from '@/lib/own-upload'
import { isPrivateUpload } from '@/lib/ride-view'
import { loadRenewalList, checkRenewalBody, saveRenewal, renewalView, RENEWAL_LIMIT } from '@/lib/doc-renewal'

export async function OPTIONS() { return corsOptions() }

// R2 — the captain renews an expired / expiring document (lib/doc-renewal).
// A captain blocked by an expired document (DOCS_EXPIRED) is allowed here:
// only a blocked / deleted account or a revoked session is refused.
//
// GET → { docs: [{ type, name, expiry ('yyyy-MM-dd' IST | null),
//         state: 'expired' | 'expiring', daysLeft (negative when expired),
//         needsBack, needsNumber,
//         renewal: null | { status: 'pending' | 'rejected', expiryDate, uploadedAt, reason } }] }
//   Empty when nothing needs renewing (or the account is not approved).
export async function GET(req: NextRequest) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    await connectDB()
    const l = await loadRenewalList(a.id)
    if (!l) return withCors({ error: 'Driver not found' }, 404)
    return withCors({ docs: l.docs })
  } catch (e: any) {
    console.error('[api/auth/driver/documents/renewals]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}

// POST { type, frontUrl, backUrl?, number?, expiryDate: 'yyyy-MM-dd' | 'dd-MM-yyyy' }
//   frontUrl / backUrl: this captain's own private uploads (POST /api/upload
//   private=1 purpose=kyc).
//   200 { success, renewal: { status: 'pending', expiryDate, uploadedAt } }
//       (replaces an earlier pending / rejected renewal of that type)
//   409 RENEWAL_NOT_ALLOWED  the type is not on GET's list
//   400 BAD_EXPIRY           not a real date, not after today (IST), not after the current expiry
//   400 FRONT_REQUIRED / BACK_REQUIRED
//   400 PRIVATE_UPLOAD_REQUIRED  a public /uploads/ link
//   403 NOT_OWN_UPLOAD       an image that is not this captain's own upload
//   429 RATE_LIMITED
// The expired document stays as it is until an admin approves.
export async function POST(req: NextRequest) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    const body = await req.json().catch(() => ({} as any))
    if (!(await limitHit(`doc-renewal:${a.id}`, RENEWAL_LIMIT.PER_HOUR, 3600_000))) {
      return withCors({ error: 'Too many tries. Please try again later.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const l = await loadRenewalList(a.id)
    if (!l) return withCors({ error: 'Driver not found' }, 404)
    const c = checkRenewalBody(body, l.docs)
    if ('code' in c) return withCors({ error: c.error, code: c.code }, c.status)

    const img = async (u: any, side: string) => {
      if (u == null || u === '') return { missing: true as const }
      if (typeof u !== 'string') return { refusal: withCors({ error: `Upload the ${side} photo again`, code: 'NOT_OWN_UPLOAD' }, 403) }
      const ref = await ownImageRef(u, req, 'driver', a.id)
      if (!ref) return { refusal: withCors({ error: `Upload the ${side} photo again`, code: 'NOT_OWN_UPLOAD' }, 403) }
      // C9: KYC images are private uploads only.
      if (!isPrivateUpload(ref)) return { refusal: withCors({ error: `Upload the ${side} photo again`, code: 'PRIVATE_UPLOAD_REQUIRED' }, 400) }
      return { ref }
    }
    const front = await img(body.frontUrl, 'front')
    if ('missing' in front) return withCors({ error: `Add a photo of the renewed ${c.doc.name}`, code: 'FRONT_REQUIRED' }, 400)
    if ('refusal' in front) return front.refusal
    const back = await img(body.backUrl, 'back')
    if ('missing' in back) {
      if (c.doc.needsBack) return withCors({ error: `Add a photo of the back of the ${c.doc.name}`, code: 'BACK_REQUIRED' }, 400)
    } else if ('refusal' in back) return back.refusal

    const uploadedAt = new Date()
    const saved = await saveRenewal(a.id, {
      type: c.doc.type, name: c.doc.name, number: c.number || undefined,
      frontUrl: front.ref, backUrl: 'ref' in back ? back.ref : undefined,
      expiryDate: c.day, uploadedAt,
    })
    if (!saved) return withCors({ error: 'Driver not found' }, 404)
    const v = renewalView({ status: 'pending', expiryDate: c.day, uploadedAt })!
    return withCors({ success: true, renewal: { status: v.status, expiryDate: v.expiryDate, uploadedAt: v.uploadedAt } })
  } catch (e: any) {
    console.error('[api/auth/driver/documents/renewals]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}
