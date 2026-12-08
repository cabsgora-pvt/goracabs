// ─────────────────────────────────────────────────────────────────────────────
// Airports, railway stations and bus stands from the map, with their border
// (admin: Zones → Airport & station parking → "Find on the map").
//
// Google's map APIs give a place's point but not its outline, so this asks
// OpenStreetMap's Nominatim (the free search behind openstreetmap.org):
//   • one search per kind ("airport", "railway station", "bus station") in the
//     zone's box, then one lookup for the outlines (polygon_geojson: a search
//     by kind comes back without them);
//   • at most one request a second and a named User-Agent, as its usage policy
//     asks; results kept for a day; no rider or admin data is sent, only the
//     kind and the zone's box;
//   • military airfields, metro / under-construction stations and bus stops
//     are left out;
//   • a place mapped as a point only (most stations) gets a round border
//     (railway 300 m, bus 150 m, airport 800 m) that the admin can drag. The
//     map's point for a station is often on the tracks, and its gates and
//     forecourt 200–250 m away (Bhagat Ki Kothi), so a station's is wide;
//     a station mapped as a small building gets the round one too, so the
//     forecourt where cabs wait is inside;
//   • `suggested`: airports and the main stations (Junction / Cantt / the
//     city's own name / the best-known one) are ticked; small halts and bus
//     stands are listed unticked, so nothing is charged there by mistake.
// ─────────────────────────────────────────────────────────────────────────────
import { distanceKm, type LatLng } from '@/lib/geo'

export type OsmKind = 'airport' | 'railway' | 'bus'
export type FoundPlace = {
  osmId: string            // "W239937938"
  name: string
  kind: OsmKind
  center: LatLng
  polygonPath: LatLng[]
  outline: 'map' | 'round' // the place's own border, or a round one around its point
  suggested: boolean
}

const BASE = 'https://nominatim.openstreetmap.org'
const UA = 'GoraAdmin/1.0 (parking areas)'
const QUERIES: Record<OsmKind, string> = { airport: 'airport', railway: 'railway station', bus: 'bus station' }
const ROUND_M: Record<OsmKind, number> = { airport: 800, railway: 300, bus: 150 }
const MAX_POINTS = 60

// ── geometry ────────────────────────────────────────────────────────────────
const M_PER_DEG = 111_320

/** A round border of [r] metres around [c] (16 corners). */
export function roundArea(c: LatLng, r: number, n = 16): LatLng[] {
  const out: LatLng[] = []
  const k = Math.cos((c.lat * Math.PI) / 180) || 1
  for (let i = 0; i < n; i++) {
    const t = (2 * Math.PI * i) / n
    out.push({ lat: +(c.lat + (r * Math.cos(t)) / M_PER_DEG).toFixed(6), lng: +(c.lng + (r * Math.sin(t)) / (M_PER_DEG * k)).toFixed(6) })
  }
  return out
}

/** Middle of a ring (average of its corners). */
export function centerOf(p: LatLng[]): LatLng {
  return { lat: p.reduce((s, x) => s + x.lat, 0) / p.length, lng: p.reduce((s, x) => s + x.lng, 0) / p.length }
}

/** Farthest corner from the middle, in metres. */
function reachM(p: LatLng[], c: LatLng): number {
  return Math.max(...p.map(x => distanceKm(c, x) * 1000))
}

/** Rough area (m²) of a ring, to pick the biggest part of a multipolygon. */
function areaM2(p: LatLng[]): number {
  if (p.length < 3) return 0
  const k = Math.cos((p[0].lat * Math.PI) / 180)
  let s = 0
  for (let i = 0, j = p.length - 1; i < p.length; j = i++) s += (p[j].lng * k * M_PER_DEG) * (p[i].lat * M_PER_DEG) - (p[i].lng * k * M_PER_DEG) * (p[j].lat * M_PER_DEG)
  return Math.abs(s / 2)
}

