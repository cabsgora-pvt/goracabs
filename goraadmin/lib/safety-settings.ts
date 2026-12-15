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
//   drivers.blockMockLocation          true = fake-GPS fixes are refused (C7)
//   drivers.blockOnExpiredDocs         true = expired documents keep a driver
//                                      offline and out of dispatch (C8)
//   fraud.deviceChecks                 true = one referral / once-per-rider
//                                      coupon per phone (x-device-id, C11)
//
// Read through lib/settings getSettingsAsync (cached 30 s, dropped on save).
// ─────────────────────────────────────────────────────────────────────────────
import { getSettingsAsync } from './settings'

export const SAFETY_DEFAULTS = {
  faceCheck: { minGapMinutes: 0, enforceAtStart: false },
  dispatch: { redispatchOnDriverCancel: true },
  drivers: { blockMockLocation: true, blockOnExpiredDocs: true },
  fraud: { deviceChecks: true },
}

/** The most minutes a face check may be skipped for (one day). */
export const FACE_GAP_MAX_MIN = 1440

export type SafetySettings = {
  faceCheck: { minGapMinutes: number; enforceAtStart: boolean }
  dispatch: { redispatchOnDriverCancel: boolean }
  drivers: { blockMockLocation: boolean; blockOnExpiredDocs: boolean }
  fraud: { deviceChecks: boolean }
}

/** The switches from a settings object, defaults filled in. */
export function safetyFrom(s: any): SafetySettings {
  const gap = Number(s?.faceCheck?.minGapMinutes)
  return {
    faceCheck: {
      minGapMinutes: Number.isFinite(gap) && gap > 0 ? Math.min(FACE_GAP_MAX_MIN, Math.floor(gap)) : 0,
      enforceAtStart: s?.faceCheck?.enforceAtStart === true,
    },
    dispatch: { redispatchOnDriverCancel: s?.dispatch?.redispatchOnDriverCancel !== false },
    drivers: {
      blockMockLocation: s?.drivers?.blockMockLocation !== false,
      blockOnExpiredDocs: s?.drivers?.blockOnExpiredDocs !== false,
    },
    fraud: { deviceChecks: s?.fraud?.deviceChecks !== false },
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
  const e2 = bool(rest.drivers, 'blockMockLocation', 'Block fake GPS'); if (e2) return e2
  const e3 = bool(rest.drivers, 'blockOnExpiredDocs', 'Block expired documents'); if (e3) return e3
  const e4 = bool(rest.fraud, 'deviceChecks', 'Device checks'); if (e4) return e4
  return null
}
