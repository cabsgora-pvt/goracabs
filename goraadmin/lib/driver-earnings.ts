// ─────────────────────────────────────────────────────────────────────────────
// The driver's earnings by IST day (GET /api/rides/driver/earnings): moved here
// unchanged from that route so the monthly statement (lib/earnings-statement)
// adds up its numbers with the very same code as the Earnings screen.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import Transaction from '@/models/Transaction'
import { DRIVER_RIDE_FIELDS } from '@/lib/driver-ride-fields'

// ── Additive (driver app 1.5.1): IST day buckets with the money split ──
// Every completed ride counts on the IST day of its completedAt. Per bucket:
// earning (driverEarning), what came from cash vs online/wallet rides, the
// commission Gora took (commissionAmount) and tips.
export const IST_MS = 5.5 * 60 * 60 * 1000
export type Bucket = { earning: number; rides: number; cash: number; online: number; commission: number; tips: number; distanceKm: number; durationMin: number }
export const emptyBucket = (): Bucket => ({ earning: 0, rides: 0, cash: 0, online: 0, commission: 0, tips: 0, distanceKm: 0, durationMin: 0 })
export function addInto(a: Bucket, b: Bucket) {
  for (const k of Object.keys(a) as (keyof Bucket)[]) a[k] += b[k]
}
export const rounded = (b: Bucket): Bucket => ({
  earning: Math.round(b.earning), rides: b.rides, cash: Math.round(b.cash), online: Math.round(b.online),
  commission: Math.round(b.commission), tips: Math.round(b.tips),
  distanceKm: Math.round(b.distanceKm * 10) / 10, durationMin: Math.round(b.durationMin),
})
/** 'YYYY-MM-DD' of the IST day `days` before `now`'s IST day. */
export function istDay(now: Date, days = 0): string {
  const ist = new Date(now.getTime() + IST_MS)
  ist.setUTCDate(ist.getUTCDate() - days)
  return ist.toISOString().slice(0, 10)
}

export async function istBreakdown(driverId: string, now: Date) {
  const ist = new Date(now.getTime() + IST_MS)
  const yearStartIst = Date.UTC(ist.getUTCFullYear(), 0, 1)
  const weekStartIst = Date.parse(istDay(now, 6) + 'T00:00:00Z')
  const from = new Date(Math.min(yearStartIst, weekStartIst) - IST_MS)
  const rows: any[] = await Ride.aggregate([
    { $match: { driverId: new mongoose.Types.ObjectId(driverId), status: 'completed', completedAt: { $gte: from } } },
    { $group: {
      _id: { $dateToString: { format: '%Y-%m-%d', date: '$completedAt', timezone: '+05:30' } },
      earning: { $sum: { $ifNull: ['$driverEarning', 0] } },
      rides: { $sum: 1 },
      cash: { $sum: { $cond: [{ $eq: ['$paymentMode', 'cash'] }, { $ifNull: ['$driverEarning', 0] }, 0] } },
      online: { $sum: { $cond: [{ $ne: ['$paymentMode', 'cash'] }, { $ifNull: ['$driverEarning', 0] }, 0] } },
      commission: { $sum: { $ifNull: ['$commissionAmount', 0] } },
      tips: { $sum: { $ifNull: ['$tip', 0] } },
      distanceKm: { $sum: { $ifNull: ['$distance', 0] } },
      durationMin: { $sum: { $ifNull: ['$duration', 0] } },
    } },
  ])
  const byDay = new Map<string, Bucket>()
  for (const r of rows) {
    const { _id, ...b } = r
    byDay.set(String(_id), { ...emptyBucket(), ...b })
  }
  const days = []
  for (let i = 6; i >= 0; i--) {
    const d = istDay(now, i)
    days.push({ date: d, ...rounded(byDay.get(d) || emptyBucket()) })
  }
  const year = ist.getUTCFullYear()
  const months = []
  for (let m = 1; m <= ist.getUTCMonth() + 1; m++) {
    const prefix = `${year}-${String(m).padStart(2, '0')}-`
    const b = emptyBucket()
    byDay.forEach((v, k) => { if (k.startsWith(prefix)) addInto(b, v) })
    months.push({ month: m, year, ...rounded(b) })
  }
  const today = rounded(byDay.get(istDay(now)) || emptyBucket())
  const week = emptyBucket()
  for (let i = 0; i < 7; i++) addInto(week, byDay.get(istDay(now, i)) || emptyBucket())
  return { timezone: 'Asia/Kolkata', today, week: rounded(week), month: months[months.length - 1], days, months }
}

