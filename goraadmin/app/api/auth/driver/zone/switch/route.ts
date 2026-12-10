export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { switchDriverZone } from '@/lib/zone-switch'

export async function OPTIONS() { return corsOptions() }

// POST { toZoneId, via?: 'manual' | 'popup' } → the driver changes city now
// (lib/zone-switch): { success, zoneId, zoneName, passEnded, wentOffline }.
// An active Captain Pass ends (no refund) — the app shows the City Change
// Alert before calling this. 409 ON_RIDE during a ride, SAME_ZONE, BUSY.
export async function POST(req: NextRequest) {
  try {
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const payload = auth.payload as any
    const b = await req.json().catch(() => ({} as any))
    await connectDB()
    const r = await switchDriverZone(String(payload.id), b?.toZoneId, b?.via === 'popup' ? 'popup' : 'manual')
    return withCors(r.body, r.status)
  } catch (err) {
    console.error('[api/auth/driver/zone/switch]', err)
    return withCors({ error: 'Could not change your city. Please try again.' }, 500)
  }
}
