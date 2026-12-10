import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { requireAdmin } from '@/lib/auth'
import { guardZoneAdmin } from '@/lib/zone-admin'

// ─────────────────────────────────────────────────────────────────────────────
// Zone data access.
//
// Zone documents carry money settings (pricing rows with commission %, rental
// packages). GET /api/zones, /api/zones/{id}, …/pricing and …/rental-packages
// used to answer anyone. Now:
//   • a super admin reads every zone in full;
//   • a zone admin (or their staff) reads only their own zones;
//   • anyone else gets PUBLIC_ZONE_FIELDS of the zone list only — the driver
//     app's registration (all versions) picks its city from GET /api/zones and
//     reads just _id / name / city. No money field is in it.
// ─────────────────────────────────────────────────────────────────────────────

export const PUBLIC_ZONE_FIELDS = '_id name city type isActive'

export type ZoneReader = { admin: true } | { admin: false; zoneIds: string[] }

export async function zoneReader(req: NextRequest): Promise<ZoneReader | null> {
  if (await requireAdmin(req)) return { admin: true }
  const g = await guardZoneAdmin(req)
  if ('denied' in g) return null
  return { admin: false, zoneIds: g.zoneIds }
}

/** May this reader see zone [id]? */
export function canReadZone(r: ZoneReader | null, id: string): boolean {
  if (!r) return false
  return r.admin || r.zoneIds.includes(String(id))
}

// Fields an admin may set on a zone through POST /api/zones and PUT
// /api/zones/{id}. Pricing and rental packages are NOT here: they change only
// through …/pricing and …/rental-packages (password, validation, version check).
const NUM_FIELDS = ['peakZoneRadius', 'peakZoneDuration', 'peakZoneRideCount', 'distancePricePercentage', 'maximumDistance', 'maximumOutstationDistance'] as const
const ZONE_TYPES = ['city', 'airport', 'outskirts', 'industrial', 'ithub']

/** Cleans a zone create / edit body to the allowed fields, or an error. */
export function cleanZoneBody(b: any): { fields: Record<string, any> } | { error: string } {
  if (!b || typeof b !== 'object' || Array.isArray(b)) return { error: 'Invalid zone' }
  const f: Record<string, any> = {}
  for (const k of ['name', 'city', 'supportPhone']) {
    if (b[k] === undefined) continue
    if (typeof b[k] !== 'string') return { error: `${k} must be text` }
    f[k] = b[k].trim().slice(0, 120)
  }
  if ('name' in f && !f.name) return { error: 'Zone name is required' }
  if (b.type !== undefined) {
    if (!ZONE_TYPES.includes(b.type)) return { error: 'Invalid zone type' }
    f.type = b.type
  }
  if (b.isActive !== undefined) {
    if (typeof b.isActive !== 'boolean') return { error: 'isActive must be true or false' }
    f.isActive = b.isActive
  }
  if (b.polygonPath !== undefined) {
    if (!Array.isArray(b.polygonPath) || b.polygonPath.length > 2000) return { error: 'Invalid boundary' }
    const path = b.polygonPath.map((p: any) => ({ lat: Number(p?.lat), lng: Number(p?.lng) }))
    if (path.some((p: any) => !Number.isFinite(p.lat) || !Number.isFinite(p.lng) || Math.abs(p.lat) > 90 || Math.abs(p.lng) > 180)) {
      return { error: 'Invalid boundary point' }
    }
    f.polygonPath = path
  }
  for (const k of ['centerLat', 'centerLng'] as const) {
    if (b[k] === undefined) continue
    const n = Number(b[k])
    if (!Number.isFinite(n) || Math.abs(n) > (k === 'centerLat' ? 90 : 180)) return { error: `Invalid ${k}` }
    f[k] = n
  }
  for (const k of NUM_FIELDS) {
    if (b[k] === undefined) continue
    const n = Number(b[k])
    if (!Number.isFinite(n) || n < 0 || n > 1_000_000) return { error: `${k} must be a number from 0` }
    f[k] = n
  }
  return { fields: f }
}

export const isZoneId = (id: string) => mongoose.isValidObjectId(id)
