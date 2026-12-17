import mongoose from 'mongoose'
import Zone from '@/models/Zone'
import Ride from '@/models/Ride'
import { pointInPolygon, distanceKm, type LatLng } from '@/lib/geo'

// ─────────────────────────────────────────────────────────────────────────────
// What the driver app draws on its home map: the driver's zone border (plus
// the nearby active zones, lighter) and the "peak areas" — where most ride
// requests in the driver's zone came from lately.
//
// GET /api/auth/driver/zone-map   → zoneMapFor()
// GET /api/auth/driver/peak-areas → peakAreasFor()
// ─────────────────────────────────────────────────────────────────────────────

/** A zone's polygon as drawn: finite lat/lng only; fewer than 3 points → []. */
export function cleanPolygon(path: any): LatLng[] {
  if (!Array.isArray(path)) return []
  const pts: LatLng[] = []
  for (const p of path) {
    const lat = Number(p?.lat), lng = Number(p?.lng)
    if (!Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180) continue
    pts.push({ lat: Math.round(lat * 1e6) / 1e6, lng: Math.round(lng * 1e6) / 1e6 })
  }
  return pts.length >= 3 ? pts : []
}

type Box = { minLat: number; maxLat: number; minLng: number; maxLng: number }

export function bboxOf(poly: LatLng[]): Box | null {
  if (poly.length < 3) return null
  let minLat = 90, maxLat = -90, minLng = 180, maxLng = -180
  for (const p of poly) {
    if (p.lat < minLat) minLat = p.lat
    if (p.lat > maxLat) maxLat = p.lat
    if (p.lng < minLng) minLng = p.lng
    if (p.lng > maxLng) maxLng = p.lng
  }
  return { minLat, maxLat, minLng, maxLng }
}

/** Straight-line km from [p] to the nearest edge of [b] (0 inside it). */
export function kmToBox(b: Box, p: LatLng): number {
  const lat = Math.min(Math.max(p.lat, b.minLat), b.maxLat)
  const lng = Math.min(Math.max(p.lng, b.minLng), b.maxLng)
  return distanceKm(p, { lat, lng })
}

/** Other active zones within this many km of the driver (or of their zone) are drawn too. */
export const NEAR_KM = 60
/** At most this many neighbouring zones, nearest first. */
export const MAX_NEIGHBOURS = 12
/** How often the app should fetch the zone map again (s). */
export const ZONE_MAP_REFRESH_SEC = 180

/** [lat, lng] as a point, or null when missing / not finite / out of range / 0,0. */
export function validPoint(lat: any, lng: any): LatLng | null {
  const a = Number(lat), b = Number(lng)
  if (lat == null || lng == null || lat === '' || lng === '') return null
  if (!Number.isFinite(a) || !Number.isFinite(b) || Math.abs(a) > 90 || Math.abs(b) > 180 || (a === 0 && b === 0)) return null
  return { lat: a, lng: b }
}

/**
 * The driver's zone (with its polygon), the active zones near them and which
 * active zone (if any) [here] is inside. Read from the database on every call,
 * so an admin's edit to a zone border shows on the app's next fetch.
 */
export async function zoneMapFor(driver: { zoneId?: any; zoneName?: string }, here: LatLng | null) {
  const zones: any[] = await Zone.find({ isActive: true })
    .select('name city type polygonPath centerLat centerLng updatedAt').lean()
  const ownId = driver?.zoneId ? String(driver.zoneId) : ''
  const shaped = zones.map(z => {
    const polygon = cleanPolygon(z.polygonPath)
    return {
      id: String(z._id),
      name: String(z.name || ''),
      city: String(z.city || ''),
      polygon,
      box: bboxOf(polygon),
      center: validPoint(z.centerLat, z.centerLng),
      updatedAt: z.updatedAt ? new Date(z.updatedAt) : null,
    }
  }).filter(z => z.polygon.length >= 3)

  const own = ownId ? shaped.find(z => z.id === ownId) || null : null
  const inside = here ? shaped.find(z => pointInPolygon(here, z.polygon)) || null : null
  // Where "near" is measured from: the driver, and their own zone.
  const anchors: LatLng[] = []
  if (here) anchors.push(here)
  if (own?.center) anchors.push(own.center)
  else if (own?.box) anchors.push({ lat: (own.box.minLat + own.box.maxLat) / 2, lng: (own.box.minLng + own.box.maxLng) / 2 })

  const neighbours = shaped
    .filter(z => z.id !== own?.id)
    .map(z => ({ z, km: anchors.length && z.box ? Math.min(...anchors.map(a => kmToBox(z.box!, a))) : Infinity }))
    // The zone the driver stands in is always sent, however the anchors fall.
    .filter(({ z, km }) => km <= NEAR_KM || z.id === inside?.id)
    .sort((a, b) => a.km - b.km)
    .slice(0, MAX_NEIGHBOURS)
    .map(({ z }) => ({ id: z.id, name: z.name, polygon: z.polygon }))
  if (inside && inside.id !== own?.id && !neighbours.some(n => n.id === inside.id)) {
    neighbours.unshift({ id: inside.id, name: inside.name, polygon: inside.polygon })
  }

  const stamps = [own, ...shaped.filter(z => neighbours.some(n => n.id === z.id))]
    .map(z => z?.updatedAt?.getTime() || 0)
  const newest = Math.max(0, ...stamps)

  return {
    zone: own ? {
      id: own.id, name: own.name, city: own.city, polygon: own.polygon,
      center: own.center || (own.box ? { lat: (own.box.minLat + own.box.maxLat) / 2, lng: (own.box.minLng + own.box.maxLng) / 2 } : null),
    } : null,
    // The driver has a zone, but it is switched off or has no border yet.
    zoneMissing: !!ownId && !own,
    zoneName: own?.name || String(driver?.zoneName || ''),
    neighbours,
    insideZoneId: here ? (inside?.id || null) : undefined,
    insideZoneName: here ? (inside?.name || null) : undefined,
    updatedAt: newest ? new Date(newest).toISOString() : null,
    refreshSec: ZONE_MAP_REFRESH_SEC,
  }
}

