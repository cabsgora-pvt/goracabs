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
