// ─────────────────────────────────────────────────────────────────────────────
// Rider-safety rules — pure (no database, no clock of their own), so the
// decisions can be unit tested (scripts/test-ride-safety.js):
//
//   • RideCheck (lib/ride-check, like Uber RideCheck): during an ONGOING ride
//     the dispatch cron samples the driver's stored location and asks the
//     rider "Is everything OK?" (and the driver "Are you OK?") on
//       long_stop  — the car has stayed within STOP_RADIUS_M for the admin's
//                    minutes (default 8) while more than NEAR_TARGET_M from
//                    where it is heading (the next stop, else the drop), and
//                    not while the driver is waiting at a booked stop;
//       deviation  — the car is more than DEVIATION_M farther from where it is
//                    heading than the closest it has been on this ride.
//     Which rides: taxi (both checks); outstation ONE-WAY while en route, with
//     no extra waypoints (deviation only: highway meal / rest stops are
//     normal). Never rental or hire (waiting is the product), parcels (no
//     passenger aboard; the stuck-ride sweep still covers them), round trips,
//     or reviewer demo rides. At most MAX_PER_RIDE checks a ride, COOLDOWN_MIN
//     apart, never while one still waits for the rider; a long stop is asked
//     about once until the car moves again, a deviation once per DEVIATION_M.
//
//   • Auto-share (lib/trip-share, like Uber's safety preferences): the rider's
//     "Share my rides automatically" choice (off / every ride / only at night
//     10 PM–6 AM IST) and the ride-share SMS (its own DLT template).
// ─────────────────────────────────────────────────────────────────────────────
import { distanceKm } from './geo'

export const RIDE_CHECK = {
  /** Moving less than this from where the car stood still counts as stopped (m). */
  STOP_RADIUS_M: 150,
  /** A stop this close to the drop / the next stop is not unexpected (m). */
  NEAR_TARGET_M: 500,
  /** Farther from the target than the closest seen by more than this = deviation (m). */
  DEVIATION_M: 2000,
  /** The closest distance is stored again only when it improves this much (fewer writes, m). */
  MIN_STEP_M: 50,
  /** No answer from the rider this long → the ride goes to admin review. */
  ANSWER_WAIT_MIN: 5,
  /** At most one check per ride in this time. */
  COOLDOWN_MIN: 15,
  MAX_PER_RIDE: 3,
  /** A driver fix older than this says nothing about now. */
  FIX_FRESH_MS: 120_000,
  STOP_MIN_DEFAULT: 8,
  STOP_MIN_MIN: 3,
  STOP_MIN_MAX: 30,
}

export type RideCheckKind = 'long_stop' | 'deviation'
export type CheckScope = { longStop: boolean; deviation: boolean }

/** The cron's per-ride state (Ride.rideCheckTrack). */
export type RideCheckTrack = {
  /** What the driver is heading to when this was measured: 'drop' | 'stop:<i>'. */
  target?: string
  /** Closest distance to that target seen on this ride (m). */
  minM?: number
  /** Where the car has stayed within STOP_RADIUS_M, and since when. */
  aLat?: number
  aLng?: number
  aAt?: Date | number | string
  /** A long-stop check was raised for this stay already. */
  stopAsked?: boolean
  /** When the last check was raised (also guards two cron runs racing). */
  lastCheckAt?: Date | number | string
}

export type RideCheckIncident = { kind: RideCheckKind; distM: number; stoppedMin?: number; extraKm?: number }

const ms = (v: any): number => {
  if (v === null || v === undefined || v === '') return NaN
  if (v instanceof Date) return v.getTime()
  if (typeof v === 'number') return v
  return new Date(v).getTime()
}
const num = (v: any): v is number => typeof v === 'number' && Number.isFinite(v)
const validPoint = (lat: any, lng: any) =>
  num(lat) && num(lng) && Math.abs(lat) <= 90 && Math.abs(lng) <= 180 && !(lat === 0 && lng === 0)
const meters = (a: { lat: number; lng: number }, b: { lat: number; lng: number }) => distanceKm(a, b) * 1000

/** The admin's long-stop minutes, clamped to STOP_MIN_MIN–STOP_MIN_MAX (default when unset). */
export function stopMinutesFrom(v: any): number {
  const n = Number(v)
  if (v === undefined || v === null || v === '' || !Number.isFinite(n)) return RIDE_CHECK.STOP_MIN_DEFAULT
  return Math.min(RIDE_CHECK.STOP_MIN_MAX, Math.max(RIDE_CHECK.STOP_MIN_MIN, Math.round(n)))
}

/** Which checks apply to this ride now; null = none. */
export function rideCheckScope(ride: any): CheckScope | null {
  if (!ride || ride.status !== 'ongoing' || ride.isDemo === true || !ride.driverId) return null
  if (!validPoint(ride.dropLat, ride.dropLng)) return null
  const svc = ride.service || 'taxi'
  if (svc === 'taxi') return { longStop: true, deviation: true }
  if (svc === 'outstation') {
    if (ride.tripType === 'round_trip') return null
    if (Array.isArray(ride.multiStops) && ride.multiStops.length) return null
    if (ride.outstationPhase && ride.outstationPhase !== 'enroute') return null
    return { longStop: false, deviation: true }
  }
  return null
}

