export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanDefaults, parkingDefaults, _clearParkingCache, DEFAULT_FEES } from '@/lib/parking'

// The default parking rates per kind (lib/parking). Every area set to "use the
// default rates" (all the areas found on the map) charges these.
// GET → { defaults, builtIn }
// PUT { defaults: { airport: { pickupFee, dropFee }, railway, bus, other } }
//     Changes what riders pay: admin password + audit.
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  return NextResponse.json({ defaults: await parkingDefaults(), builtIn: DEFAULT_FEES })
}

export async function PUT(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const body = await req.json().catch(() => null)
    const c = cleanDefaults(body?.defaults, true)
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    await connectDB()
    const before = await parkingDefaults()
    await Settings.updateOne({ key: 'global' }, { $set: { 'parking.defaults': c.value, 'parking.changedAt': new Date() } }, { upsert: true })
    _clearParkingCache()
    const fmt = (d: any) => Object.entries(d).map(([k, v]: any) => `${k} ₹${v.pickupFee}/₹${v.dropFee}`).join(', ')
    await auditAdmin(req, (await requireAdmin(req)), 'parking_defaults.update', {
      target: 'settings:parking',
      summary: `Default parking rates (pickup/drop): ${fmt(c.value)}`,
      details: { before, after: c.value },
    })
    return NextResponse.json({ defaults: c.value })
  } catch (err) {
    console.error('[api/parking-spots/defaults]', err)
    return NextResponse.json({ error: 'Could not save the default rates' }, { status: 500 })
  }
}
