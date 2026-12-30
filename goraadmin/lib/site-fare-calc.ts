// Fare arithmetic for the website's fare check. It is the SAME arithmetic as
// POST /api/fare/estimate (app/api/fare/estimate/route.ts) — change one, change
// the other; scripts/test-website.js compares the two on the live server.
//
// City rides and parcels: the app measures the straight-line distance between
// pickup and drop (rounded to 0.1 km), counts 3 minutes per km, includes the
// first 2 km in the base fare, applies the minimum fare, then adds toll per km.
// Surge (only when the admin turns it on), airport/station parking and extra
// stops are not part of this estimate — the page says so.
//
// Outstation one-way: road distance; base + km × rate, the one-way return
// charge (% of that), one day's driver allowance, minimum fare, GST, toll per
// km. A row with a per-hour rate needs the drive time from Google, so the
// estimate leaves that vehicle to the app.
import type { VehicleKind } from './site-vehicles'

export type CityRate = {
  name: string
  kind: VehicleKind
  seats: number
  baseFare: number
  perKm: number
  perMin: number
  minFare: number
  /** Parcel only: ₹ per kg (0 for rides). */
  perKg: number
  /** Parcel only: the heaviest parcel this vehicle carries (0 = no own limit). */
  maxKg: number
  tollPerKm: number
}

export type ParcelSize = { label: string; maxKg: number; note: string }

/** What the fare check needs for one city (rentals and hire are shown as tables). */
export type FareCheckCity = { slug: string; name: string; taxi: CityRate[]; delivery: CityRate[]; outstation: OutstationRate[] }

export type FareTab = 'ride' | 'parcel' | 'outstation'

/** The fare-check tabs a city can show. */
export function fareTabsOf(c: FareCheckCity | undefined): FareTab[] {
  if (!c) return []
  const t: FareTab[] = []
  if (c.taxi.length) t.push('ride')
  if (c.delivery.length) t.push('parcel')
  // A row that also charges per hour needs Google's drive time: app only.
  if (c.outstation.some(o => o.perHour <= 0)) t.push('outstation')
  return t
}

/**
 * Cities for a fare check limited to some tabs (and, for rides, some vehicle
 * kinds) — e.g. the bike-taxi page shows only bike ride fares.
 */
export function fareCheckCities(cities: FareCheckCity[], only?: { tabs?: FareTab[]; kinds?: VehicleKind[] }): FareCheckCity[] {
  return cities
    .map(c => ({
      slug: c.slug, name: c.name,
      taxi: !only?.tabs || only.tabs.includes('ride') ? c.taxi.filter(r => !only?.kinds || only.kinds.includes(r.kind)) : [],
      delivery: !only?.tabs || only.tabs.includes('parcel') ? c.delivery : [],
      outstation: !only?.tabs || only.tabs.includes('outstation') ? c.outstation : [],
    }))
    .filter(c => fareTabsOf(c).length > 0)
}

/** The app greys out a parcel vehicle whose own limit is below the parcel's weight. */
export function carriesKg(r: CityRate, kg: number): boolean {
  return !(r.maxKg > 0 && kg > r.maxKg)
}

export type OutstationRate = {
  name: string
  kind: VehicleKind
  seats: number
  baseFare: number
  perKm: number
  perHour: number
  minFare: number
  emptyReturnPercent: number
  driverAllowance: number
  gstPercent: number
  tollPerKm: number
  rtBaseFare: number
  rtPerKm: number
  rtPerHour: number
  rtMinKmPerDay: number
  kmLimitPerDay: number
  extraKmRate: number
  nightHaltCharge: number
}

export const FREE_KM = 2
export const MIN_PER_KM = 3

const round1 = (n: number) => +(+n).toFixed(1)

/** Minutes the app counts for a city trip of `km`. */
export function cityMinutes(km: number): number {
  return Math.round(round1(km) * MIN_PER_KM)
}

/** ₹ the app quotes for a city ride (kg = 0) or a parcel of `kg`, before surge / parking. */
export function cityFare(r: CityRate, km: number, kg = 0): number {
  const distance = round1(km)
  const duration = Math.round(distance * MIN_PER_KM)
  const chargeableKm = Math.max(0, distance - FREE_KM)
  let fare = (r.baseFare || 0) + chargeableKm * (r.perKm || 0) + duration * (r.perMin || 0) + kg * (r.perKg || 0)
  fare = Math.max(fare, r.minFare || 0)
  fare = Math.round(fare)
  if (r.tollPerKm > 0 && distance > 0) fare += Math.round(distance * r.tollPerKm)
  return fare
}

/** ₹ for a one-way outstation trip of `km` road km, or null when the row also charges by the hour. */
export function outstationOneWayFare(r: OutstationRate, km: number): number | null {
  if (r.perHour > 0) return null
  const totalKm = round1(km)
  const subtotal = r.baseFare + Math.round(totalKm * r.perKm)
  let extras = 0
  if (r.emptyReturnPercent > 0) extras += Math.round((subtotal * r.emptyReturnPercent) / 100)
  if (r.driverAllowance > 0) extras += r.driverAllowance
  const preGst = Math.max(Math.round(subtotal + extras), r.minFare)
  const gst = r.gstPercent > 0 ? Math.round((preGst * r.gstPercent) / 100) : 0
  const toll = r.tollPerKm > 0 && totalKm > 0 ? Math.round(totalKm * r.tollPerKm) : 0
  return preGst + gst + toll
}

/** ₹1,234 — whole rupees without decimals, paise with up to 2. */
export function inr(n: number): string {
  return `₹${n.toLocaleString('en-IN', { maximumFractionDigits: 2 })}`
}
