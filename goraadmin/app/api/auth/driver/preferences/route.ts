export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import RidePreference from '@/models/RidePreference'
import { withCors, corsOptions } from '@/lib/cors'
import { warmVehicleTiers, lowerTiersOf, cleanLowerTiers, acceptedLowerTiers } from '@/lib/vehicle-tiers'
import VehicleType from '@/models/VehicleType'
import { ACTIVE_SERVICES } from '@/lib/dispatch'
import { driverTakes } from '@/lib/driver-gates'
import { endGoHome, takesGoHomeRides } from '@/lib/go-home'

export async function OPTIONS() { return corsOptions() }

const ALLOW_FIELD: Record<string, string> = {
  taxi: 'allowTaxi', rental: 'allowRental', outstation: 'allowOutstation', hire_driver: 'allowHireDriver', delivery: 'allowDelivery',
}

/** Whether a vehicle type's services list (admin: taxi, rental, outstation,
 *  delivery — 'parcel' on older rows —, hire_driver) offers `svc`. No type /
 *  no list = not known, so not refused here. */
function vehicleOffers(services: any, svc: string): boolean {
  if (!Array.isArray(services) || services.length === 0) return true
  const list = services.map((x: any) => String(x))
  return list.includes(svc) || (svc === 'delivery' && list.includes('parcel'))
}

