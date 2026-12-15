export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { ownImageRef, sameUploadRef } from '@/lib/own-upload'

export async function OPTIONS() { return corsOptions() }

// POST /api/auth/driver/profile-pic  body: { url }  → update the driver's photo
export async function POST(req: NextRequest) {
  try {
    // Blocked / deleted / signed-out drivers are refused, like accept/start/complete.
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload as any
    const { url } = await req.json()
    if (!url) return withCors({ error: 'url required' }, 400)
    await connectDB()
    // A driver's photo is the face scanned at registration and cannot be
    // swapped for another picture (riders must see who actually drives).
    const current: any = await Driver.findById(payload.id).select('faceReferencePhotoUrl profilePicUrl').lean()
    if (!current) return withCors({ error: 'Driver not found' }, 404)
    if (current.faceReferencePhotoUrl) {
      return withCors({ error: 'Your photo comes from your face verification and cannot be changed. Contact support if it needs updating.' }, 403)
    }
    // Only a picture this driver uploaded (lib/own-upload); the stored one may be re-sent.
    const value = sameUploadRef(url, current.profilePicUrl) ? current.profilePicUrl : await ownImageRef(url, req, 'driver', payload.id)
    if (!value) return withCors({ error: 'That picture was not uploaded from this account. Upload it again from the app.', code: 'NOT_YOUR_UPLOAD' }, 400)
    const driver: any = await Driver.findByIdAndUpdate(payload.id, { profilePicUrl: value }, { returnDocument: 'after' }).lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    return withCors({ success: true, profilePicUrl: value })
  } catch (e: any) {
    console.error('[api/auth/driver/profile-pic]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
