// ─────────────────────────────────────────────────────────────────────────────
// Go Home / destination mode (Uber's "destination filter", Rapido's "Go Home").
//
// A driver who is online picks a place (their saved Home, a searched place, or
// where they stand on the map) and turns the mode on. While it is on, dispatch
// offers them — and they may accept — only rides that take them towards it:
//
//   • an INSTANT taxi or parcel ride (GO_HOME.SERVICES; not booked for later,
//     not a round trip). Outstation, rental and hire-a-driver rides and every
//     ride booked for later are held back while the mode is on: they are
//     planned around a place and a time of their own, which says nothing
//     about the way home. Taxi + parcel instant rides is what Uber / Rapido
//     match too.
//   • whose DROP is meaningfully closer to the place than the driver is now:
//     closer by at least max(MIN_PROGRESS_KM, MIN_PROGRESS_PCT % of the
//     driver's distance). Straight-line km, like every other dispatch bound.
//   • the pickup still has to pass the normal rules (radius, pickup-ETA cap,
//     zone …) — this only ever REMOVES rides, never adds one.
//
// The same rule runs in the offer ladder (lib/dispatch candidatesFor), the
// driver's pending feed and POST /rides/{id}/accept (driverEligibleFor).
//
// Limits (admin: Settings → Driver App → Dispatch → Go Home mode, stored in
// settings.driverApp.goHome): on/off, uses per IST day (default 2; 0 = off)
// and the longest a use lasts (default 2 h). A use is counted when the mode is
// turned on. It turns itself off when the driver is within ARRIVE_KM of the
// place, when a ride completed since it started dropped within
// COMPLETE_NEAR_KM of it, when its time is up, when the admin turns the
// feature off, or (2026-12-22) when the driver no longer takes any ride the
// mode can match — services switched to only Rental / Outstation / Hire a
// Driver: the mode used to stay on and hold back every ride they now take,
// so they got no rides at all until it timed out (end reason 'service').
// The server is the source of truth: the app only shows it.
// ─────────────────────────────────────────────────────────────────────────────
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import { distanceKm } from './geo'

export const GO_HOME = {
  DEFAULT_USES_PER_DAY: 2,
  MAX_USES_PER_DAY: 10,
  DEFAULT_MAX_HOURS: 2,
  MIN_HOURS: 0.5,
  MAX_HOURS: 12,
  /** Within this of the place: the mode has done its job and ends. */
  ARRIVE_KM: 1,
  /** A ride completed with its drop this close to the place ends the mode. */
  COMPLETE_NEAR_KM: 2,
  /** A ride must bring the driver at least this much closer … */
  MIN_PROGRESS_KM: 1.5,
  /** … and at least this share of the driver's distance to the place. */
  MIN_PROGRESS_PCT: 25,
  SERVICES: ['taxi', 'delivery'] as string[],
  ADDRESS_MAX: 200,
}

export type GoHomeConfig = { enabled: boolean; usesPerDay: number; maxHours: number }
export type LatLng = { lat: number; lng: number }
export type GoHomeEnd = 'driver' | 'arrived' | 'completed_near' | 'expired' | 'disabled' | 'service'

/** The driver fields takesGoHomeRides reads — select them wherever goHome is read for matching. */
export const GO_HOME_SERVICE_FIELDS = 'driverOnly activeService acceptsTaxi acceptsDelivery allowTaxi allowDelivery'

/**
 * Whether the driver takes a ride the mode can match now (taxi or parcel):
 * not a driver-only account, and taxi or parcel switched on (and allowed).
 * Fields that were not loaded read as the defaults (taxi on), so a caller
 * that did not select them keeps the mode as it was.
 */
export function takesGoHomeRides(d: any): boolean {
  if (!d || d.driverOnly === true) return false
  const one = d.activeService
  const allows = (svc: string) => !one || one === svc
  const taxi = d.allowTaxi !== false && d.acceptsTaxi !== false && allows('taxi')
  const parcel = d.allowDelivery !== false && d.acceptsDelivery === true && allows('delivery')
  return taxi || parcel
}

const num = (v: any) => (typeof v === 'number' ? v : Number(v))

