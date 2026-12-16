export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import { requireActiveRider } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() {
  return corsOptions()
}

// POST /api/auth/user/fcm-token  (rider token)   body: { token, platform? }
// Saves the rider's FCM push token (C10) so ride updates (accepted, arrived,
// started, completed, cancelled, captain changed, chat) reach a closed app.
//   200 { success: true }
//   400 { error, code: 'TOKEN_REQUIRED' }
export async function POST(req: NextRequest) {
  try {
    const auth = await requireActiveRider(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const b = await req.json().catch(() => null)
    const token = typeof b?.token === 'string' ? b.token.trim() : ''
    if (!token || token.length > 4096) return withCors({ error: 'Token is required', code: 'TOKEN_REQUIRED' }, 400)
    const platform = b?.platform === 'ios' || b?.platform === 'android' ? b.platform : undefined

    await connectDB()
    // One phone, one account: a token another rider signed in with on this
    // phone (logout → login as someone else) leaves that account, or that
    // account's ride updates and chat would keep arriving on this phone.
    await User.updateMany({ fcmToken: token, _id: { $ne: auth.id } }, { $unset: { fcmToken: 1, fcmPlatform: 1 } })
    await User.updateOne(
      { _id: auth.id },
      platform ? { $set: { fcmToken: token, fcmPlatform: platform } } : { $set: { fcmToken: token }, $unset: { fcmPlatform: 1 } },
    )
    return withCors({ success: true })
  } catch (error: any) {
    console.error('[api/auth/user/fcm-token]', error)
    return withCors({ error: 'Server error' }, 500)
  }
}