// Body: { activeServices? (several of 'taxi' | 'rental' | 'outstation' |
// 'hire_driver' | 'delivery', at least one — app 1.6.5+), activeService? (one,
// app 1.5.3+), acceptsRental? … (older apps), acceptLowerTiers?, lowerTiersAccepted? (batch D13), ridePreferences? }
// Both POST and PATCH supported so CORS allow-method differences don't matter
async function handle(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const body = await req.json()
    await connectDB()
    const driver: any = await Driver.findById(payload.id)
    if (!driver) return withCors({ error: 'Driver not found' }, 404)

    if (Array.isArray(body.activeServices)) {
      // Several services (driver app 1.6.5+): any of the five, at least one.
      // Each must be allowed by the admin and offered for the driver's own
      // vehicle type; a driver-only account takes Hire a Driver only.
      const list = Array.from(new Set(body.activeServices.map((x: any) => String(x)))) as string[]
      if (list.length === 0) {
        return withCors({ error: 'Keep at least one service on', code: 'NO_SERVICE' }, 400)
      }
      const unknown = list.find(s => !(ACTIVE_SERVICES as readonly string[]).includes(s))
      if (unknown) return withCors({ error: 'Unknown service', code: 'INVALID_SERVICE' }, 400)
      if (driver.driverOnly && list.some(s => s !== 'hire_driver')) {
        return withCors({ error: 'Your account is for Hire a Driver rides only', code: 'DRIVER_ONLY' }, 400)
      }
      const barred = list.find(s => driver[ALLOW_FIELD[s]] === false)
      if (barred) {
        return withCors({ error: 'This service is not enabled for your account', code: 'SERVICE_NOT_ALLOWED', service: barred }, 403)
      }
      if (!driver.driverOnly) {
        const vt: any = driver.selectedVehicleTypeName
          ? await VehicleType.findOne({ name: driver.selectedVehicleTypeName }).select('services').lean()
          : null
        const notForVehicle = list.find(s => !vehicleOffers(vt?.services, s))
        if (notForVehicle) {
          return withCors({ error: 'Your vehicle type does not take this service', code: 'SERVICE_NOT_FOR_VEHICLE', service: notForVehicle }, 400)
        }
      }
      // One service keeps the single-choice field (every check that reads it
      // agrees); several use the accepts* switches, taxi's included.
      driver.activeService = list.length === 1 ? list[0] : undefined
      driver.acceptsTaxi = list.includes('taxi')
      driver.acceptsOutstation = list.includes('outstation')
      driver.acceptsRental = list.includes('rental')
      driver.acceptsHireDriver = list.includes('hire_driver')
      driver.acceptsDelivery = list.includes('delivery')
    } else if (body.activeService !== undefined && body.activeService !== null) {
      // Single choice (driver app 1.5.3+): exactly ONE service — taxi or one
      // of the four opt-ins. It must be allowed by the admin and offered for
      // the driver's own vehicle type; the other opt-ins are switched off so
      // every check that reads accepts* agrees with it.
      const svc = String(body.activeService)
      if (!(ACTIVE_SERVICES as readonly string[]).includes(svc)) {
        return withCors({ error: 'Unknown service', code: 'INVALID_SERVICE' }, 400)
      }
      if (driver.driverOnly && svc !== 'hire_driver') {
        return withCors({ error: 'Your account is for Hire a Driver rides only', code: 'DRIVER_ONLY' }, 400)
      }
      if (driver[ALLOW_FIELD[svc]] === false) {
        return withCors({ error: 'This service is not enabled for your account', code: 'SERVICE_NOT_ALLOWED' }, 403)
      }
      const vt: any = driver.selectedVehicleTypeName
        ? await VehicleType.findOne({ name: driver.selectedVehicleTypeName }).select('services').lean()
        : null
      if (!driver.driverOnly && !vehicleOffers(vt?.services, svc)) {
        return withCors({ error: 'Your vehicle type does not take this service', code: 'SERVICE_NOT_FOR_VEHICLE' }, 400)
      }
      driver.activeService = svc
      driver.acceptsTaxi = svc === 'taxi'
      driver.acceptsOutstation = svc === 'outstation'
      driver.acceptsRental = svc === 'rental'
      driver.acceptsHireDriver = svc === 'hire_driver'
      driver.acceptsDelivery = svc === 'delivery'
    } else {
      // A driver can only enable a service the admin has allowed
      const legacy = ['acceptsOutstation', 'acceptsRental', 'acceptsHireDriver', 'acceptsDelivery'].some(k => typeof body[k] === 'boolean')
      if (typeof body.acceptsOutstation === 'boolean') driver.acceptsOutstation = body.acceptsOutstation && driver.allowOutstation !== false
      if (typeof body.acceptsRental === 'boolean') driver.acceptsRental = body.acceptsRental && driver.allowRental !== false
      if (typeof body.acceptsHireDriver === 'boolean') driver.acceptsHireDriver = body.acceptsHireDriver && driver.allowHireDriver !== false
      if (typeof body.acceptsDelivery === 'boolean') driver.acceptsDelivery = body.acceptsDelivery && driver.allowDelivery !== false
      // An app from before single choice switched services on / off the old
      // way: back to the older rule (taxi + every opted-in service).
      // Such an app has no taxi switch, so taxi is on again.
      if (legacy) { driver.activeService = undefined; driver.acceptsTaxi = undefined }
    }
    // A higher tier (Prime SUV) may also take lower-tier rides of its category
    // (Cab, Prime Sedan). Only meaningful when such tiers exist.
    await warmVehicleTiers()
    const lower = lowerTiersOf(driver.selectedVehicleTypeName)
    if (typeof body.acceptLowerTiers === 'boolean') driver.acceptLowerTiers = body.acceptLowerTiers && lower.length > 0
    // Batch D13: per tier (app 1.7.2+) — the list wins over the old switch.
    const picked = cleanLowerTiers(driver.selectedVehicleTypeName, body.lowerTiersAccepted)
    if (picked) {
      driver.lowerTiersAccepted = picked
      driver.acceptLowerTiers = picked.length > 0
    }
    // Admin-defined ride preferences (pet friendly …): only active keys stick.
    if (Array.isArray(body.ridePreferences)) {
      const keys = body.ridePreferences.map((k: any) => String(k)).slice(0, 20)
      const ok: any[] = await RidePreference.find({ key: { $in: keys }, isActive: true }).select('key').lean()
      driver.ridePreferences = ok.map(r => r.key)
    }
    await driver.save()
    // Go Home matches taxi / parcel rides only: switched to services it can
    // never match (only Rental / Outstation / Hire), the mode ends now —
    // otherwise it held back every ride the driver takes (lib/go-home).
    let goHomeEnded = false
    if (driver.goHome?.active && !takesGoHomeRides(driver)) {
      goHomeEnded = await endGoHome(driver._id, 'service', new Date(), driver.goHome.startedAt).catch(() => false)
    }

    return withCors({ success: true, ...(goHomeEnded ? { goHomeEnded: true } : {}), preferences: {
      acceptsOutstation: driver.acceptsOutstation ?? false,
      acceptsRental: driver.acceptsRental ?? false,
      acceptsHireDriver: driver.acceptsHireDriver ?? false,
      acceptsDelivery: driver.acceptsDelivery ?? false,
      activeService: driver.activeService || null,
      // Every service the driver now takes (taxi included when on).
      acceptsTaxi: driver.acceptsTaxi !== false,
      activeServices: driverTakes(driver),
      ridePreferences: driver.ridePreferences || [],
      acceptLowerTiers: driver.acceptLowerTiers === true,
      lowerTiers: lower,
      lowerTiersAccepted: acceptedLowerTiers(driver),
    } })
  } catch (e: any) {
    console.error('[api/auth/driver/preferences]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

export const POST = handle
export const PATCH = handle
