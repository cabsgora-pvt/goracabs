export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { peakAreasFor, PEAK_CACHE_MS } from '@/lib/driver-map'

export async function OPTIONS() { return corsOptions() }

// GET → where most ride requests in the driver's zone came from:
//   { zoneId, window: 'live' (last 60 min) | 'week' (last 7 days, this hour) | 'none',
//     cells: [{lat, lng, count, intensity 0..1, radiusM}], cellM, total,
//     generatedAt, refreshSec, cached }
// ~500 m grid cells, busiest first, at most 12, each with at least 2 requests;
// positions are cell centres, never a pickup point. Cached 2 min per zone.
export async function GET(req: NextRequest) {
  const p: any = requireDriverAuth(req); if (!p) return withCors({ error: 'Unauthorized' }, 401)
  await connectDB()
  const d: any = await Driver.findById(p.id).select('zoneId zoneName status').lean()
  if (!d || d.status === 'deleted') return withCors({ error: 'Driver not found' }, 404)
  const zoneId = d.zoneId ? String(d.zoneId) : ''
  const peaks = await peakAreasFor(zoneId)
  return withCors({ zoneId, zoneName: d.zoneName || '', ...peaks, refreshSec: Math.round(PEAK_CACHE_MS / 1000) })
}
