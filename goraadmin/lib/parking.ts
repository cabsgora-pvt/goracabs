// ─────────────────────────────────────────────────────────────────────────────
// Airport / railway station parking (admin: Zones → Airport & station parking).
//
// The admin draws the area of an airport or station and sets a pickup fee and
// a drop fee. When a taxi, parcel or outstation booking starts (pickup) or ends
// (drop) inside an area, the fare estimate adds that fee to the price the rider
// sees, signs it in the quote, and the booking keeps it apart from the fare as
// `ride.parkingCharge` (with `ride.parkingLines`, which place and which side):
//   • no commission and no coupon on it — the driver pays the parking, so the
//     driver gets all of it (lib/settlement figuresFor, as toll per km);
//   • it is on the rider's bill as "Parking charges" and in what they pay;
//   • no GST on it (outstation GST is on the fare only).
// Pickup and drop in the same area: charged once (the higher of the two fees).
// Rental and hire-a-driver never get one (no signed quote / the rider's car).
//
// Default rates: an area with `useDefaultFees` (all the areas found on the map,
// lib/osm-places, and new ones unless the admin sets their own) takes its fees
// from the admin's rates per kind (Settings.parking.defaults; DEFAULT_FEES
// until the admin changes them). An area with its own fees keeps them.
// ─────────────────────────────────────────────────────────────────────────────
import ParkingSpot from '@/models/ParkingSpot'
import Settings from '@/models/Settings'
import { pointInPolygon } from '@/lib/geo'

export const PARKING_SERVICES = ['taxi', 'delivery', 'outstation'] as const
export const PARKING_KINDS = ['airport', 'railway', 'bus', 'other'] as const
export const MAX_PARKING_FEE = 1000

export type ParkingLine = { name: string; side: 'pickup' | 'drop'; fee: number }
export type Parking = { amount: number; lines: ParkingLine[] }
type Spot = { id: string; name: string; kind?: string; path: { lat: number; lng: number }[]; pickupFee: number; dropFee: number; vehicleTypes: string[] }
export type Fees = { pickupFee: number; dropFee: number }
export type ParkingDefaults = Record<(typeof PARKING_KINDS)[number], Fees>

/** The rates until the admin sets their own (₹, editable in admin). Indian
 *  airports charge a cab about ₹100–200 to pick up and ₹0–50 to drop; city
 *  railway stations ₹30–60 to pick up; drops are mostly free. */
export const DEFAULT_FEES: ParkingDefaults = {
  airport: { pickupFee: 100, dropFee: 50 },
  railway: { pickupFee: 30, dropFee: 0 },
  bus: { pickupFee: 20, dropFee: 0 },
  other: { pickupFee: 0, dropFee: 0 },
}

const NONE: Parking = { amount: 0, lines: [] }

/** A fee as stored: whole rupees, 0–MAX_PARKING_FEE; anything else 0. */
export function feeOf(v: unknown): number {
  const n = Number(v)
  return Number.isFinite(n) && n > 0 ? Math.min(MAX_PARKING_FEE, Math.round(n)) : 0
}

/** Default rates from what the admin sends / what is stored; a kind or fee
 *  missing or bad keeps DEFAULT_FEES. { error } when a fee is out of range. */
export function cleanDefaults(b: any, strict = false): { value: ParkingDefaults } | { error: string } {
  const out = {} as ParkingDefaults
  for (const k of PARKING_KINDS) {
    const row = b && typeof b === 'object' ? b[k] : null
    const fees = {} as Fees
    for (const f of ['pickupFee', 'dropFee'] as const) {
      const raw = row && typeof row === 'object' ? row[f] : undefined
      const n = raw === '' || raw == null ? NaN : Number(raw)
      if (strict && (!Number.isFinite(n) || n < 0 || n > MAX_PARKING_FEE)) return { error: `Fees must be from ₹0 to ₹${MAX_PARKING_FEE}` }
      fees[f] = Number.isFinite(n) && n >= 0 && n <= MAX_PARKING_FEE ? Math.round(n) : DEFAULT_FEES[k][f]
    }
    out[k] = fees
  }
  return { value: out }
}

