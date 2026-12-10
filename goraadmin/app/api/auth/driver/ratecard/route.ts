export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import Zone from '@/models/Zone'
import VehicleType from '@/models/VehicleType'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { hasActiveSubscription, passValidIn, DEFAULT_COMMISSION_PERCENT } from '@/lib/commission'
import { planRules } from '@/lib/driver-gates'

export async function OPTIONS() { return corsOptions() }

// Taxi fares (app/api/fare/estimate): base + max(0, km − BASE_KM) × perKm +
// minutes × perMin, at least minFare. Waiting at a stop (rides/{id}/stop):
// FREE_WAIT_MIN free, then the vehicle type's waitingCharge per minute.
const BASE_KM = 2
const FREE_WAIT_MIN = 5

const n = (v: any) => (Number.isFinite(Number(v)) ? Number(v) : 0)

// GET /api/auth/driver/ratecard → the driver's zone fare cards (per vehicle type)
// { zone, cards: [{ vehicleType, baseFare, perKm, perMin, minFare,
//   (1.5.3+) baseKm, waitingPerMin, freeWaitMin, commissionPercent, isMine,
//   imageUrl, other: { rental[], outstation?, delivery?, hire_driver? } }],
//   myVehicleType, pass: { active, commissionPercent, expiresAt } }
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()

    const driver: any = await Driver.findById(payload.id)
      .select('zoneId zoneName selectedVehicleTypeName vehicleType subscriptionActive subscriptionExpiresAt subscriptionCommissionPercent subscriptionServices subscriptionZoneId').lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    const mine = String(driver.selectedVehicleTypeName || driver.vehicleType || '')

    let cards: any[] = []
    if (driver.zoneId) {
      const zone: any = await Zone.findById(driver.zoneId).lean()
      if (zone?.pricing) {
        const pricing: any[] = zone.pricing.filter((p: any) => p.isActive !== false)
        const vts: any[] = await VehicleType.find().select('name imageUrl waitingCharge').lean()
        const vtBy = new Map<string, any>(vts.map(v => [String(v.name), v]))
        const rentals: any[] = (zone.rentalPackages || []).filter((r: any) => r.isActive !== false)
        cards = pricing
          .filter((p: any) => p.service === 'taxi')
          .map((p: any) => {
            const name = p.vehicleTypeName || 'Vehicle'
            const vt = vtBy.get(name)
            const of = (svc: string) => pricing.find(x => x.service === svc && x.vehicleTypeName === name)
            const out = of('outstation'), del = of('delivery'), hire = of('hire_driver')
            const other: any = {
              rental: rentals.filter(r => r.vehicleTypeName === name).map(r => ({
                hours: n(r.hours), km: n(r.km), price: n(r.basePrice), extraHourRate: n(r.extraHourRate),
                extraKmRate: n(r.extraKmRate), nightCharge: n(r.nightCharge), commissionPercent: n(r.commissionPercent ?? DEFAULT_COMMISSION_PERCENT),
              })),
            }
            if (out) other.outstation = { baseFare: n(out.baseFare), perKm: n(out.perKm), perHour: n(out.outPerHour), minFare: n(out.minFare), nightHaltCharge: n(out.nightHaltCharge), driverAllowance: n(out.driverAllowance), commissionPercent: n(out.commissionPercent ?? DEFAULT_COMMISSION_PERCENT) }
            if (del) other.delivery = { baseFare: n(del.baseFare), perKm: n(del.perKm), perKg: n(del.perKg), minFare: n(del.minFare), commissionPercent: n(del.commissionPercent ?? DEFAULT_COMMISSION_PERCENT) }
            if (hire) other.hire_driver = { perHour: n(hire.perHour), minFare: n(hire.minFare), commissionPercent: n(hire.commissionPercent ?? DEFAULT_COMMISSION_PERCENT) }
            return {
              vehicleType: name,
              baseFare: p.baseFare || 0,
              perKm: p.perKm || 0,
              perMin: p.perMin || 0,
              minFare: p.minFare || 0,
              baseKm: BASE_KM,
              waitingPerMin: n(vt?.waitingCharge ?? 1),
              freeWaitMin: FREE_WAIT_MIN,
              commissionPercent: n(p.commissionPercent ?? DEFAULT_COMMISSION_PERCENT),
              isMine: !!mine && name === mine,
              imageUrl: vt?.imageUrl || '',
              other,
            }
          })
        // The driver's own vehicle first.
        cards.sort((a, b) => Number(b.isMine) - Number(a.isMine))
      }
    }

    // A pass counts only while the admin's Captain Pass mode is ON, and only
    // in the zone it was bought in (these cards are the driver's zone).
    const passOn = hasActiveSubscription(driver) && passValidIn(driver, driver.zoneId) && (await planRules()).captainPass
    return withCors({
      zone: driver.zoneName || '',
      cards,
      myVehicleType: mine,
      // services: the ones the pass's commission applies to ([] = all).
      pass: { active: passOn, commissionPercent: passOn ? n(driver.subscriptionCommissionPercent) : null, expiresAt: passOn ? driver.subscriptionExpiresAt : null,
        services: passOn ? (driver.subscriptionServices || []) : [] },
    })
  } catch (e: any) {
    console.error('[api/auth/driver/ratecard]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
