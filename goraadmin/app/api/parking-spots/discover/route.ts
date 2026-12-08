export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import ParkingSpot from '@/models/ParkingSpot'
import { guardAdmin } from '@/lib/admin-guard'
import { pointInPolygon } from '@/lib/geo'
import { boxOf, placesIn, placesNamed, type FoundPlace } from '@/lib/osm-places'

// Airports, railway stations and bus stands found on the map (lib/osm-places),
// with their border, for the admin to add as parking areas. Nothing is saved
// here (POST /api/parking-spots/import does that).
// GET ?zoneId=…            → { zone, places }   everything in that zone
// GET ?q=…&lat=…&lng=…     → { places }         one place by name near there
// Each place: { osmId, name, kind, center, polygonPath, outline, suggested, exists }
// exists: already a parking area (same map id, or an area drawn around it).
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  try {
    await connectDB()
    const u = req.nextUrl.searchParams
    const spots: any[] = await ParkingSpot.find({}).select('osmId polygonPath').lean()
    const mark = (list: FoundPlace[]) => list.map(p => ({
      ...p,
      exists: spots.some(s => (s.osmId && s.osmId === p.osmId) || (Array.isArray(s.polygonPath) && s.polygonPath.length >= 3 && pointInPolygon(p.center, s.polygonPath))),
    }))
    const zoneId = u.get('zoneId')
    if (zoneId) {
      if (!mongoose.isValidObjectId(zoneId)) return NextResponse.json({ error: 'Invalid zone' }, { status: 400 })
      const zone: any = await Zone.findById(zoneId).select('name polygonPath').lean()
      if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
      const box = boxOf(zone.polygonPath || [])
      if (!box) return NextResponse.json({ error: 'This zone has no border on the map' }, { status: 400 })
      const places = await placesIn(box, zone.name)
      return NextResponse.json({ zone: { id: String(zone._id), name: zone.name }, places: mark(places) })
    }
    const q = (u.get('q') || '').trim()
    const lat = Number(u.get('lat')), lng = Number(u.get('lng'))
    if (!q || !Number.isFinite(lat) || !Number.isFinite(lng)) return NextResponse.json({ error: 'zoneId, or q with lat and lng, is required' }, { status: 400 })
    return NextResponse.json({ places: mark(await placesNamed(q, { lat, lng })) })
  } catch (e: any) {
    return NextResponse.json({ error: /Map search failed|timeout|abort|fetch failed/i.test(String(e?.message || e?.name))
      ? 'The map search is busy right now. Try again in a minute.' : 'Could not search the map' }, { status: 502 })
  }
}