/** Douglas–Peucker: fewer corners, same shape (tolerance in metres). */
function simplifyM(p: LatLng[], tolM: number): LatLng[] {
  if (p.length <= 3) return p
  const k = Math.cos((p[0].lat * Math.PI) / 180)
  const xy = p.map(q => ({ x: q.lng * k * M_PER_DEG, y: q.lat * M_PER_DEG }))
  const keep = new Array(p.length).fill(false)
  keep[0] = keep[p.length - 1] = true
  const stack: [number, number][] = [[0, p.length - 1]]
  while (stack.length) {
    const [a, b] = stack.pop()!
    let best = -1, far = 0
    const dx = xy[b].x - xy[a].x, dy = xy[b].y - xy[a].y, len = Math.hypot(dx, dy) || 1
    for (let i = a + 1; i < b; i++) {
      const d = Math.abs(dy * xy[i].x - dx * xy[i].y + xy[b].x * xy[a].y - xy[b].y * xy[a].x) / len
      if (d > far) { far = d; best = i }
    }
    if (best > 0 && far > tolM) { keep[best] = true; stack.push([a, best], [best, b]) }
  }
  return p.filter((_, i) => keep[i])
}

/** The ring with at most [max] corners (coarser until it fits). */
export function fewerCorners(p: LatLng[], max = MAX_POINTS): LatLng[] {
  let out = p, tol = 3
  while (out.length > max && tol < 2000) { out = simplifyM(p, tol); tol *= 1.6 }
  if (out.length > max) out = out.filter((_, i) => i % Math.ceil(out.length / max) === 0)
  return out.map(x => ({ lat: +x.lat.toFixed(6), lng: +x.lng.toFixed(6) }))
}

/** The outer ring of a GeoJSON polygon / the biggest part of a multipolygon,
 *  as corners (no repeated closing corner). Null for a point or a line. */
export function ringOf(g: any): LatLng[] | null {
  const toRing = (r: any): LatLng[] => (Array.isArray(r) ? r : [])
    .filter((c: any) => Array.isArray(c) && Number.isFinite(c[0]) && Number.isFinite(c[1]))
    .map((c: number[]) => ({ lat: c[1], lng: c[0] }))
  let ring: LatLng[] = []
  if (g?.type === 'Polygon') ring = toRing(g.coordinates?.[0])
  else if (g?.type === 'MultiPolygon') {
    for (const poly of g.coordinates || []) { const r = toRing(poly?.[0]); if (areaM2(r) > areaM2(ring)) ring = r }
  } else return null
  const a = ring[0], z = ring[ring.length - 1]
  if (ring.length > 1 && a.lat === z.lat && a.lng === z.lng) ring = ring.slice(0, -1)
  return ring.length >= 3 ? ring : null
}

// ── which results are real airports / stations ──────────────────────────────
const NOT_AIRPORT = /air\s*base|air\s*force|\bafs\b|\bias\b|military|heli|flying club|gliding|air\s*strip|airstrip|aero\s*club/i
const NOT_STATION = /metro|\(u\/c\)|under construction|monorail|\blrt\b|\bmrts\b|goods|freight|yard|siding|\bcabin\b|depot/i
const MAIN_STATION = /junction|\bjn\b|\bjn\.|cantt|cantonment|terminus|terminal|central|\bcity\b/i

/** Kind of a Nominatim result, or null when it is not one we charge at. */
export function kindOf(x: any, wanted: OsmKind): OsmKind | null {
  const cat = String(x?.category || x?.class || ''), type = String(x?.type || '')
  const name = String(x?.name || '').trim()
  const t = x?.extratags || {}
  if (!name) return null
  if (wanted === 'airport') {
    if (cat !== 'aeroway' || type !== 'aerodrome') return null
    if (t.military || t.landuse === 'military' || /military|airforce|air_force/i.test(String(t.aerodrome || t['aerodrome:type'] || ''))) return null
    if (t.disused === 'yes' || t.abandoned === 'yes' || t['disused:aeroway'] || /closed|disused|abandoned/i.test(String(t.aerodrome || ''))) return null
    if (NOT_AIRPORT.test(name)) return null
    // A real passenger airport has an IATA code or says so in its name.
    if (!t.iata && !/airport/i.test(name)) return null
    return 'airport'
  }
  if (wanted === 'railway') {
    if (cat !== 'railway' || type !== 'station') return null
    if (t.station === 'subway' || t.station === 'light_rail' || t.station === 'monorail') return null
    if (t.subway === 'yes' || t.light_rail === 'yes' || t.monorail === 'yes' || t.train === 'no') return null
    if (t.construction || t['railway:historic'] || t.disused === 'yes' || t.abandoned === 'yes') return null
    if (NOT_STATION.test(name)) return null
    return 'railway'
  }
  if (cat !== 'amenity' || type !== 'bus_station') return null
  // Mapped as a bus station but a stop, a private car park or a shop name.
  if (/bus\s*stop|parking|metro|\bbrts\b|depot|workshop/i.test(name)) return null
  if (!/\bbus|roadways|srtc|\bisbt\b|\badda\b/i.test(name)) return null
  return 'bus'
}