/** settings.driverApp.goHome → the switches, defaults filled in. */
export function goHomeConfigFrom(settings: any): GoHomeConfig {
  const g = settings?.driverApp?.goHome || {}
  const u = num(g.usesPerDay)
  const usesPerDay = g.usesPerDay == null || g.usesPerDay === '' || !Number.isFinite(u)
    ? GO_HOME.DEFAULT_USES_PER_DAY
    : Math.min(GO_HOME.MAX_USES_PER_DAY, Math.max(0, Math.floor(u)))
  const h = num(g.maxHours)
  const maxHours = g.maxHours == null || g.maxHours === '' || !Number.isFinite(h) || h <= 0
    ? GO_HOME.DEFAULT_MAX_HOURS
    : Math.min(GO_HOME.MAX_HOURS, Math.max(GO_HOME.MIN_HOURS, h))
  return { enabled: g.enabled !== false && usesPerDay > 0, usesPerDay, maxHours }
}

/**
 * Checks settings.driverApp.goHome when the admin saves the Driver App page
 * (POST /api/settings). Changes it in place; returns an error text or null.
 */
export function cleanGoHomeSettings(rest: any): string | null {
  const da = rest?.driverApp
  if (!da || !('goHome' in da)) return null
  const g = da.goHome
  if (g == null) { delete da.goHome; return null }
  if (typeof g !== 'object' || Array.isArray(g)) return 'Invalid Go Home settings'
  const out: Record<string, any> = {}
  if ('enabled' in g) {
    if (typeof g.enabled !== 'boolean') return 'Go Home mode must be on or off'
    out.enabled = g.enabled
  }
  if ('usesPerDay' in g) {
    const n = g.usesPerDay === '' || g.usesPerDay === null ? GO_HOME.DEFAULT_USES_PER_DAY : Number(g.usesPerDay)
    if (!Number.isInteger(n) || n < 0 || n > GO_HOME.MAX_USES_PER_DAY) return `Go Home uses per day must be a whole number from 0 to ${GO_HOME.MAX_USES_PER_DAY}`
    out.usesPerDay = n
  }
  if ('maxHours' in g) {
    const n = g.maxHours === '' || g.maxHours === null ? GO_HOME.DEFAULT_MAX_HOURS : Number(g.maxHours)
    if (!Number.isFinite(n) || n < GO_HOME.MIN_HOURS || n > GO_HOME.MAX_HOURS || Math.round(n * 2) !== n * 2) {
      return `Go Home time limit must be ${GO_HOME.MIN_HOURS}–${GO_HOME.MAX_HOURS} hours, in half hours`
    }
    out.maxHours = n
  }
  da.goHome = out
  return null
}

/** 'YYYY-MM-DD' of the IST day of `nowMs` (go-home uses are counted per IST day). */
export function goHomeDay(nowMs = Date.now()): string {
  return new Date(nowMs + 5.5 * 3600e3).toISOString().slice(0, 10)
}

/** A usable point: finite, on the globe, not the 0,0 "no fix" sentinel. */
export function validPoint(lat: any, lng: any): boolean {
  const a = num(lat), b = num(lng)
  return Number.isFinite(a) && Number.isFinite(b) && a >= -90 && a <= 90 && b >= -180 && b <= 180 && !(a === 0 && b === 0)
}

/**
 * THE destination rule: does a ride dropping at `drop` bring a driver at
 * `from` meaningfully closer to `dest`? Closer by at least
 * max(MIN_PROGRESS_KM, MIN_PROGRESS_PCT % of from→dest), straight-line.
 */
export function goHomeFit(dest: LatLng, from: LatLng, drop: LatLng) {
  const beforeKm = distanceKm(from, dest)
  const afterKm = distanceKm(drop, dest)
  const progressKm = beforeKm - afterKm
  const needKm = Math.max(GO_HOME.MIN_PROGRESS_KM, (beforeKm * GO_HOME.MIN_PROGRESS_PCT) / 100)
  return { fits: progressKm >= needKm, beforeKm, afterKm, progressKm, needKm }
}

/** A ride the mode can match: an instant taxi / parcel ride, not a round trip. */
export function goHomeRideKind(ride: any, scheduled: boolean): boolean {
  const s = String(ride?.service || 'taxi')
  const key = ['rental', 'outstation', 'hire_driver', 'delivery'].includes(s) ? s : 'taxi'
  return GO_HOME.SERVICES.includes(key) && !scheduled && ride?.tripType !== 'round_trip'
}