// ── Peak areas ──────────────────────────────────────────────────────────────

/**
 * Grid cell edge (m) of the answer (kept for the app: `cellM`). Batch D10:
 * points are bucketed on a finer [PEAK_FINE_M] grid and neighbouring fine
 * cells are joined, so one busy spot split across a cell border is one peak.
 */
export const PEAK_CELL_M = 500
/** The fine grid (m); a peak gathers its 3 × 3 fine cells (~750 m across). */
export const PEAK_FINE_M = 250
/** At most this many cells are returned, busiest first. */
export const PEAK_TOP_N = 12
/**
 * A peak needs at least this many different riders. One booking — or one
 * rider booking again and again — is not a "peak", and could point at one
 * rider's doorstep.
 */
export const PEAK_MIN_COUNT = 2
/** The live window (min). */
export const PEAK_LIVE_MIN = 60
/** Server-side cache per zone (ms). */
export const PEAK_CACHE_MS = 2 * 60_000
/** Most points read for one answer. */
const PEAK_MAX_POINTS = 20_000

export type PeakCell = { lat: number; lng: number; count: number; intensity: number; radiusM: number }
/** A ride request's pickup; [who] (the rider) counts them once per peak. */
export type PeakPoint = LatLng & { who?: string | null }

/**
 * Where ride requests cluster (batch D10 — "popular locations should be
 * accurate"). Before, each point fell in a fixed ~500 m square and the circle
 * sat at that square's centre: up to ~350 m from where riders actually stood,
 * a busy station split by a square's edge showed as two weak peaks, and one
 * rider rebooking five times made a "peak" alone.
 *
 * Now: points go into ~[fineM] m cells (the longitude step widened by
 * cos(latitude) at [refLat]); each cell's score is the number of DIFFERENT
 * riders in it and its 8 neighbours; the best cells are taken greedily, each
 * claiming its 3 × 3 block so a peak is never counted twice. A peak sits at
 * the mean of its own points (rounded to ~100 m — never one pickup: it needs
 * [minCount] different riders) with a radius from how spread they are.
 * At most [topN], busiest first, intensity = count / busiest count (0..1).
 */
export function peakCells(points: PeakPoint[], opts: { fineM?: number; topN?: number; minCount?: number; refLat?: number; cellM?: number } = {}): PeakCell[] {
  const fineM = opts.fineM ?? (opts.cellM ? opts.cellM / 2 : PEAK_FINE_M)
  const topN = opts.topN ?? PEAK_TOP_N
  const minCount = opts.minCount ?? PEAK_MIN_COUNT
  const valid = points.filter(p => validPoint(p?.lat, p?.lng))
  if (!valid.length) return []
  const refLat = opts.refLat ?? valid[0].lat
  const latStep = fineM / 111_320
  const lngStep = fineM / (111_320 * Math.max(0.05, Math.cos((refLat * Math.PI) / 180)))
  type Cell = { i: number; j: number; pts: PeakPoint[] }
  const cells = new Map<string, Cell>()
  valid.forEach(p => {
    const i = Math.floor(p.lat / latStep), j = Math.floor(p.lng / lngStep)
    const k = `${i}:${j}`
    const c = cells.get(k)
    if (c) c.pts.push(p)
    else cells.set(k, { i, j, pts: [p] })
  })
  // The points of a cell and its 8 neighbours, and how many riders they are.
  let anon = 0
  const whoOf = new Map<PeakPoint, string>()
  for (const p of valid) whoOf.set(p, p.who ? `r:${p.who}` : `a:${anon++}`)
  const block = (c: Cell) => {
    const pts: PeakPoint[] = []
    for (let di = -1; di <= 1; di++) for (let dj = -1; dj <= 1; dj++) {
      const n = cells.get(`${c.i + di}:${c.j + dj}`)
      if (n) pts.push(...n.pts)
    }
    return pts
  }
  const riders = (pts: PeakPoint[]) => new Set(pts.map(p => whoOf.get(p)!)).size
  const scored = [...cells.values()].map(c => ({ c, score: riders(block(c)) }))
    .filter(x => x.score >= minCount)
    .sort((a, b) => b.score - a.score || a.c.i - b.c.i || a.c.j - b.c.j)
  const used = new Set<PeakPoint>()
  const picked: { pts: PeakPoint[]; count: number }[] = []
  for (const { c } of scored) {
    if (picked.length >= topN) break
    // Only points no earlier peak took: neighbouring peaks never share a rider's request.
    const pts = block(c).filter(p => !used.has(p))
    const count = riders(pts)
    if (count < minCount) continue
    pts.forEach(p => used.add(p))
    picked.push({ pts, count })
  }
  if (!picked.length) return []
  picked.sort((a, b) => b.count - a.count)
  const max = picked[0].count
  const r3 = (v: number) => Math.round(v * 1e3) / 1e3   // ~110 m
  return picked.map(({ pts, count }) => {
    const lat = pts.reduce((t, p) => t + p.lat, 0) / pts.length
    const lng = pts.reduce((t, p) => t + p.lng, 0) / pts.length
    const spreadM = pts.reduce((t, p) => t + distanceKm({ lat, lng }, p) * 1000, 0) / pts.length
    const intensity = Math.round((count / max) * 100) / 100
    return {
      lat: r3(lat),
      lng: r3(lng),
      count,
      intensity,
      radiusM: Math.round(Math.min(450, Math.max(150, spreadM * 1.5 + 60))),
    }
  })
}

