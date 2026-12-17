export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cachedGlobalSettings, activeServiceAllows } from '@/lib/dispatch'
import { distanceKm } from '@/lib/geo'
import {
  GO_HOME, goHomeConfigFrom, goHomeView, settleGoHome, startGoHome, endGoHome, validPoint,
} from '@/lib/go-home'

export async function OPTIONS() { return corsOptions() }

// Go Home / destination mode (lib/go-home), the driver's own switch.
//
//   GET    → the mode: { enabled, usesPerDay, usesToday, usesLeft, maxHours,
//            arriveKm, services, active, destination {lat,lng,address} | null,
//            startedAt, expiresAt, lastEnd {reason, at} | null, home | null }
//   POST   { lat, lng, address, saveAsHome? } or { useHome: true } → turn it
//            on (online only; counts one of today's uses) → the mode
//   DELETE → turn it off → the mode
//   PUT    { home: { lat, lng, address } | null } → save / clear the saved Home
//
// Refusals carry a stable `code`: GO_HOME_OFF (admin turned it off),
// OFFLINE, NOT_APPROVED, GO_HOME_SERVICE (takes neither taxi nor parcel
// rides), GO_HOME_ACTIVE, GO_HOME_LIMIT (today's uses spent), GO_HOME_NEAR
// (already within arriveKm), NO_HOME, BAD_PLACE.

const FIELDS = 'status isOnline driverOnly activeService acceptsTaxi acceptsDelivery allowTaxi allowDelivery currentLat currentLng goHome goHomeUses goHomePlace'

async function context(req: NextRequest) {
  const act = await requireActiveDriver(req)
  if (!act.ok) return { res: withCors({ error: act.error, code: act.code }, act.status) }
  await connectDB()
  const driver: any = await Driver.findById(act.id).select(FIELDS).lean()
  if (!driver) return { res: withCors({ error: 'Driver not found' }, 404) }
  const cfg = goHomeConfigFrom(await cachedGlobalSettings())
  const now = new Date()
  // A mode that is over is ended here, so the app is told how it ended.
  await settleGoHome(driver, cfg, now).catch(() => null)
  return { driver, cfg, now }
}

/** A place from the app: valid point, address trimmed (a pin may have none). */
function placeOf(b: any): { lat: number; lng: number; address: string } | null {
  if (!b || typeof b !== 'object' || !validPoint(b.lat, b.lng)) return null
  const address = (typeof b.address === 'string' ? b.address.trim() : '').slice(0, GO_HOME.ADDRESS_MAX)
  return { lat: Number(b.lat), lng: Number(b.lng), address: address || 'Pinned location' }
}

/** Whether the driver takes taxi or parcel rides now (the only ones Go Home matches). */
function takesGoHomeRides(d: any): boolean {
  if (d.driverOnly) return false
  const taxi = d.allowTaxi !== false && d.acceptsTaxi !== false && activeServiceAllows(d, 'taxi')
  const parcel = d.allowDelivery !== false && d.acceptsDelivery === true && activeServiceAllows(d, 'delivery')
  return taxi || parcel
}

export async function GET(req: NextRequest) {
  try {
    const c = await context(req)
    if ('res' in c) return c.res
    return withCors(goHomeView(c.driver, c.cfg, c.now))
  } catch (e: any) {
    console.error('[api/auth/driver/go-home GET]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}

export async function POST(req: NextRequest) {
  try {
    const c = await context(req)
    if ('res' in c) return c.res
    const { driver, cfg, now } = c
    const body: any = await req.json().catch(() => ({}))
    if (!cfg.enabled) return withCors({ error: 'Go Home is not available right now', code: 'GO_HOME_OFF' }, 403)
    if (driver.status !== 'approved') return withCors({ error: 'Your account is not approved yet', code: 'NOT_APPROVED' }, 403)
    if (!driver.isOnline) return withCors({ error: 'Go online to use Go Home', code: 'OFFLINE' }, 403)
    if (!takesGoHomeRides(driver)) {
      return withCors({ error: 'Go Home works with Taxi and Parcel rides. Turn one of them on in Ride preferences.', code: 'GO_HOME_SERVICE' }, 409)
    }
    let dest = body?.useHome === true ? placeOf(driver.goHomePlace) : placeOf(body)
    if (!dest) {
      return body?.useHome === true
        ? withCors({ error: 'Save your Home first', code: 'NO_HOME' }, 400)
        : withCors({ error: 'Pick a place on the map or from the search', code: 'BAD_PLACE' }, 400)
    }
    const here = validPoint(driver.currentLat, driver.currentLng) ? { lat: driver.currentLat, lng: driver.currentLng } : null
    if (here && distanceKm(here, dest) <= GO_HOME.ARRIVE_KM) {
      return withCors({ error: 'You are already near this place', code: 'GO_HOME_NEAR' }, 409)
    }
    if (body?.saveAsHome === true && body?.useHome !== true) {
      await Driver.updateOne({ _id: driver._id }, { $set: { goHomePlace: dest } })
      driver.goHomePlace = dest
    }
    const r = await startGoHome(driver._id, dest, cfg, here, now)
    if (!r.ok) {
      const { status, ...rest } = r
      return withCors({ ...rest, ...goHomeView(driver, cfg, now) }, status)
    }
    return withCors({ success: true, ...goHomeView({ ...r.driver, currentLat: driver.currentLat, currentLng: driver.currentLng }, cfg, now) })
  } catch (e: any) {
    console.error('[api/auth/driver/go-home POST]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}

export async function DELETE(req: NextRequest) {
  try {
    const c = await context(req)
    if ('res' in c) return c.res
    const { driver, cfg, now } = c
    if (driver.goHome?.active) {
      await endGoHome(driver._id, 'driver', now, driver.goHome.startedAt)
      driver.goHome = { ...driver.goHome, active: false, endedAt: now, endReason: 'driver' }
    }
    return withCors({ success: true, ...goHomeView(driver, cfg, now) })
  } catch (e: any) {
    console.error('[api/auth/driver/go-home DELETE]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}

export async function PUT(req: NextRequest) {
  try {
    const c = await context(req)
    if ('res' in c) return c.res
    const { driver, cfg, now } = c
    const body: any = await req.json().catch(() => ({}))
    if (!body || !('home' in body)) return withCors({ error: 'Nothing to save', code: 'BAD_PLACE' }, 400)
    if (body.home === null) {
      await Driver.updateOne({ _id: driver._id }, { $unset: { goHomePlace: 1 } })
      driver.goHomePlace = undefined
    } else {
      const home = placeOf(body.home)
      if (!home) return withCors({ error: 'Pick a place on the map or from the search', code: 'BAD_PLACE' }, 400)
      await Driver.updateOne({ _id: driver._id }, { $set: { goHomePlace: home } })
      driver.goHomePlace = home
    }
    return withCors({ success: true, ...goHomeView(driver, cfg, now) })
  } catch (e: any) {
    console.error('[api/auth/driver/go-home PUT]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}