/** Where the driver is heading now: the next booked stop not yet done, else the drop. */
export function rideTarget(ride: any): { key: string; lat: number; lng: number } | null {
  const stops = Array.isArray(ride?.stops) ? ride.stops : []
  const from = Math.max(0, Math.floor(Number(ride?.currentStopIndex) || 0))
  for (let i = from; i < stops.length; i++) {
    const s = stops[i]
    if (s && !s.done && validPoint(s.lat, s.lng)) return { key: `stop:${i}`, lat: s.lat, lng: s.lng }
  }
  return validPoint(ride?.dropLat, ride?.dropLng) ? { key: 'drop', lat: ride.dropLat, lng: ride.dropLng } : null
}

/** (a) An unexpected long stop. */
export function isLongStop(p: { stoppedMs: number; distM: number; stopMinutes: number; waitingAtStop?: boolean }): boolean {
  if (p.waitingAtStop) return false
  if (!(p.distM > RIDE_CHECK.NEAR_TARGET_M)) return false
  return p.stoppedMs >= p.stopMinutes * 60_000
}

/** (b) A route deviation: farther from the target than the closest seen by more than DEVIATION_M. */
export function isDeviation(distM: number, minM: number): boolean {
  return num(distM) && num(minM) && distM - minM > RIDE_CHECK.DEVIATION_M
}

/** A check still waiting for the rider (not answered, not yet sent to review). */
export function isCheckOpen(c: any): boolean {
  return !!c && !c.riderAnswer && !c.reviewAt
}

/** Cooldown / spam guard: may a new check be raised on this ride now? */
export function canRaiseCheck(checks: any[] | null | undefined, lastCheckAt: any, now: number | Date): boolean {
  const list = Array.isArray(checks) ? checks : []
  if (list.length >= RIDE_CHECK.MAX_PER_RIDE) return false
  if (list.some(isCheckOpen)) return false
  let last = ms(lastCheckAt)
  for (const c of list) { const t = ms(c?.at); if (num(t) && (!num(last) || t > last)) last = t }
  return !num(last) || ms(now) - last >= RIDE_CHECK.COOLDOWN_MIN * 60_000
}

/** The rider has not answered this check for ANSWER_WAIT_MIN: send it to admin review. */
export function checkNeedsReview(c: any, now: number | Date): boolean {
  if (!c || c.riderAnswer || c.reviewAt) return false
  const at = ms(c.at)
  return num(at) && ms(now) - at >= RIDE_CHECK.ANSWER_WAIT_MIN * 60_000
}

/**
 * The check this side has still to answer — the newest one, while the ride is
 * ongoing — as the apps see it: { id, kind, at }. Null when there is none.
 */
export function pendingCheckFor(ride: any, side: 'rider' | 'driver'): { id: string; kind: string; at: any } | null {
  if (!ride || ride.status !== 'ongoing') return null
  const list = Array.isArray(ride.rideChecks) ? ride.rideChecks : []
  const c = list[list.length - 1]
  if (!c || !c._id) return null
  if (side === 'rider' ? c.riderAnswer : c.driverAnswer) return null
  return { id: String(c._id), kind: String(c.kind || ''), at: c.at }
}

export type StepInput = {
  ride: any
  track?: RideCheckTrack | null
  fix?: { lat: number; lng: number; at: any } | null
  now: number | Date
  stopMinutes: number
  checks?: any[] | null
}
export type StepOutput = { track: RideCheckTrack; changed: boolean; incident: RideCheckIncident | null }

/**
 * One cron sample of one ride: the new tracking state (store it when
 * `changed`) and, when a check is due, the incident to raise. The returned
 * track already has lastCheckAt / stopAsked / minM set for that incident.
 */