const peakCache = new Map<string, { at: number; data: any }>()
/** Test hook. */
export function _clearPeakCache() { peakCache.clear() }

/** The hour of day in India for [d] (0..23). */
export function istHour(d: Date): number {
  return Number(new Intl.DateTimeFormat('en-GB', { hour: '2-digit', hour12: false, timeZone: 'Asia/Kolkata' }).format(d)) % 24
}

/**
 * The busiest ~500 m cells of ride requests (any status: a request is demand
 * whether or not it was served) in [zoneId] over the last 60 minutes; when the
 * last hour has none worth showing, the last 7 days at this hour of day.
 * Cached per zone for [PEAK_CACHE_MS].
 */
export async function peakAreasFor(zoneId: string, now = new Date()) {
  const empty = { window: 'none', cells: [] as PeakCell[], cellM: PEAK_CELL_M, total: 0 }
  if (!zoneId || !mongoose.Types.ObjectId.isValid(zoneId)) return { ...empty, generatedAt: now.toISOString(), cached: false }
  const hit = peakCache.get(zoneId)
  if (hit && now.getTime() - hit.at < PEAK_CACHE_MS) return { ...hit.data, cached: true }

  const zid = new mongoose.Types.ObjectId(zoneId)
  const zone: any = await Zone.findById(zid).select('centerLat').lean()
  const refLat = Number(zone?.centerLat) || undefined
  const hasPickup = { pickupLat: { $type: 'number' }, pickupLng: { $type: 'number' } }

  // Play-review demo rides are not demand.
  const real = { isDemo: { $ne: true } }
  const live: any[] = await Ride.find({ zoneId: zid, createdAt: { $gte: new Date(now.getTime() - PEAK_LIVE_MIN * 60_000) }, ...hasPickup, ...real })
    .select('pickupLat pickupLng riderId').limit(PEAK_MAX_POINTS).lean()
  let window = 'live'
  let points: PeakPoint[] = live.map(r => ({ lat: r.pickupLat, lng: r.pickupLng, who: r.riderId ? String(r.riderId) : null }))
  let cells = peakCells(points, { refLat })
  if (!cells.length) {
    const hour = istHour(now)
    const week: any[] = await Ride.aggregate([
      { $match: { zoneId: zid, createdAt: { $gte: new Date(now.getTime() - 7 * 24 * 3600_000), $lte: now }, ...hasPickup, ...real } },
      { $project: { pickupLat: 1, pickupLng: 1, riderId: 1, h: { $hour: { date: '$createdAt', timezone: 'Asia/Kolkata' } } } },
      { $match: { h: hour } },
      { $limit: PEAK_MAX_POINTS },
    ])
    points = week.map(r => ({ lat: r.pickupLat, lng: r.pickupLng, who: r.riderId ? String(r.riderId) : null }))
    cells = peakCells(points, { refLat })
    window = cells.length ? 'week' : 'none'
  }
  const data = { window, cells, cellM: PEAK_CELL_M, total: points.length, generatedAt: now.toISOString() }
  peakCache.set(zoneId, { at: now.getTime(), data })
  // A long-running process with many zones: keep the cache small.
  if (peakCache.size > 500) {
    for (const [k, v] of peakCache) if (now.getTime() - v.at >= PEAK_CACHE_MS) peakCache.delete(k)
  }
  return { ...data, cached: false }
}
