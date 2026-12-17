// ─────────────────────────────────────────────────────────────────────────────
// Trip-safety switches (fix round s2), all in Settings{key:'global'}:
//
//   faceCheck.minGapMinutes            0 = a pickup face check on every ride;
//                                      N = skipped when the driver passed one
//                                      in the last N minutes (C1)
//   faceCheck.enforceAtStart           false = only apps that send
//                                      faceFlow:'pickup' must pass it before
//                                      /start (old driver apps keep working)
//   dispatch.redispatchOnDriverCancel  true = a driver cancel before the trip
//                                      finds the rider another driver (C5)
//   dispatch.backToBack                false = off; true = a captain near the
//                                      end of a taxi trip is offered the next
//                                      ride near its drop (batch D11)
//   drivers.blockMockLocation          true = fake-GPS fixes are refused (C7)
//   drivers.blockOnExpiredDocs         true = expired documents keep a driver
//                                      offline and out of dispatch (C8)
//   drivers.maxCancelsPerDay           0 = off; N = a driver with N cancels
//                                      today (IST) is offline until tomorrow
//                                      (lib/cancel-limit, batch D8)
//   fraud.deviceChecks                 true = one referral / once-per-rider
//                                      coupon per phone (x-device-id, C11)
//   rideCheck.enabled                  true = RideCheck: a long stop / route
//                                      deviation on an ongoing ride asks the
//                                      rider "Is everything OK?" (lib/ride-check)
//   rideCheck.stopMinutes              3–30 (default 8): minutes without moving
//                                      150 m that count as a long stop
//
// Read through lib/settings getSettingsAsync (cached 30 s, dropped on save).
// ─────────────────────────────────────────────────────────────────────────────
import { getSettingsAsync } from './settings'
import { RIDE_CHECK, stopMinutesFrom } from './ride-safety-rules'

export const SAFETY_DEFAULTS = {
  faceCheck: { minGapMinutes: 0, enforceAtStart: false },
  dispatch: { redispatchOnDriverCancel: true, backToBack: false },
  drivers: { blockMockLocation: true, blockOnExpiredDocs: true, maxCancelsPerDay: 0 },
  fraud: { deviceChecks: true },
  rideCheck: { enabled: true, stopMinutes: RIDE_CHECK.STOP_MIN_DEFAULT },
}

/** The most minutes a face check may be skipped for (one day). */
export const FACE_GAP_MAX_MIN = 1440
/** The highest daily driver-cancel limit the admin may set. */
export const MAX_CANCELS_PER_DAY_MAX = 50

export type SafetySettings = {
  faceCheck: { minGapMinutes: number; enforceAtStart: boolean }
  dispatch: { redispatchOnDriverCancel: boolean; backToBack: boolean }
  drivers: { blockMockLocation: boolean; blockOnExpiredDocs: boolean; maxCancelsPerDay: number }
  fraud: { deviceChecks: boolean }
  rideCheck: { enabled: boolean; stopMinutes: number }
}

/** A stored daily cancel limit → 0 (off) or 1–MAX_CANCELS_PER_DAY_MAX. */
export function cancelLimitFrom(v: any): number {
  const n = Number(v)
  return Number.isFinite(n) && n >= 1 ? Math.min(MAX_CANCELS_PER_DAY_MAX, Math.floor(n)) : 0
}

/** The switches from a settings object, defaults filled in. */
export function safetyFrom(s: any): SafetySettings {
  const gap = Number(s?.faceCheck?.minGapMinutes)
  return {
    faceCheck: {
      minGapMinutes: Number.isFinite(gap) && gap > 0 ? Math.min(FACE_GAP_MAX_MIN, Math.floor(gap)) : 0,
      enforceAtStart: s?.faceCheck?.enforceAtStart === true,
    },
    dispatch: {
      redispatchOnDriverCancel: s?.dispatch?.redispatchOnDriverCancel !== false,
      backToBack: s?.dispatch?.backToBack === true,
    },
    drivers: {
      blockMockLocation: s?.drivers?.blockMockLocation !== false,
      blockOnExpiredDocs: s?.drivers?.blockOnExpiredDocs !== false,
      maxCancelsPerDay: cancelLimitFrom(s?.drivers?.maxCancelsPerDay),
    },
    fraud: { deviceChecks: s?.fraud?.deviceChecks !== false },
    rideCheck: {
      enabled: s?.rideCheck?.enabled !== false,
      stopMinutes: stopMinutesFrom(s?.rideCheck?.stopMinutes),
    },
  }
}

