// Fares for the public website, per city — read from the same admin data the
// apps are quoted from (Zones → Pricing, Zones → Rental packages, Vehicles →
// Types, Admin → Services). Each rate is picked exactly as POST
// /api/fare/estimate and lib/rental-pricing pick it, so the website never
// shows a rate the app would not charge. Commission and other internal fields
// never leave this file.
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import VehicleType from '@/models/VehicleType'
import AppConfig from '@/models/AppConfig'
import { faresPolicy } from '@/lib/fares-policy'
import { isServiceOff } from '@/lib/service-switch'
import { tollRateOf } from '@/lib/toll'
import { quoteRental } from '@/lib/rental-pricing'
import { parcelSizesOf } from '@/lib/parcel-sizes'
import { parcelMaxKgOf } from '@/lib/vehicle-tiers'
import { vehicleKind, type VehicleKind } from '@/lib/site-vehicles'
import type { CityRate, OutstationRate, ParcelSize } from '@/lib/site-fare-calc'

/** Zones / vehicle types the live probes create for a few seconds. */
const TEST_NAME = /\b(probe|test|qa|demo|sea|dummy|sample)\b/i

export type RentalRate = {
  name: string
  kind: VehicleKind
  hours: number
  km: number
  fare: number
  extraHourRate: number
  extraKmRate: number
  /** Added when the rental touches 10 pm – 6 am (0 = never). */
  nightCharge: number
}

export type HireRate = {
  name: string
  kind: VehicleKind
  baseFare: number
  perHour: number
  /** One-way only: the driver's way back. */
  returnCharge: number
  minFare: number
  rtBaseFare: number
  rtPerHour: number
  nightCharge: number
  overtimePerHour: number
  foodPerDay: number
  overnightCharge: number
}

export type CityFares = {
  slug: string
  name: string
  taxi: CityRate[]
  delivery: CityRate[]
  rental: RentalRate[]
  outstation: OutstationRate[]
  hire: HireRate[]
}

export type SiteFares = {
  cities: CityFares[]
  /** The parcel sizes the rider app offers (Admin → App config), lightest first. */
  parcelSizes: ParcelSize[]
  /** Zones → Surge is switched on: busy-time multipliers can apply to rides and parcels. */
  surge: boolean
}

export function citySlug(name: string): string {
  return name.toLowerCase().normalize('NFKD').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '')
}

const num = (v: any) => (Number.isFinite(Number(v)) ? Number(v) : 0)
const pos = (v: any) => (num(v) > 0 ? num(v) : 0)

// A daytime start (12:00 IST) so a package's price is shown without its night extra.
const NOON_IST = new Date('2026-01-01T06:30:00Z')