// ── Additive (driver app 1.5.3): any IST day range with its rides ──
// ?from=YYYY-MM-DD&to=YYYY-MM-DD (inclusive, at most RANGE_MAX_DAYS) →
// range: { from, to, totals, days[], rides[], ridesTruncated }. Completed
// rides count on the IST day of completedAt (the same rule as `breakdown`);
// `rides` is newest first, at most RANGE_MAX_RIDES, with the ride-detail
// fields (lib/driver-ride-fields).
// Additive (driver app 1.6.6): each day and the totals also carry
// `incentive` — the incentive rewards paid into the wallet that IST day
// (Transaction 'incentive', lib/incentives.ts), never part of `earning`.
export const RANGE_MAX_DAYS = 366
export const RANGE_MAX_RIDES = 300
export const DAY_RE = /^\d{4}-\d{2}-\d{2}$/

export function rangeOf(fromS: string | null, toS: string | null, now: Date): { from: string; to: string } | { error: string } | null {
  if (!fromS && !toS) return null
  const to = toS || istDay(now)
  const from = fromS || to
  if (!DAY_RE.test(from) || !DAY_RE.test(to) || !Number.isFinite(Date.parse(from)) || !Number.isFinite(Date.parse(to))) {
    return { error: 'Dates must look like 2026-11-27' }
  }
  if (from > to) return { error: 'The start date is after the end date' }
  const days = Math.round((Date.parse(to) - Date.parse(from)) / 86400000) + 1
  if (days > RANGE_MAX_DAYS) return { error: `Pick at most ${RANGE_MAX_DAYS} days` }
  return { from, to }
}

export async function istRange(driverId: string, from: string, to: string) {
  const start = new Date(Date.parse(from + 'T00:00:00Z') - IST_MS)
  const end = new Date(Date.parse(to + 'T00:00:00Z') + 86400000 - IST_MS)
  const match = { driverId: new mongoose.Types.ObjectId(driverId), status: 'completed', completedAt: { $gte: start, $lt: end } }
  const rows: any[] = await Ride.aggregate([
    { $match: match },
    { $group: {
      _id: { $dateToString: { format: '%Y-%m-%d', date: '$completedAt', timezone: '+05:30' } },
      earning: { $sum: { $ifNull: ['$driverEarning', 0] } },
      rides: { $sum: 1 },
      cash: { $sum: { $cond: [{ $eq: ['$paymentMode', 'cash'] }, { $ifNull: ['$driverEarning', 0] }, 0] } },
      online: { $sum: { $cond: [{ $ne: ['$paymentMode', 'cash'] }, { $ifNull: ['$driverEarning', 0] }, 0] } },
      commission: { $sum: { $ifNull: ['$commissionAmount', 0] } },
      tips: { $sum: { $ifNull: ['$tip', 0] } },
      distanceKm: { $sum: { $ifNull: ['$distance', 0] } },
      durationMin: { $sum: { $ifNull: ['$duration', 0] } },
    } },
  ])
  const byDay = new Map<string, Bucket>()
  for (const r of rows) { const { _id, ...b } = r; byDay.set(String(_id), { ...emptyBucket(), ...b }) }
  const incRows: any[] = await Transaction.aggregate([
    { $match: { driverId: new mongoose.Types.ObjectId(driverId), type: 'incentive', createdAt: { $gte: start, $lt: end } } },
    { $group: {
      _id: { $dateToString: { format: '%Y-%m-%d', date: '$createdAt', timezone: '+05:30' } },
      incentive: { $sum: { $ifNull: ['$amount', 0] } },
    } },
  ])
  const incByDay = new Map<string, number>(incRows.map(r => [String(r._id), Number(r.incentive) || 0]))
  const totals = emptyBucket()
  let incentiveTotal = 0
  const days: any[] = []
  for (let t = Date.parse(from + 'T00:00:00Z'); t <= Date.parse(to + 'T00:00:00Z'); t += 86400000) {
    const d = new Date(t).toISOString().slice(0, 10)
    const b = byDay.get(d) || emptyBucket()
    addInto(totals, b)
    const incentive = incByDay.get(d) || 0
    incentiveTotal += incentive
    days.push({ date: d, ...rounded(b), incentive: Math.round(incentive) })
  }
  const list: any[] = await Ride.find(match).sort({ completedAt: -1 }).limit(RANGE_MAX_RIDES + 1)
    .select(DRIVER_RIDE_FIELDS).lean()
  const ridesTruncated = list.length > RANGE_MAX_RIDES
  const rides = list.slice(0, RANGE_MAX_RIDES).map(({ riderId, ...r }) => r)
  return { from, to, timezone: 'Asia/Kolkata', totals: { ...rounded(totals), incentive: Math.round(incentiveTotal) }, days, rides, ridesTruncated }
}
