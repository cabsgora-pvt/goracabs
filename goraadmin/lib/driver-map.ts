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

/** Grid cell edge (m). */
export const PEAK_CELL_M = 500
/** At most this many cells are returned, busiest first. */
export const PEAK_TOP_N = 12
/**
 * A cell needs at least this many requests. One booking is not a "peak", and
 * a single pickup's cell would point at one rider's doorstep.
 */
export const PEAK_MIN_COUNT = 2
/** The live window (min). */
export const PEAK_LIVE_MIN = 60
/** Server-side cache per zone (ms). */
export const PEAK_CACHE_MS = 2 * 60_000
/** Most points read for one answer. */
const PEAK_MAX_POINTS = 20_000

export type PeakCell = { lat: number; lng: number; count: number; intensity: number; radiusM: number }

/**
 * Buckets [points] into ~[cellM] m square cells (the longitude step widened by
 * cos(latitude) at [refLat]) and returns the [topN] busiest cells with at
 * least [minCount] points, each at its cell's centre — never at a pickup —
 * with intensity = count / busiest count (0..1).
 */
export function peakCells(points: LatLng[], opts: { cellM?: number; topN?: number; minCount?: number; refLat?: number } = {}): PeakCell[] {
  const cellM = opts.cellM ?? PEAK_CELL_M
  const topN = opts.topN ?? PEAK_TOP_N
  const minCount = opts.minCount ?? PEAK_MIN_COUNT
  const valid = points.filter(p => validPoint(p?.lat, p?.lng))
  if (!valid.length) return []
  const refLat = opts.refLat ?? valid[0].lat
  const latStep = cellM / 111_320
  const lngStep = cellM / (111_320 * Math.max(0.05, Math.cos((refLat * Math.PI) / 180)))
  const cells = new Map<string, { i: number; j: number; count: number }>()
  for (const p of valid) {
    const i = Math.floor(p.lat / latStep), j = Math.floor(p.lng / lngStep)
    const k = `${i}:${j}`
    const c = cells.get(k)
    if (c) c.count++
    else cells.set(k, { i, j, count: 1 })
  }
  const top = [...cells.values()]
    .filter(c => c.count >= minCount)
    .sort((a, b) => b.count - a.count || a.i - b.i || a.j - b.j)
    .slice(0, topN)
  if (!top.length) return []
  const max = top[0].count
  const r6 = (v: number) => Math.round(v * 1e6) / 1e6
  return top.map(c => {
    const intensity = Math.round((c.count / max) * 100) / 100
    return {
      lat: r6((c.i + 0.5) * latStep),
      lng: r6((c.j + 0.5) * lngStep),
      count: c.count,
      intensity,
      radiusM: Math.round(cellM * (0.35 + 0.25 * intensity)),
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

  const live: any[] = await Ride.find({ zoneId: zid, createdAt: { $gte: new Date(now.getTime() - PEAK_LIVE_MIN * 60_000) }, ...hasPickup })
    .select('pickupLat pickupLng').limit(PEAK_MAX_POINTS).lean()
  let window = 'live'
  let points: LatLng[] = live.map(r => ({ lat: r.pickupLat, lng: r.pickupLng }))
  let cells = peakCells(points, { refLat })
  if (!cells.length) {
    const hour = istHour(now)
    const week: any[] = await Ride.aggregate([
      { $match: { zoneId: zid, createdAt: { $gte: new Date(now.getTime() - 7 * 24 * 3600_000), $lte: now }, ...hasPickup } },
      { $project: { pickupLat: 1, pickupLng: 1, h: { $hour: { date: '$createdAt', timezone: 'Asia/Kolkata' } } } },
      { $match: { h: hour } },
      { $limit: PEAK_MAX_POINTS },
    ])
    points = week.map(r => ({ lat: r.pickupLat, lng: r.pickupLng }))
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