/** One search result as a place with a border. */
export function placeOf(x: any, kind: OsmKind): FoundPlace | null {
  const id = Number(x?.osm_id), t = String(x?.osm_type || '').charAt(0).toUpperCase()
  if (!Number.isFinite(id) || !['N', 'W', 'R'].includes(t)) return null
  const lat = Number(x.lat), lng = Number(x.lon)
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) return null
  const ring = ringOf(x.geojson)
  let path: LatLng[], outline: FoundPlace['outline'], center: LatLng
  if (ring) {
    center = centerOf(ring)
    // A station mapped as its building only: the round border covers the
    // forecourt where cabs pick up and drop.
    if (kind !== 'airport' && reachM(ring, center) < ROUND_M[kind]) { path = roundArea(center, ROUND_M[kind]); outline = 'round' }
    else { path = fewerCorners(ring); outline = 'map' }
  } else {
    center = { lat, lng }
    path = roundArea(center, ROUND_M[kind]); outline = 'round'
  }
  return {
    osmId: `${t}${id}`, name: String(x.name).replace(/\|/g, '/').trim().slice(0, 60), kind,
    center: { lat: +center.lat.toFixed(6), lng: +center.lng.toFixed(6) }, polygonPath: path, outline, suggested: false,
  }
}

/** Ticks the places most likely to charge cabs: every airport, the main
 *  railway stations (Junction / Cantt / the city's name / the best known);
 *  bus stands and small halts stay unticked for the admin to decide. */
export function markSuggested(places: (FoundPlace & { importance?: number })[], cityName: string): FoundPlace[] {
  const words = String(cityName || '').toLowerCase().split(/[^a-z]+/).filter(w => w.length >= 4)
  const rail = places.filter(p => p.kind === 'railway')
  const top = rail.reduce<(FoundPlace & { importance?: number }) | null>((b, p) => (p.importance ?? 0) > (b?.importance ?? 0) ? p : b, null)
  return places.map(({ importance, ...p }) => ({
    ...p,
    suggested: p.kind === 'airport' || (p.kind === 'railway' && (
      MAIN_STATION.test(p.name) || words.some(w => p.name.toLowerCase().includes(w)) || (top != null && top.osmId === p.osmId && (top.importance ?? 0) > 0)
    )),
  }))
}

// ── Nominatim, politely ─────────────────────────────────────────────────────
let lastCall = 0
let queue: Promise<unknown> = Promise.resolve()
const cache = new Map<string, { at: number; rows: any[] }>()
const DAY_MS = 24 * 3600_000

/** One Nominatim request at a time, at least 1.1 s apart, cached for a day. */
async function nominatim(path: string): Promise<any[]> {
  const hit = cache.get(path)
  if (hit && Date.now() - hit.at < DAY_MS) return hit.rows
  const run = queue.then(async () => {
    const wait = lastCall + 1100 - Date.now()
    if (wait > 0) await new Promise(r => setTimeout(r, wait))
    lastCall = Date.now()
    const r = await fetch(BASE + path, { headers: { 'User-Agent': UA, 'Accept-Language': 'en' }, signal: AbortSignal.timeout(20_000), cache: 'no-store' })
    if (!r.ok) throw new Error(`Map search failed (${r.status})`)
    const rows = await r.json()
    return Array.isArray(rows) ? rows : []
  })
  queue = run.catch(() => {})
  const rows = await run
  cache.set(path, { at: Date.now(), rows })
  if (cache.size > 300) cache.delete(cache.keys().next().value as string)
  return rows
}

export type Box = { s: number; w: number; n: number; e: number }

/** The box around a zone's border, a little wider (an airport just outside town). */
export function boxOf(path: LatLng[], padKm = 3): Box | null {
  const ok = (path || []).filter(p => Number.isFinite(p?.lat) && Number.isFinite(p?.lng))
  if (ok.length < 3) return null
  const dLat = padKm / 111.32
  const s = Math.min(...ok.map(p => p.lat)) - dLat, n = Math.max(...ok.map(p => p.lat)) + dLat
  const dLng = padKm / (111.32 * (Math.cos((((s + n) / 2) * Math.PI) / 180) || 1))
  return { s, n, w: Math.min(...ok.map(p => p.lng)) - dLng, e: Math.max(...ok.map(p => p.lng)) + dLng }
}

