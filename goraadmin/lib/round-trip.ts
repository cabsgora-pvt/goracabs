// ─────────────────────────────────────────────────────────────────────────────
// Outstation round trip: minimum km per day (like Rapido / Ola).
//
// A zone's outstation row may set rtMinKmPerDay (Zones → Pricing; 0 = off).
// A round trip is then charged for at least  days × rtMinKmPerDay  km, where
// days = the calendar days (IST) from departure to return, both counted:
// leave on the 5th, back on the 7th = 3 days. A trip that drives more is
// charged its own km. /fare/estimate signs the days it used (x.dd) when the
// rider app sent both dates; /rides/book then checks the booked dates give the
// same days (lib/quote).
// ─────────────────────────────────────────────────────────────────────────────

export const MAX_RT_DAYS = 30
export const MAX_RT_MIN_KM_PER_DAY = 1000
const IST_MS = 330 * 60 * 1000
const DAY_MS = 24 * 60 * 60 * 1000

/** Calendar days (IST) from departure to return, both counted; null without
 *  two valid dates in order. At most MAX_RT_DAYS. */
export function roundTripDays(departureAt: any, returnAt: any): number | null {
  if (!departureAt || !returnAt) return null
  const a = new Date(departureAt), b = new Date(returnAt)
  if (isNaN(a.getTime()) || isNaN(b.getTime()) || b.getTime() <= a.getTime()) return null
  const dayA = Math.floor((a.getTime() + IST_MS) / DAY_MS)
  const dayB = Math.floor((b.getTime() + IST_MS) / DAY_MS)
  return Math.min(MAX_RT_DAYS, Math.max(1, dayB - dayA + 1))
}

/** The km a round trip is charged for: its own, or the daily minimum × days. */
export function chargeableRoundTripKm(totalKm: number, days: number, minPerDay: number): number {
  const own = Math.max(0, Number(totalKm) || 0)
  const min = Math.max(0, Math.round(Number(minPerDay) || 0)) * Math.max(1, Math.round(Number(days) || 1))
  return min > own ? min : own
}

/** An admin's value for rtMinKmPerDay: whole km, 0–MAX. */
export function cleanRtMinKm(v: any): { value: number } | { error: string } {
  if (v === undefined || v === null || v === '') return { value: 0 }
  const n = Number(v)
  if (!Number.isFinite(n) || n < 0 || n > MAX_RT_MIN_KM_PER_DAY) return { error: `Round trip minimum km / day must be 0–${MAX_RT_MIN_KM_PER_DAY}` }
  return { value: Math.round(n) }
}

// ─────────────────────────────────────────────────────────────────────────────
// Round trip extra km (batch C3, like Ola / Rapido): "300 km/day included ·
// extra ₹10/km". The booked fare covers includedRoundTripKm; the server counts
// the trip's km from the driver's stored location fixes (lib/trip-km) and, at
// the end, bills each WHOLE km above the included km at the zone's extra km
// rate (roundTripExtra). Everything rounds in the rider's favour: km are
// straight lines between fixes (shorter than the road), a long gap between two
// fixes counts only GAP_ROAD_FACTOR × the straight line, and the total can
// never be more than MAX_TRIP_KMPH × the hours since the trip started.
// ─────────────────────────────────────────────────────────────────────────────

/** Fastest believable average for a car trip (India's expressway limit). */
export const MAX_TRIP_KMPH = 120
/** Two fixes further apart in time than this: the road between them is
 *  counted as GAP_ROAD_FACTOR × the straight line (roads are never straight;
 *  1.2 is below the usual 1.3–1.4 road / straight ratio). */
export const GAP_MS = 120_000
export const GAP_ROAD_FACTOR = 1.2

/** The km a round trip's booked fare covers: its chargeable km (route there
 *  and back, or the daily minimum), or days × the zone's km per day if more. */
export function includedRoundTripKm(chargeKm: number, kmLimitPerDay: number, days: number): number {
  const own = Math.max(0, Number(chargeKm) || 0)
  const limit = Math.max(0, Math.round(Number(kmLimitPerDay) || 0)) * Math.max(1, Math.round(Number(days) || 1))
  return Math.ceil(Math.max(own, limit))
}

/** Km between two stored fixes `gapMs` apart: the straight line, ×1.2 for a gap. */
export function tripStepKm(straightKm: number, gapMs: number): number {
  const km = Math.max(0, Number(straightKm) || 0)
  return Number(gapMs) > GAP_MS ? km * GAP_ROAD_FACTOR : km
}

/** The most km a trip can have driven `ms` after it started. */
export function maxTripKm(ms: number): number {
  return Math.max(0, Number(ms) || 0) / 3_600_000 * MAX_TRIP_KMPH
}

/** The extra billed at the end: whole km above the included km × the rate.
 *  Nothing without a positive rate and included km (old bookings, zones
 *  without an extra km rate). */
export function roundTripExtra(gpsKm: number, includedKm: number, rate: number): { extraKm: number; charge: number } {
  const inc = Number(includedKm) || 0, r = Number(rate) || 0, km = Number(gpsKm) || 0
  if (!(inc > 0) || !(r > 0) || !(km > inc)) return { extraKm: 0, charge: 0 }
  const extraKm = Math.floor(km - inc)
  return { extraKm, charge: Math.round(extraKm * r) }
}