/** The admin's default rates per kind (DEFAULT_FEES where unset). */
export async function parkingDefaults(): Promise<ParkingDefaults> {
  const s: any = await Settings.findOne({ key: 'global' }).select('parking').lean().catch(() => null)
  return (cleanDefaults(s?.parking?.defaults) as { value: ParkingDefaults }).value
}

/** What an area charges: its own fees, or the default rates for its kind. */
export function feesOf(r: { kind?: string; pickupFee?: unknown; dropFee?: unknown; useDefaultFees?: boolean }, d: ParkingDefaults): Fees {
  if (r.useDefaultFees) {
    const k = ((PARKING_KINDS as readonly string[]).includes(String(r.kind)) ? r.kind : 'other') as keyof ParkingDefaults
    return { pickupFee: d[k].pickupFee, dropFee: d[k].dropFee }
  }
  return { pickupFee: feeOf(r.pickupFee), dropFee: feeOf(r.dropFee) }
}

/** Validates what the admin sends for a spot. */
export function cleanSpot(b: any): { value: any } | { error: string } {
  if (!b || typeof b !== 'object') return { error: 'Invalid parking area' }
  // No '|' (it separates the lines in the signed quote, parkingKey).
  const name = String(b.name || '').replace(/\|/g, '/').trim().slice(0, 60)
  if (!name) return { error: 'Name is required' }
  const kind = (PARKING_KINDS as readonly string[]).includes(b.kind) ? b.kind : 'other'
  const path = Array.isArray(b.polygonPath)
    ? b.polygonPath.map((p: any) => ({ lat: Number(p?.lat), lng: Number(p?.lng) }))
        .filter((p: any) => Number.isFinite(p.lat) && Number.isFinite(p.lng) && Math.abs(p.lat) <= 90 && Math.abs(p.lng) <= 180)
    : []
  if (path.length < 3) return { error: 'Draw the area on the map (at least 3 points)' }
  if (path.length > 200) return { error: 'The area has too many points' }
  for (const k of ['pickupFee', 'dropFee']) {
    const n = b[k] === '' || b[k] == null ? 0 : Number(b[k])
    if (!Number.isFinite(n) || n < 0 || n > MAX_PARKING_FEE) return { error: `Fees must be from ₹0 to ₹${MAX_PARKING_FEE}` }
  }
  const pickupFee = feeOf(b.pickupFee), dropFee = feeOf(b.dropFee)
  const vehicleTypes = Array.isArray(b.vehicleTypes)
    ? Array.from(new Set(b.vehicleTypes.map((v: any) => String(v).trim()).filter(Boolean))).slice(0, 30) : []
  return { value: { name, kind, polygonPath: path, pickupFee, dropFee, useDefaultFees: b.useDefaultFees === true, vehicleTypes, isActive: b.isActive !== false } }
}

let cache: { at: number; spots: Spot[] } | null = null
const TTL_MS = 30_000

async function activeSpots(): Promise<Spot[]> {
  if (cache && Date.now() - cache.at < TTL_MS) return cache.spots
  const [rows, d]: [any[], ParkingDefaults] = await Promise.all([
    ParkingSpot.find({ isActive: true }).lean().catch(() => []) as Promise<any[]>,
    parkingDefaults(),
  ])
  const spots = rows
    .filter(r => Array.isArray(r.polygonPath) && r.polygonPath.length >= 3)
    .map(r => ({
      id: String(r._id), name: String(r.name || 'Parking'), kind: String(r.kind || 'other'), path: r.polygonPath,
      ...feesOf(r, d),
      vehicleTypes: Array.isArray(r.vehicleTypes) ? r.vehicleTypes.map(String) : [],
    }))
  cache = { at: Date.now(), spots }
  return spots
}

export function _clearParkingCache() { cache = null }
export function _setParkingForTest(spots: Spot[] | null) { cache = spots ? { at: Date.now(), spots } : null }

/** The area a point is in, for this vehicle type (first match). */
function spotAt(spots: Spot[], lat: unknown, lng: unknown, vehicleType: string): Spot | null {
  const la = Number(lat), ln = Number(lng)
  if (!Number.isFinite(la) || !Number.isFinite(ln)) return null
  for (const s of spots) {
    if (s.vehicleTypes.length && !s.vehicleTypes.includes(vehicleType)) continue
    if (pointInPolygon({ lat: la, lng: ln }, s.path)) return s
  }
  return null
}

