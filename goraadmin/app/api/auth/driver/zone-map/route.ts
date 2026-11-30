export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { zoneMapFor, validPoint } from '@/lib/driver-map'

export async function OPTIONS() { return corsOptions() }

// GET ?lat=&lng= → the driver's zone border for the home map:
//   { zone: {id, name, city, polygon: [{lat,lng}], center} | null, zoneMissing,
//     zoneName, neighbours: [{id, name, polygon}], insideZoneId, insideZoneName,
//     updatedAt, refreshSec }
// Read from the database every time (no cache), so a border the admin edits
// shows on the app's next fetch. lat/lng (optional) is the driver's position:
// nearby zones are measured from it, and insideZoneId says which active zone
// it falls in (null = outside every active zone).
export async function GET(req: NextRequest) {
  const p: any = requireDriverAuth(req); if (!p) return withCors({ error: 'Unauthorized' }, 401)
  await connectDB()
  const d: any = await Driver.findById(p.id).select('zoneId zoneName status').lean()
  if (!d || d.status === 'deleted') return withCors({ error: 'Driver not found' }, 404)
  const sp = req.nextUrl.searchParams
  const here = validPoint(sp.get('lat'), sp.get('lng'))
  const map = await zoneMapFor(d, here)
  return withCors(map)
}