let last: SafetySettings = safetyFrom({})

export async function safetySettings(): Promise<SafetySettings> {
  try { last = safetyFrom(await getSettingsAsync()) } catch { /* keep the last known */ }
  return last
}

/** The switches as last read by safetySettings() (defaults before the first
 *  read) — for sync code such as lib/dispatch driverFilterFor; its async
 *  callers await safetySettings() first. */
export function cachedSafety(): SafetySettings { return last }

/**
 * Checks the four sections when the admin saves them (POST /api/settings).
 * Changes them in place; returns an error text or null.
 */
export function cleanSafetySections(rest: any): string | null {
  const bool = (o: any, k: string, label: string): string | null => {
    if (!o || !(k in o)) return null
    if (typeof o[k] !== 'boolean') return `${label} must be on or off`
    return null
  }
  const fc = rest.faceCheck
  if (fc) {
    if ('minGapMinutes' in fc) {
      if (fc.minGapMinutes === '' || fc.minGapMinutes === null) fc.minGapMinutes = 0
      const n = Number(fc.minGapMinutes)
      if (!Number.isInteger(n) || n < 0 || n > FACE_GAP_MAX_MIN) return `Face check gap must be a whole number of minutes from 0 to ${FACE_GAP_MAX_MIN}`
      fc.minGapMinutes = n
    }
    const e = bool(fc, 'enforceAtStart', 'Face check before start'); if (e) return e
  }
  const e1 = bool(rest.dispatch, 'redispatchOnDriverCancel', 'Find another driver'); if (e1) return e1
  const e1b = bool(rest.dispatch, 'backToBack', 'Next ride during a trip'); if (e1b) return e1b
  const e2 = bool(rest.drivers, 'blockMockLocation', 'Block fake GPS'); if (e2) return e2
  const e3 = bool(rest.drivers, 'blockOnExpiredDocs', 'Block expired documents'); if (e3) return e3
  const dr = rest.drivers
  if (dr && 'maxCancelsPerDay' in dr) {
    if (dr.maxCancelsPerDay === '' || dr.maxCancelsPerDay === null) dr.maxCancelsPerDay = 0
    const n = Number(dr.maxCancelsPerDay)
    if (!Number.isInteger(n) || n < 0 || n > MAX_CANCELS_PER_DAY_MAX) return `Daily cancel limit must be a whole number from 0 to ${MAX_CANCELS_PER_DAY_MAX}`
    dr.maxCancelsPerDay = n
  }
  const e4 = bool(rest.fraud, 'deviceChecks', 'Device checks'); if (e4) return e4
  const e5 = bool(rest.rideCheck, 'enabled', 'RideCheck'); if (e5) return e5
  const rc = rest.rideCheck
  if (rc && 'stopMinutes' in rc) {
    if (rc.stopMinutes === '' || rc.stopMinutes === null) rc.stopMinutes = RIDE_CHECK.STOP_MIN_DEFAULT
    const n = Number(rc.stopMinutes)
    if (!Number.isInteger(n) || n < RIDE_CHECK.STOP_MIN_MIN || n > RIDE_CHECK.STOP_MIN_MAX) {
      return `RideCheck long stop must be a whole number of minutes from ${RIDE_CHECK.STOP_MIN_MIN} to ${RIDE_CHECK.STOP_MIN_MAX}`
    }
    rc.stopMinutes = n
  }
  return null
}
