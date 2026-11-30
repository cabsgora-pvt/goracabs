// ─────────────────────────────────────────────────────────────────────────────
// Extra charges for rentals and driver hire — one formula, used everywhere.
//
// These were computed inline in four places: rental 'end', rental live ping,
// hire 'end' and hire live ping. The rider's ride screen needs the same figure,
// which would have been a fifth copy. Copies of a billing formula drift, and a
// drifted copy means the running total a rider watches disagrees with the bill
// they are finally charged. So every caller uses this.
//
// The arithmetic is deliberately IDENTICAL to what the inline copies did —
// whole units rounded up, times the per-unit rate — so moving to this module
// changes no amount anywhere. tests/ride-extras.test.mjs proves that across a
// sweep of values against the original inline expressions.
// ─────────────────────────────────────────────────────────────────────────────

export type RentalExtras = {
  extraHours: number
  extraKm: number
  extraHoursCharge: number
  extraKmCharge: number
  /** extraHoursCharge + extraKmCharge, unrounded — exactly as the bill adds it. */
  total: number
}

/** Extra hours and extra km beyond a rental package, and what they cost. */
export function rentalExtras(ride: any): RentalExtras {
  const extraHours = Math.max(0, Math.ceil((ride?.actualHours || 0) - (ride?.packageHours || 0)))
  const extraKm = Math.max(0, Math.ceil((ride?.actualKm || 0) - (ride?.packageKm || 0)))
  const extraHoursCharge = extraHours * (ride?.extraHourRate || 0)
  const extraKmCharge = extraKm * (ride?.extraKmRate || 0)
  return { extraHours, extraKm, extraHoursCharge, extraKmCharge, total: extraHoursCharge + extraKmCharge }
}

export type HireExtras = {
  extraHours: number
  /** Overtime: extra hours × (the zone's overtime rate, else the per-hour rate). */
  extraCharge: number
  /** Once, when any part of the hire is between 10 PM and 6 AM (India time). */
  nightCharge: number
  /** Per started day, for a hire of 8 hours or more. */
  foodCharge: number
  /** Per night the hire runs past midnight (India time). */
  overnightCharge: number
  /** Everything above added together. */
  total: number
}

const IST_MS = 330 * 60_000
const DAY_MS = 24 * 3600_000
const NIGHT_FROM = 22 * 60, NIGHT_TO = 6 * 60   // 22:00–06:00

/** Whether [start, end] touches 22:00–06:00 India time. */
export function touchesNight(start: Date, end: Date): boolean {
  if (!(end > start)) return false
  if (end.getTime() - start.getTime() >= 16 * 3600_000) return true   // longer than the 06–22 day
  const istStart = start.getTime() + IST_MS
  const tod = Math.floor((istStart % DAY_MS) / 60_000)                 // minute of the India day
  if (tod >= NIGHT_FROM || tod < NIGHT_TO) return true
  const nextNight = istStart - tod * 60_000 + NIGHT_FROM * 60_000     // 22:00 the same India day
  return end.getTime() + IST_MS > nextNight
}

/** How many India midnights lie between start and end. */
export function midnightsBetween(start: Date, end: Date): number {
  if (!(end > start)) return 0
  return Math.floor((end.getTime() + IST_MS) / DAY_MS) - Math.floor((start.getTime() + IST_MS) / DAY_MS)
}

/**
 * A driver-hire's extras: overtime beyond the booked hours, and — when the
 * ride carries the zone's rates from booking (`hireRates`) — the night,
 * food and overnight charges for the time actually worked (hireStartedAt →
 * hireEndAt once billed, else `now`). Rides booked before those rates existed
 * keep the original arithmetic exactly: overtime at hirePerHour, nothing else.
 */
export function hireExtras(ride: any, now = new Date()): HireExtras {
  const extraHours = Math.max(0, Math.ceil((ride?.hireActualHours || 0) - (ride?.hireTotalHours || 0)))
  const r = ride?.hireRates || {}
  const overtimeRate = Number(r.overtimePerHour) > 0 ? Number(r.overtimePerHour) : (ride?.hirePerHour || 0)
  const extraCharge = extraHours * overtimeRate
  let nightCharge = 0, foodCharge = 0, overnightCharge = 0
  if (ride?.hireStartedAt) {
    const start = new Date(ride.hireStartedAt)
    // hireEndAt holds the rider's PLANNED end until the hire is billed.
    const end = ride.hirePhase === 'completed' && ride.hireEndAt ? new Date(ride.hireEndAt) : now
    const hours = Math.max(0, (end.getTime() - start.getTime()) / 3600_000)
    if (Number(r.nightCharge) > 0 && touchesNight(start, end)) nightCharge = Math.round(Number(r.nightCharge))
    if (Number(r.foodPerDay) > 0 && hours >= 8) foodCharge = Math.ceil(hours / 24) * Math.round(Number(r.foodPerDay))
    if (Number(r.overnightCharge) > 0) overnightCharge = midnightsBetween(start, end) * Math.round(Number(r.overnightCharge))
  }
  return { extraHours, extraCharge, nightCharge, foodCharge, overnightCharge, total: extraCharge + nightCharge + foodCharge + overnightCharge }
}

/**
 * A hire pricing row's rate for the trip type: a round trip uses the admin's
 * round-trip per-hour rate and base fare when set (above 0), else the one-way
 * ones. Used by /fare/estimate (the signed quote) and /rides/book (an
 * unsigned old-app booking), so both price a round trip the same way.
 */
export function hireRates(row: any, roundTrip: boolean): { perHour: number; base: number } {
  const n = (v: any) => (Number.isFinite(Number(v)) && Number(v) > 0 ? Number(v) : 0)
  const perHour = n(row?.perHour), base = n(row?.baseFare)
  if (!roundTrip) return { perHour, base }
  return { perHour: n(row?.rtPerHour) || perHour, base: n(row?.rtBaseFare) || base }
}
