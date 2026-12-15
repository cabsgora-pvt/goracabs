export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { ownImageRef, sameUploadRef } from '@/lib/own-upload'

export async function OPTIONS() { return corsOptions() }

// POST /api/auth/driver/qr  body: { qrUrl }  → save the driver's payment QR image
export async function POST(req: NextRequest) {
  try {
    // Blocked / deleted / signed-out drivers are refused, like accept/start/complete.
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload as any
    const { qrUrl } = await req.json()
    await connectDB()
    // Riders scan this to pay, so it must be an image this driver uploaded
    // (lib/own-upload) — never an outside link. '' removes it; the stored
    // one may be re-sent.
    let value = ''
    if (qrUrl) {
      const cur: any = await Driver.findById(payload.id).select('paymentQrUrl').lean()
      if (!cur) return withCors({ error: 'Driver not found' }, 404)
      const ok = sameUploadRef(qrUrl, cur.paymentQrUrl) ? cur.paymentQrUrl : await ownImageRef(qrUrl, req, 'driver', payload.id)
      if (!ok) return withCors({ error: 'That picture was not uploaded from this account. Upload it again from the app.', code: 'NOT_YOUR_UPLOAD' }, 400)
      value = ok
    }
    await Driver.findByIdAndUpdate(payload.id, { paymentQrUrl: value })
    return withCors({ success: true, paymentQrUrl: value })
  } catch (e: any) {
    console.error('[api/auth/driver/qr]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
