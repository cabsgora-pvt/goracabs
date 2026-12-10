export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import ParkingSpot from '@/models/ParkingSpot'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanSpot, _clearParkingCache, parkingDefaults, feesOf } from '@/lib/parking'

// Airport / station parking areas (lib/parking).
// GET  → { spots, defaults }   each spot with `fees` (what it charges now)  (admin)
// POST { name, kind, polygonPath, pickupFee, dropFee, useDefaultFees?, vehicleTypes?, isActive? }
//      Changes what riders pay: admin password + audit.
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  const [rows, defaults] = await Promise.all([ParkingSpot.find({}).sort({ createdAt: 1 }).lean() as Promise<any[]>, parkingDefaults()])
  return NextResponse.json({ spots: rows.map(s => ({ ...s, fees: feesOf(s, defaults) })), defaults })
}

export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const body = await req.json().catch(() => null)
    const c = cleanSpot(body)
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    await connectDB()
    // An area picked from the map search keeps its map id (not added twice).
    const osmId = typeof body?.osmId === 'string' && /^[NWR]\d{1,12}$/.test(body.osmId) ? body.osmId : ''
    const spot: any = await ParkingSpot.create({ ...c.value, osmId, source: osmId ? 'map' : 'drawn' })
    _clearParkingCache()
    const f = feesOf(c.value, await parkingDefaults())
    await auditAdmin(req, (await requireAdmin(req)), 'parking_spot.create', {
      target: `parking:${spot._id}`,
      summary: `${c.value.name}: pickup ₹${f.pickupFee}, drop ₹${f.dropFee}${c.value.useDefaultFees ? ' (default rates)' : ''}`,
      details: { after: { ...c.value, polygonPath: `${c.value.polygonPath.length} points` } },
    })
    return NextResponse.json(spot, { status: 201 })
  } catch (err) {
    console.error('[api/parking-spots]', err)
    return NextResponse.json({ error: 'Could not save the parking area' }, { status: 500 })
  }
}
