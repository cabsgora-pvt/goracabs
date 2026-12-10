export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import ParkingSpot from '@/models/ParkingSpot'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanSpot, _clearParkingCache, parkingDefaults, feesOf } from '@/lib/parking'

// Adds places found on the map (GET /api/parking-spots/discover) as parking
// areas with the default rates for their kind. A place already added (same
// map id) is skipped.
// POST { places: [{ osmId, name, kind, polygonPath }] }  → { added, skipped }
// Changes what riders pay: admin password + audit.
const OSM_ID = /^[NWR]\d{1,12}$/

export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const body = await req.json().catch(() => null)
    const list: any[] = Array.isArray(body?.places) ? body.places : []
    if (list.length === 0) return NextResponse.json({ error: 'Pick at least one place' }, { status: 400 })
    if (list.length > 50) return NextResponse.json({ error: 'At most 50 places at a time' }, { status: 400 })
    const rows: any[] = []
    for (const p of list) {
      const osmId = String(p?.osmId || '')
      if (!OSM_ID.test(osmId)) return NextResponse.json({ error: 'A place is missing its map id' }, { status: 400 })
      if (!['airport', 'railway', 'bus'].includes(p?.kind)) return NextResponse.json({ error: `${p?.name || 'A place'}: unknown kind` }, { status: 400 })
      const c = cleanSpot({ name: p.name, kind: p.kind, polygonPath: p.polygonPath, pickupFee: 0, dropFee: 0, useDefaultFees: true, isActive: true })
      if ('error' in c) return NextResponse.json({ error: `${p?.name || 'A place'}: ${c.error}` }, { status: 400 })
      if (rows.some(r => r.osmId === osmId)) continue
      rows.push({ ...c.value, osmId, source: 'map' })
    }
    await connectDB()
    const have = new Set((await ParkingSpot.find({ osmId: { $in: rows.map(r => r.osmId) } }).select('osmId').lean() as any[]).map(s => s.osmId))
    const fresh = rows.filter(r => !have.has(r.osmId))
    const made: any[] = fresh.length ? await ParkingSpot.insertMany(fresh) : []
    _clearParkingCache()
    if (made.length) {
      const d = await parkingDefaults()
      await auditAdmin(req, (await requireAdmin(req)), 'parking_spot.import', {
        target: 'parking:map',
        summary: `Added ${made.length} from the map (default rates): ${fresh.map(r => { const f = feesOf(r, d); return `${r.name} ₹${f.pickupFee}/₹${f.dropFee}` }).join(', ')}`.slice(0, 900),
        details: { after: fresh.map(r => ({ name: r.name, kind: r.kind, osmId: r.osmId, points: r.polygonPath.length })) },
      })
    }
    return NextResponse.json({ added: made.length, skipped: rows.length - made.length }, { status: made.length ? 201 : 200 })
  } catch (err) {
    console.error('[api/parking-spots/import]', err)
    return NextResponse.json({ error: 'Could not add the places' }, { status: 500 })
  }
}