/**
 * Whether the driver's mode is in force right now (in memory, no DB): on,
 * the feature on, not past its time, and the driver not already there.
 * `end` says why a mode still stored as active is over.
 */
export function goHomeLive(driver: any, cfg: GoHomeConfig, now: Date = new Date()): { live: boolean; end?: GoHomeEnd } {
  const g = driver?.goHome
  if (!g?.active) return { live: false }
  if (!cfg.enabled) return { live: false, end: 'disabled' }
  if (!validPoint(g.lat, g.lng)) return { live: false, end: 'disabled' }
  if (!takesGoHomeRides(driver)) return { live: false, end: 'service' }
  const until = g.expiresAt ? new Date(g.expiresAt).getTime() : NaN
  if (!Number.isFinite(until) || now.getTime() >= until) return { live: false, end: 'expired' }
  if (validPoint(driver.currentLat, driver.currentLng)
      && distanceKm({ lat: driver.currentLat, lng: driver.currentLng }, { lat: g.lat, lng: g.lng }) <= GO_HOME.ARRIVE_KM) {
    return { live: false, end: 'arrived' }
  }
  return { live: true }
}

/**
 * Whether the driver may be offered / take `ride` as far as Go Home goes:
 * always when the mode is not in force; else only a ride of the right kind
 * (goHomeRideKind) whose drop fits (goHomeFit) from where the driver is now
 * (the pickup when no fix is known).
 */
export function goHomeAllows(driver: any, ride: any, cfg: GoHomeConfig, scheduled: boolean, now: Date = new Date()): boolean {
  if (!goHomeLive(driver, cfg, now).live) return true
  if (!goHomeRideKind(ride, scheduled)) return false
  if (!validPoint(ride?.dropLat, ride?.dropLng)) return false
  const from = validPoint(driver.currentLat, driver.currentLng)
    ? { lat: driver.currentLat, lng: driver.currentLng }
    : validPoint(ride?.pickupLat, ride?.pickupLng) ? { lat: ride.pickupLat, lng: ride.pickupLng } : null
  if (!from) return false
  const g = driver.goHome
  return goHomeFit({ lat: g.lat, lng: g.lng }, from, { lat: ride.dropLat, lng: ride.dropLng }).fits
}

/** Uses of the mode this IST day. */
export function goHomeUsesToday(driver: any, now: Date = new Date()): number {
  const u = driver?.goHomeUses
  return u && u.day === goHomeDay(now.getTime()) ? Math.max(0, Number(u.count) || 0) : 0
}

/** A ride of this driver completed since the mode started, dropped near the place. */
export async function completedNearPlace(driver: any): Promise<boolean> {
  const g = driver?.goHome
  if (!g?.active || !g.startedAt || !validPoint(g.lat, g.lng)) return false
  const rows: any[] = await Ride.find({ status: 'completed', driverId: driver._id, completedAt: { $gte: new Date(g.startedAt) } })
    .select('dropLat dropLng pickupLat pickupLng tripType').sort({ completedAt: -1 }).limit(5).lean()
  return rows.some(r => {
    const lat = r.tripType === 'round_trip' ? r.pickupLat : r.dropLat
    const lng = r.tripType === 'round_trip' ? r.pickupLng : r.dropLng
    return validPoint(lat, lng) && distanceKm({ lat, lng }, { lat: g.lat, lng: g.lng }) <= GO_HOME.COMPLETE_NEAR_KM
  })
}

/** Ends the driver's mode (only the run that started at `startedAt`, when given). */
export async function endGoHome(driverId: any, reason: GoHomeEnd, now: Date = new Date(), startedAt?: any): Promise<boolean> {
  const q: Record<string, any> = { _id: driverId, 'goHome.active': true }
  if (startedAt) q['goHome.startedAt'] = new Date(startedAt)
  const r = await Driver.updateOne(q, { $set: { 'goHome.active': false, 'goHome.endedAt': now, 'goHome.endReason': reason } })
  return r.modifiedCount > 0
}

/**
 * The mode as it stands, ending it in the database when it is over (its time
 * is up, the driver is there, a ride dropped them near it, the feature is
 * off). Updates `driver.goHome` in memory too, so the caller's later checks
 * agree. One indexed query, only for a driver whose mode is on.
 */