/** Parking for a trip from [pickup] to [drop] (drop may be missing) in [vehicleType]. */
export function parkingFrom(spots: Spot[], service: string, vehicleType: string,
  pickup: { lat: unknown; lng: unknown }, drop?: { lat: unknown; lng: unknown } | null): Parking {
  if (!(PARKING_SERVICES as readonly string[]).includes(service)) return NONE
  const vt = String(vehicleType || '')
  const a = spotAt(spots, pickup?.lat, pickup?.lng, vt)
  const b = drop ? spotAt(spots, drop.lat, drop.lng, vt) : null
  const lines: ParkingLine[] = []
  if (a && b && a.id === b.id) {
    // Inside one area from start to end: once, the higher fee.
    const pick = a.pickupFee >= a.dropFee
    const fee = pick ? a.pickupFee : a.dropFee
    if (fee > 0) lines.push({ name: a.name, side: pick ? 'pickup' : 'drop', fee })
  } else {
    if (a && a.pickupFee > 0) lines.push({ name: a.name, side: 'pickup', fee: a.pickupFee })
    if (b && b.dropFee > 0) lines.push({ name: b.name, side: 'drop', fee: b.dropFee })
  }
  return { amount: lines.reduce((s, l) => s + l.fee, 0), lines }
}

export type ParkingArea = { name: string; kind: string; side: 'pickup' | 'drop' | 'both'; path: { lat: number; lng: number }[] }

/** The areas this trip starts or ends in, for the rider's map (the border
 *  around the airport / station, as other ride apps show it). Every vehicle
 *  type: the fee itself is on each vehicle's price. */
export function parkingAreasFrom(spots: Spot[], service: string,
  pickup: { lat: unknown; lng: unknown }, drop?: { lat: unknown; lng: unknown } | null): ParkingArea[] {
  if (!(PARKING_SERVICES as readonly string[]).includes(service)) return []
  const at = (p?: { lat: unknown; lng: unknown } | null) => {
    const la = Number(p?.lat), ln = Number(p?.lng)
    if (!p || !Number.isFinite(la) || !Number.isFinite(ln)) return null
    return spots.find(s => pointInPolygon({ lat: la, lng: ln }, s.path)) || null
  }
  const a = at(pickup), b = at(drop)
  const out: ParkingArea[] = []
  const add = (s: Spot, side: ParkingArea['side']) => out.push({
    name: s.name, kind: s.kind || 'other', side,
    path: s.path.map(p => ({ lat: +Number(p.lat).toFixed(6), lng: +Number(p.lng).toFixed(6) })),
  })
  if (a && b && a.id === b.id) add(a, 'both')
  else { if (a) add(a, 'pickup'); if (b) add(b, 'drop') }
  return out
}

/** [parkingFrom] with the admin's active areas. */
export async function parkingFor(service: string, vehicleType: string,
  pickup: { lat: unknown; lng: unknown }, drop?: { lat: unknown; lng: unknown } | null): Promise<Parking> {
  if (!(PARKING_SERVICES as readonly string[]).includes(service)) return NONE
  return parkingFrom(await activeSpots(), service, vehicleType, pickup, drop)
}

/** Loads the areas once for an estimate that prices many vehicle types. */
export async function parkingSpotsNow(): Promise<Spot[]> { return activeSpots() }

/** Signed-quote form of the lines ("pickup:Jodhpur Airport:50|drop:…"). */
export function parkingKey(lines: ParkingLine[]): string {
  return lines.map(l => `${l.side}:${l.name}:${l.fee}`).join('|')
}

/** Lines back from the signed key (booking). Bad parts dropped. */
export function linesFromKey(key: unknown): ParkingLine[] {
  if (typeof key !== 'string' || !key) return []
  const out: ParkingLine[] = []
  for (const part of key.split('|')) {
    const i = part.indexOf(':'), j = part.lastIndexOf(':')
    if (i < 0 || j <= i) continue
    const side = part.slice(0, i), name = part.slice(i + 1, j), fee = feeOf(part.slice(j + 1))
    if ((side === 'pickup' || side === 'drop') && name && fee > 0) out.push({ name, side, fee })
  }
  return out
}
