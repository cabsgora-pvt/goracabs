export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import { requireActiveRider } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cleanRiderLang } from '@/lib/rider-i18n'

export async function OPTIONS() {
  return corsOptions()
}

// POST /api/auth/user/fcm-token  (rider token)   body: { token, platform?, language? }
// Saves the rider's FCM push token (C10) so ride updates (accepted, arrived,
// started, completed, cancelled, captain changed, chat) reach a closed app.
// B25: also the rider app's language for those pushes (lib/rider-i18n):
//   { token, platform?, language? }  token as before, language stored when known
//   { language }                     language only (the rider switched
//                                    language) — token and platform untouched
// language: en | hi | gu | mr | pa | bn | raj → User.appLanguage; any other
// value is ignored.
//   200 { success: true, language }  (the language accepted, else null)
//   400 { error, code: 'TOKEN_REQUIRED' }  neither a token nor a language
export async function POST(req: NextRequest) {
  try {
    const auth = await requireActiveRider(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const b = await req.json().catch(() => null)
    const token = typeof b?.token === 'string' ? b.token.trim() : ''
    const hasLanguage = b != null && typeof b === 'object' && 'language' in b
    const language = cleanRiderLang(b?.language)
    if (token.length > 4096 || (!token && !hasLanguage)) return withCors({ error: 'Token is required', code: 'TOKEN_REQUIRED' }, 400)
    const platform = b?.platform === 'ios' || b?.platform === 'android' ? b.platform : undefined

    await connectDB()
    if (!token) {
      // Language only.
      if (language) await User.updateOne({ _id: auth.id }, { $set: { appLanguage: language } })
      return withCors({ success: true, language })
    }
    // One phone, one account: a token another rider signed in with on this
    // phone (logout → login as someone else) leaves that account, or that
    // account's ride updates and chat would keep arriving on this phone.
    await User.updateMany({ fcmToken: token, _id: { $ne: auth.id } }, { $unset: { fcmToken: 1, fcmPlatform: 1 } })
    const set: Record<string, any> = { fcmToken: token, ...(platform ? { fcmPlatform: platform } : {}), ...(language ? { appLanguage: language } : {}) }
    await User.updateOne({ _id: auth.id }, platform ? { $set: set } : { $set: set, $unset: { fcmPlatform: 1 } })
    return withCors({ success: true, language })
  } catch (error: any) {
    console.error('[api/auth/user/fcm-token]', error)
    return withCors({ error: 'Server error' }, 500)
  }
}