export async function settleGoHome(driver: any, cfg: GoHomeConfig, now: Date = new Date()): Promise<{ live: boolean; end?: GoHomeEnd }> {
  if (!driver?.goHome?.active) return { live: false }
  let st = goHomeLive(driver, cfg, now)
  if (st.live && await completedNearPlace(driver).catch(() => false)) st = { live: false, end: 'completed_near' }
  if (!st.live && st.end) {
    await endGoHome(driver._id, st.end, now, driver.goHome.startedAt).catch(() => false)
    driver.goHome = { ...driver.goHome, active: false, endedAt: now, endReason: st.end }
  }
  return st
}

export type StartRefusal = { ok: false; status: number; code: string; error: string }

/**
 * Turns the mode on towards `dest` for `maxHours`, counting one of today's
 * uses — atomically: two taps never spend two uses, and the daily limit holds
 * under any race. The caller checks the driver (online, services) first.
 */
export async function startGoHome(
  driverId: any, dest: { lat: number; lng: number; address: string }, cfg: GoHomeConfig,
  from: LatLng | null, now: Date = new Date(),
): Promise<{ ok: true; driver: any } | StartRefusal> {
  if (!cfg.enabled) return { ok: false, status: 403, code: 'GO_HOME_OFF', error: 'Go Home is not available right now' }
  const day = goHomeDay(now.getTime())
  const goHome = {
    active: true, lat: dest.lat, lng: dest.lng, address: dest.address,
    startedAt: now, expiresAt: new Date(now.getTime() + cfg.maxHours * 3_600_000),
    ...(from ? { startLat: from.lat, startLng: from.lng } : {}),
  }
  const notActive = { 'goHome.active': { $ne: true } }
  let d: any = await Driver.findOneAndUpdate(
    { _id: driverId, ...notActive, 'goHomeUses.day': day, 'goHomeUses.count': { $lt: cfg.usesPerDay } },
    { $set: { goHome }, $inc: { 'goHomeUses.count': 1 } },
    { returnDocument: 'after' },
  ).lean()
  if (!d) {
    d = await Driver.findOneAndUpdate(
      { _id: driverId, ...notActive, 'goHomeUses.day': { $ne: day } },
      { $set: { goHome, goHomeUses: { day, count: 1 } } },
      { returnDocument: 'after' },
    ).lean()
  }
  if (d) return { ok: true, driver: d }
  const cur: any = await Driver.findById(driverId).select('goHome goHomeUses').lean()
  if (cur?.goHome?.active) return { ok: false, status: 409, code: 'GO_HOME_ACTIVE', error: 'Go Home is already on. Turn it off to pick another place.' }
  return { ok: false, status: 429, code: 'GO_HOME_LIMIT', error: `You have used Go Home ${cfg.usesPerDay} time${cfg.usesPerDay === 1 ? '' : 's'} today. Try again tomorrow.` }
}

/** The mode for the driver app (GET /api/auth/driver/go-home and its writes). */
export function goHomeView(driver: any, cfg: GoHomeConfig, now: Date = new Date()) {
  const g = driver?.goHome || {}
  const live = goHomeLive(driver, cfg, now).live
  const used = goHomeUsesToday(driver, now)
  const home = driver?.goHomePlace && validPoint(driver.goHomePlace.lat, driver.goHomePlace.lng)
    ? { lat: driver.goHomePlace.lat, lng: driver.goHomePlace.lng, address: driver.goHomePlace.address || '' }
    : null
  return {
    enabled: cfg.enabled,
    usesPerDay: cfg.usesPerDay,
    usesToday: used,
    usesLeft: cfg.enabled ? Math.max(0, cfg.usesPerDay - used) : 0,
    maxHours: cfg.maxHours,
    arriveKm: GO_HOME.ARRIVE_KM,
    services: GO_HOME.SERVICES,
    active: live,
    destination: live ? { lat: g.lat, lng: g.lng, address: g.address || '' } : null,
    startedAt: live ? g.startedAt : null,
    expiresAt: live ? g.expiresAt : null,
    // How the last use ended (the app says "You reached home" once).
    lastEnd: !live && g.endReason ? { reason: g.endReason, at: g.endedAt || null } : null,
    home,
  }
}