export async function loadSiteFares(): Promise<SiteFares> {
  try {
    await connectDB()
    const [zones, types, policy, off, appCfg]: [any[], any[], any, Record<string, boolean>, any] = await Promise.all([
      Zone.find({ isActive: true }).sort({ name: 1 }).lean(),
      VehicleType.find({}).select('name capacity category isActive sortOrder services baseFare perKm minFare parcelMaxKg').lean(),
      faresPolicy(),
      (async () => {
        const keys = ['taxi', 'delivery', 'rental', 'outstation', 'hire_driver']
        const flags = await Promise.all(keys.map(k => isServiceOff(k)))
        return Object.fromEntries(keys.map((k, i) => [k, flags[i]]))
      })(),
      AppConfig.findOne({ app: 'user' }).select('parcel').lean(),
    ])

    const byName = new Map<string, any>(types.map(t => [String(t.name), t]))
    // Display order: the admin's vehicle order (as on the rider app's list).
    const order = new Map<string, number>(
      [...types].sort((a, b) => num(a.sortOrder) - num(b.sortOrder) || num(a.capacity) - num(b.capacity))
        .map((t, i) => [String(t.name), i]))
    const rank = (name: string) => order.get(name) ?? 999
    const kindOf = (name: string) => vehicleKind(name, String(byName.get(name)?.category || ''))
    const seatsOf = (name: string) => num(byName.get(name)?.capacity)
    // The estimate reads a parcel limit from active vehicle types only.
    const maxKgOf = (name: string) => byName.get(name)?.isActive ? parcelMaxKgOf(byName.get(name)?.parcelMaxKg) : 0
    const usable = (name: any) => typeof name === 'string' && name.trim() !== '' && !TEST_NAME.test(name)

    const cities: CityFares[] = []
    const seen = new Set<string>()
    for (const z of zones) {
      const name = String(z.city || z.name || '').trim()
      if (!name || TEST_NAME.test(name)) continue
      const slug = citySlug(name)
      if (!slug || seen.has(slug)) continue

      const rows = (service: string) => (z.pricing || [])
        // An inactive row is kept only for its rates: the app does not offer it.
        .filter((p: any) => p.service === service && p.isActive !== false && usable(p.vehicleTypeName))
        .sort((a: any, b: any) => rank(a.vehicleTypeName) - rank(b.vehicleTypeName))

      const city = (service: 'taxi' | 'delivery'): CityRate[] => off[service] ? [] : rows(service).map((p: any) => ({
        name: p.vehicleTypeName,
        kind: kindOf(p.vehicleTypeName),
        seats: seatsOf(p.vehicleTypeName),
        baseFare: num(p.baseFare),
        perKm: num(p.perKm),
        perMin: num(p.perMin),
        minFare: num(p.minFare),
        perKg: service === 'delivery' ? num(p.perKg) : 0,
        maxKg: service === 'delivery' ? maxKgOf(p.vehicleTypeName) : 0,
        tollPerKm: tollRateOf(p, service),
      }))

      // Rentals: every active package, priced by lib/rental-pricing exactly as
      // a booking of that many hours would be.
      const rental: RentalRate[] = []
      if (!off.rental) {
        const pkgs = (z.rentalPackages || [])
          .filter((p: any) => p.isActive !== false && usable(p.vehicleTypeName) && pos(p.hours) > 0)
          .sort((a: any, b: any) => rank(a.vehicleTypeName) - rank(b.vehicleTypeName) || num(a.hours) - num(b.hours))
        const done = new Set<string>()
        for (const p of pkgs) {
          const q = quoteRental({ zone: z, vehicleType: p.vehicleTypeName, hours: num(p.hours), startAt: NOON_IST })
          if (!q || q.fare <= 0) continue
          const key = `${q.vehicleTypeName}|${q.hours}`
          if (done.has(key)) continue
          done.add(key)
          rental.push({
            name: q.vehicleTypeName, kind: kindOf(q.vehicleTypeName), hours: q.hours, km: q.km, fare: q.fare,
            extraHourRate: q.extraHourRate, extraKmRate: q.extraKmRate, nightCharge: pos(p.nightCharge),
          })
        }
      }

      // Outstation: every active vehicle type offering it; the zone's row when
      // there is one, else the vehicle type's own rates (as the estimate does).
      const outstation: OutstationRate[] = []
      if (!off.outstation) {
        const rowsOut = new Map<string, any>(rows('outstation').map((p: any) => [p.vehicleTypeName, p]))
        const vts = types
          .filter(t => t.isActive && Array.isArray(t.services) && t.services.includes('outstation') && usable(t.name))
          .sort((a, b) => num(a.sortOrder) - num(b.sortOrder) || String(a.name).localeCompare(String(b.name)))
        for (const v of vts) {
          const p = rowsOut.get(String(v.name))
          const baseFare = num(p?.baseFare ?? v.baseFare ?? 0)
          const perKm = num(p?.perKm ?? v.perKm ?? 0)
          const perHour = num(p?.outPerHour ?? 0)
          if (baseFare <= 0 && perKm <= 0) continue
          outstation.push({
            name: String(v.name), kind: kindOf(String(v.name)), seats: num(v.capacity),
            baseFare, perKm, perHour,
            minFare: num(p?.minFare ?? v.minFare ?? 0),
            emptyReturnPercent: num(p?.emptyReturnPercent ?? 0),
            driverAllowance: num(p?.driverAllowance ?? 0),
            gstPercent: num(p?.gstPercent ?? 0),
            tollPerKm: p ? tollRateOf(p, 'outstation') : 0,
            // Round-trip rates fall back to one-way rates when left 0 (as the estimate does).
            rtBaseFare: pos(p?.rtBaseFare) || baseFare,
            rtPerKm: pos(p?.rtPerKm) || perKm,
            rtPerHour: pos(p?.rtPerHour) || perHour,
            rtMinKmPerDay: Math.max(0, Math.round(num(p?.rtMinKmPerDay))),
            kmLimitPerDay: num(p?.kmLimitPerDay ?? 0),
            extraKmRate: num(p?.extraKmRate ?? 0),
            nightHaltCharge: num(p?.nightHaltCharge ?? 0),
          })
        }
      }

      const hire: HireRate[] = off.hire_driver ? [] : rows('hire_driver').map((p: any) => ({
        name: p.vehicleTypeName, kind: kindOf(p.vehicleTypeName),
        baseFare: pos(p.baseFare), perHour: pos(p.perHour), returnCharge: num(p.hireReturnCharge), minFare: num(p.minFare),
        rtBaseFare: pos(p.rtBaseFare) || pos(p.baseFare), rtPerHour: pos(p.rtPerHour) || pos(p.perHour),
        nightCharge: num(p.hireNightCharge), overtimePerHour: pos(p.hireOvertimePerHour) || pos(p.perHour),
        foodPerDay: num(p.hireFoodPerDay), overnightCharge: num(p.hireOvernightCharge),
      })).filter((h: HireRate) => h.perHour > 0)

      const c: CityFares = { slug, name, taxi: city('taxi'), delivery: city('delivery'), rental, outstation, hire }
      if (c.taxi.length + c.delivery.length + c.rental.length + c.outstation.length + c.hire.length === 0) continue
      seen.add(slug)
      cities.push(c)
    }
    cities.sort((a, b) => a.name.localeCompare(b.name))
    const parcelSizes = parcelSizesOf(appCfg?.parcel).map(x => ({ label: x.label, maxKg: x.maxKg, note: x.note || '' }))
    return { cities, parcelSizes, surge: policy?.surgeEnabled === true }
  } catch {
    return { cities: [], parcelSizes: [], surge: false }
  }
}
