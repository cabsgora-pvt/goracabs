export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cleanDriverLang } from '@/lib/driver-i18n'

export async function OPTIONS() {
  return corsOptions()
}

// Save the driver's FCM push token so the backend can send ride alerts even
// when the app is fully closed (Layer 2). The actual send happens wherever a
// ride is assigned to a driver — see the note in that flow.
//
// 2026-12-22: also the captain's app language, for the pushes we send them
// (lib/driver-i18n):
//   { token, language? }  token as before, language stored when known
//   { language }          language only (the captain switched language)
// language: en | hi | gu | mr | pa | bn | raj → Driver.appLanguage; any other
// value is ignored. 200 { success, language } (the stored language, null
// when none was accepted); 400 when there is neither a token nor a language.
export async function POST(req: NextRequest) {
  try {
    // A live session (B5): a logged-out token gets 401 SESSION_REVOKED and
    // cannot re-attach this phone to the account. Blocked captains may still
    // register (they get account notices).
    const s = await requireDriverSession(req)
    if (!s.ok) return withCors({ error: s.error, code: s.code }, s.status)
    const payload = s.payload

    const b = await req.json().catch(() => null)
    const token = typeof b?.token === 'string' ? b.token.trim() : ''
    const hasLanguage = b != null && typeof b === 'object' && 'language' in b
    const language = cleanDriverLang(b?.language)
    if (token.length > 4096 || (!token && !hasLanguage)) {
      return withCors({ error: 'Token is required' }, 400)
    }

    await connectDB()
    if (token) {
      // One phone, one account: a token another driver signed in with on this
      // phone leaves that account, or their ride offers would ring this phone.
      await Driver.updateMany({ fcmToken: token, _id: { $ne: payload.id } }, { $unset: { fcmToken: 1 } })
    }
    const set: Record<string, any> = {}
    if (token) set.fcmToken = token
    if (language) set.appLanguage = language
    if (Object.keys(set).length) await Driver.findByIdAndUpdate(payload.id, { $set: set })
    return withCors({ success: true, language })
  } catch (error: any) {
    console.error('[api/auth/driver/fcm-token]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
