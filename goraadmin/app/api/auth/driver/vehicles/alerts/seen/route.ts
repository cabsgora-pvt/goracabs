export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() { return corsOptions() }

// POST → the driver dismissed the vehicle alerts in My vehicles ("someone
// tried to add your vehicle …"): alerts up to now are no longer returned.
export async function POST(req: NextRequest) {
  try {
    const a = await requireActiveDriver(req)
    if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
    await connectDB()
    await Driver.updateOne({ _id: a.id }, { $set: { vehicleAlertsSeenAt: new Date() } })
    return withCors({ success: true })
  } catch (e: any) {
    console.error('[api/auth/driver/vehicles/alerts/seen]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