const q6 = (v: number) => v.toFixed(5)

const idOf = (x: any) => `${String(x?.osm_type || '').charAt(0).toUpperCase()}${x?.osm_id}`

/** The outlines of [rows] that came without one (ways and relations; a
 *  node is a point), by one lookup of up to 50 ids. */
async function withShapes(rows: any[]): Promise<any[]> {
  const ids = Array.from(new Set(rows.filter(x => !x.geojson && /^[WR]\d+$/.test(idOf(x))).map(idOf))).slice(0, 50)
  if (!ids.length) return rows
  const shapes = await nominatim(`/lookup?format=json&polygon_geojson=1&polygon_threshold=0.00003&osm_ids=${ids.join(',')}`)
  const geo = new Map(shapes.filter(x => x?.geojson).map(x => [idOf(x), x.geojson]))
  return rows.map(x => (x.geojson || !geo.has(idOf(x)) ? x : { ...x, geojson: geo.get(idOf(x)) }))
}

const ORDER: Record<OsmKind, number> = { airport: 0, railway: 1, bus: 2 }

/** Airports, railway stations and bus stands inside [box], with borders:
 *  airports first, then the ticked stations, then the rest. */
export async function placesIn(box: Box, cityName: string, kinds: OsmKind[] = ['airport', 'railway', 'bus']): Promise<FoundPlace[]> {
  const cand: { x: any; kind: OsmKind }[] = []
  for (const kind of kinds) {
    const rows = await nominatim(`/search?format=jsonv2&extratags=1&limit=40&bounded=1`
      + `&viewbox=${q6(box.w)},${q6(box.n)},${q6(box.e)},${q6(box.s)}&q=${encodeURIComponent(QUERIES[kind])}`)
    for (const x of rows) if (kindOf(x, kind) === kind && !cand.some(c => idOf(c.x) === idOf(x))) cand.push({ x, kind })
  }
  const shaped = await withShapes(cand.map(c => c.x))
  const found: (FoundPlace & { importance?: number })[] = []
  cand.forEach((c, i) => {
    const p = placeOf(shaped[i], c.kind)
    if (!p) return
    // Two entries for one station (the station and its building): keep one.
    if (found.some(f => f.kind === c.kind && f.name.toLowerCase() === p.name.toLowerCase() && distanceKm(f.center, p.center) < 1)) return
    found.push({ ...p, importance: Number(c.x.importance) || 0 })
  })
  return markSuggested(found, cityName)
    .map((p, i) => ({ p, i }))
    .sort((a, b) => ORDER[a.p.kind] - ORDER[b.p.kind] || Number(b.p.suggested) - Number(a.p.suggested) || a.i - b.i)
    .map(({ p }) => p)
}

/** Places by name near [near] (the admin's "Find a place" for one area). */
export async function placesNamed(q: string, near: LatLng): Promise<FoundPlace[]> {
  const text = String(q || '').trim().slice(0, 80)
  if (!text) return []
  const d = 0.6   // about 60 km around the map's centre
  const rows = await nominatim(`/search?format=jsonv2&extratags=1&polygon_geojson=1&polygon_threshold=0.00003&limit=10&bounded=1`
    + `&viewbox=${q6(near.lng - d)},${q6(near.lat + d)},${q6(near.lng + d)},${q6(near.lat - d)}&q=${encodeURIComponent(text)}`)
  const ours = rows.map(x => ({ x, kind: (['airport', 'railway', 'bus'] as OsmKind[]).find(k => kindOf(x, k) === k) }))
    .filter((c): c is { x: any; kind: OsmKind } => !!c.kind)
  const shaped = await withShapes(ours.map(c => c.x))
  const out: FoundPlace[] = []
  for (let i = 0; i < ours.length; i++) {
    const p = placeOf(shaped[i], ours[i].kind)
    if (p && !out.some(o => o.osmId === p.osmId)) out.push({ ...p, suggested: true })
  }
  return out
}

export function _clearOsmCache() { cache.clear() }