export function stepRideCheck(inp: StepInput): StepOutput {
  const prev: RideCheckTrack = { ...(inp.track || {}) }
  const none: StepOutput = { track: prev, changed: false, incident: null }
  const scope = rideCheckScope(inp.ride)
  const target = rideTarget(inp.ride)
  const f = inp.fix
  if (!scope || !target || !f || !validPoint(f.lat, f.lng)) return none
  const now = ms(inp.now)
  const at = ms(f.at)
  // A stale fix (phone off, no signal) says nothing about now.
  if (!num(at) || !num(now) || now - at > RIDE_CHECK.FIX_FRESH_MS) return none
  const d = meters(f, target)
  const t: RideCheckTrack = { ...prev }
  // First sample, or heading somewhere new (a stop was reached): start over.
  if (t.target !== target.key || !num(t.minM)) {
    Object.assign(t, { target: target.key, minM: Math.round(d), aLat: f.lat, aLng: f.lng, aAt: new Date(at), stopAsked: false })
    return { track: t, changed: true, incident: null }
  }
  let changed = false
  const aAt = ms(t.aAt)
  if (!num(t.aLat) || !num(t.aLng) || !num(aAt) || meters(f, { lat: t.aLat, lng: t.aLng }) > RIDE_CHECK.STOP_RADIUS_M) {
    Object.assign(t, { aLat: f.lat, aLng: f.lng, aAt: new Date(at), stopAsked: false })
    changed = true
  }
  if (d <= (t.minM as number) - RIDE_CHECK.MIN_STEP_M) { t.minM = Math.round(d); changed = true }

  let incident: RideCheckIncident | null = null
  if (canRaiseCheck(inp.checks, t.lastCheckAt, now)) {
    const stoppedMs = at - ms(t.aAt)
    if (scope.deviation && isDeviation(d, t.minM as number)) {
      incident = { kind: 'deviation', distM: Math.round(d), extraKm: Math.round((d - (t.minM as number)) / 100) / 10 }
      // The next deviation check needs another DEVIATION_M beyond this point.
      t.minM = Math.round(d)
    } else if (scope.longStop && !t.stopAsked
      && isLongStop({ stoppedMs, distM: d, stopMinutes: inp.stopMinutes, waitingAtStop: inp.ride?.isWaitingAtStop === true })) {
      incident = { kind: 'long_stop', distM: Math.round(d), stoppedMin: Math.floor(stoppedMs / 60_000) }
      // Asked once per stay: not again until the car has moved.
      t.stopAsked = true
    }
    if (incident) { t.lastCheckAt = new Date(now); changed = true }
  }
  return { track: t, changed, incident }
}

// ── Auto-share ───────────────────────────────────────────────────────────────
export const AUTO_SHARE_MODES = ['off', 'always', 'night'] as const
export type AutoShareMode = typeof AUTO_SHARE_MODES[number]

/** A stored / posted mode, 'off' for anything else. */
export function autoShareMode(v: any): AutoShareMode {
  return (AUTO_SHARE_MODES as readonly string[]).includes(v) ? v : 'off'
}

/** Minutes past midnight in India (IST, UTC+5:30, no daylight saving). */
export function istMinutesOfDay(d: Date | number | string): number {
  const t = ms(d)
  const m = Math.floor(t / 60_000) + 330
  return ((m % 1440) + 1440) % 1440
}

/** Night for "Only at night": 10 PM (inclusive) to 6 AM (exclusive) IST. */
export function isNightIST(d: Date | number | string): boolean {
  const m = istMinutesOfDay(d)
  return m >= 22 * 60 || m < 6 * 60
}

/** Does the rider's choice share a ride that started at `at`? */
export function autoShareApplies(mode: any, at: Date | number | string): boolean {
  const m = autoShareMode(mode)
  if (m === 'always') return true
  if (m === 'night') return isNightIST(at)
  return false
}

/** Registered with DLT as the ride-share template; {#var#} are filled in order. */
export const TRIP_SHARE_TEMPLATE_DEFAULT = 'GORA: {#var#} is on a Gora ride. Follow it live: {#var#} - Gora Cabs'

/** The ride-share SMS from the admin's DLT template text. {#var#} are filled in
 *  order: 1 the rider's first name, 2 the live link. {#url#} is the link too;
 *  named {name} and {link} work as well. */
export function tripShareMessage(template: string, p: { name?: string; link: string }): string {
  const name = String(p.name || '').trim().split(/\s+/)[0] || 'Your contact'
  const seq = [name.slice(0, 30), p.link]
  let i = 0
  return String(template || TRIP_SHARE_TEMPLATE_DEFAULT)
    .replace(/\{#url#\}/gi, () => p.link)
    .replace(/\{#var#\}/gi, () => seq[i++] ?? '')
    .replace(/\{(name|link)\}/g, (_m, k) => (k === 'name' ? name : p.link))
    .slice(0, 480)
}

/** The ride-share SMS channel: provider + its own template, or why it cannot be used.
 *  Never the OTP or the SOS template (DLT would reject the text). */
export function tripShareSmsChannel(sms: any): { ok: true; templateId?: string; template: string; loopback: boolean } | { ok: false; reason: string } {
  const provider = String(sms?.provider || 'smsindori').toLowerCase()
  const c = sms?.[provider] || {}
  const template = String(c.tripShareTemplateText || '').trim() || TRIP_SHARE_TEMPLATE_DEFAULT
  let loopback = false
  try { loopback = provider === 'smsindori' && !!c.apiUrl && ['127.0.0.1', 'localhost'].includes(new URL(String(c.apiUrl)).hostname) } catch { /* bad URL */ }
  if (provider === 'twilio') return { ok: true, template, loopback: false }
  const templateId = String(c.tripShareTemplateId || '').trim()
  if (!templateId) return { ok: false, reason: 'no_share_template' }
  if (templateId === String(c.templateId || '').trim() || templateId === String(c.sosTemplateId || '').trim()) {
    return { ok: false, reason: 'no_share_template' }
  }
  return { ok: true, templateId, template, loopback }
}
