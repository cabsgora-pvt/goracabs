export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { declineZoneAsk } from '@/lib/zone-switch'

export async function OPTIONS() { return corsOptions() }

// POST { zoneId, answer: 'no' } → "No" to "You are now in X Zone. Switch?":
// not asked again for that zone until the driver leaves it (lib/zone-switch).
// "Yes" is POST /auth/driver/zone/switch { toZoneId, via: 'popup' }.
export async function POST(req: NextRequest) {
  try {
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const payload = auth.payload as any
    const b = await req.json().catch(() => ({} as any))
    const zoneId = String(b?.zoneId || '')
    if (b?.answer !== 'no' || !/^[a-f0-9]{24}$/i.test(zoneId)) {
      return withCors({ error: "Send { zoneId, answer: 'no' }", code: 'BAD_ANSWER' }, 400)
    }
    await connectDB()
    const done = await declineZoneAsk(String(payload.id), zoneId)
    return withCors({ success: true, declined: done })
  } catch (err) {
    console.error('[api/auth/driver/zone/ask]', err)
    return withCors({ error: 'Could not save your answer' }, 500)
  }
}
