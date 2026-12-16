export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() {
  return corsOptions()
}

// Save the driver's FCM push token so the backend can send ride alerts even
// when the app is fully closed (Layer 2). The actual send happens wherever a
// ride is assigned to a driver — see the note in that flow.
export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const b = await req.json().catch(() => null)
    const token = typeof b?.token === 'string' ? b.token.trim() : ''
    if (!token || token.length > 4096) {
      return withCors({ error: 'Token is required' }, 400)
    }

    await connectDB()
    // One phone, one account: a token another driver signed in with on this
    // phone leaves that account, or their ride offers would ring this phone.
    await Driver.updateMany({ fcmToken: token, _id: { $ne: payload.id } }, { $unset: { fcmToken: 1 } })
    await Driver.findByIdAndUpdate(payload.id, { fcmToken: token })
    return withCors({ success: true })
  } catch (error: any) {
    console.error('[api/auth/driver/fcm-token]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
