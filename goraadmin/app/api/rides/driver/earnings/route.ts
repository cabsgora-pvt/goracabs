export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import Transaction from '@/models/Transaction'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import mongoose from 'mongoose'
import { DRIVER_RIDE_FIELDS } from '@/lib/driver-ride-fields'

export async function OPTIONS() { return corsOptions() }

const DAY = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
function fmtDur(mins: number) {
  if (mins <= 0) return '—'
  const h = Math.floor(mins / 60), m = Math.round(mins % 60)
  return h > 0 ? `${h}h ${m}m` : `${m}m`
}


// ── Additive (driver app 1.5.1): IST day buckets with the money split ──
// Every completed ride counts on the IST day of its completedAt. Per bucket:
// earning (driverEarning), what came from cash vs online/wallet rides, the
// commission Gora took (commissionAmount) and tips.
const IST_MS = 5.5 * 60 * 60 * 1000
type Bucket = { earning: number; rides: number; cash: number; online: number; commission: number; tips: number; distanceKm: number; durationMin: number }
const emptyBucket = (): Bucket => ({ earning: 0, rides: 0, cash: 0, online: 0, commission: 0, tips: 0, distanceKm: 0, durationMin: 0 })
function addInto(a: Bucket, b: Bucket) {
  for (const k of Object.keys(a) as (keyof Bucket)[]) a[k] += b[k]
}
const rounded = (b: Bucket): Bucket => ({
  earning: Math.round(b.earning), rides: b.rides, cash: Math.round(b.cash), online: Math.round(b.online),
  commission: Math.round(b.commission), tips: Math.round(b.tips),
  distanceKm: Math.round(b.distanceKm * 10) / 10, durationMin: Math.round(b.durationMin),
})
/** 'YYYY-MM-DD' of the IST day `days` before `now`'s IST day. */
function istDay(now: Date, days = 0): string {
  const ist = new Date(now.getTime() + IST_MS)
  ist.setUTCDate(ist.getUTCDate() - days)
  return ist.toISOString().slice(0, 10)
}

async function istBreakdown(driverId: string, now: Date) {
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
const RANGE_MAX_DAYS = 366
const RANGE_MAX_RIDES = 300
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/

function rangeOf(fromS: string | null, toS: string | null, now: Date): { from: string; to: string } | { error: string } | null {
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

async function istRange(driverId: string, from: string, to: string) {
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

// GET /api/rides/driver/earnings?date=YYYY-MM-DD
// Returns the 7-day daily breakdown ending at `date` (default today) + overall summary.
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()

    const now = new Date()
    const range = rangeOf(req.nextUrl.searchParams.get('from'), req.nextUrl.searchParams.get('to'), now)
    if (range && 'error' in range) return withCors({ error: range.error, code: 'BAD_RANGE' }, 400)
    // Days are India days (IST), whatever the server's clock (UTC on the VPS):
    // a ride at 1 AM IST counts on that IST day, not the previous UTC day.
    const dateParam = req.nextUrl.searchParams.get('date')
    const DAY_MS = 86400000
    const istStartOf = (ymd: string) => Date.parse(ymd + 'T00:00:00Z') - IST_MS   // UTC instant of IST midnight
    let endYmd = istDay(now)
    if (dateParam && /^\d{4}-\d{2}-\d{2}$/.test(dateParam) && Number.isFinite(Date.parse(dateParam + 'T00:00:00Z'))) endYmd = dateParam
    else if (dateParam && Number.isFinite(new Date(dateParam).getTime())) endYmd = istDay(new Date(dateParam))
    const windowStart = new Date(istStartOf(endYmd) - 6 * DAY_MS)
    const windowEnd = new Date(istStartOf(endYmd) + DAY_MS) // exclusive

    const windowRides = await Ride.find({
      driverId: payload.id, status: 'completed',
      completedAt: { $gte: windowStart, $lt: windowEnd },
    }).select('driverEarning distance duration completedAt').lean() as any[]

    // 7 day buckets (oldest → newest)
    const daily: any[] = []
    for (let i = 0; i < 7; i++) {
      const dStart = new Date(windowStart.getTime() + i * DAY_MS)
      const dEnd = new Date(dStart.getTime() + DAY_MS)
      let amt = 0, rides = 0, dist = 0, dur = 0
      for (const r of windowRides) {
        const t = new Date(r.completedAt)
        if (t >= dStart && t < dEnd) { amt += r.driverEarning || 0; rides++; dist += r.distance || 0; dur += r.duration || 0 }
      }
      daily.push({
        date: DAY[new Date(dStart.getTime() + IST_MS).getUTCDay()],
        amount: String(Math.round(amt)),
        rides: String(rides),
        distance: `${Math.round(dist)} km`,
        duration: fmtDur(dur),
      })
    }

    // Overall summary — always current (independent of the picked window), IST.
    const todayStart = new Date(istStartOf(istDay(now)))
    const weekStart = new Date(todayStart.getTime() - 6 * DAY_MS)
    const istNow = new Date(now.getTime() + IST_MS)
    const monthStart = new Date(Date.UTC(istNow.getUTCFullYear(), istNow.getUTCMonth(), 1) - IST_MS)
    const earliest = new Date(Math.min(monthStart.getTime(), weekStart.getTime()))
    const recent = await Ride.find({
      driverId: payload.id, status: 'completed', completedAt: { $gte: earliest },
    }).select('driverEarning completedAt').lean() as any[]
    let today = 0, week = 0, month = 0
    for (const r of recent) {
      const t = new Date(r.completedAt); const e = r.driverEarning || 0
      if (t >= todayStart) today += e
      if (t >= weekStart) week += e
      if (t >= monthStart) month += e
    }
    const driver: any = await Driver.findById(payload.id).select('totalRides').lean()

    // Additive: IST buckets with cash / online / commission / tips.
    let breakdown: any = null
    try { breakdown = await istBreakdown(String(payload.id), now) } catch (e) { console.error('[earnings] breakdown failed', e) }

    let rangeOut: any = null
    if (range) rangeOut = await istRange(String(payload.id), range.from, range.to)

    return withCors({
      ...(breakdown ? { breakdown } : {}),
      ...(rangeOut ? { range: rangeOut } : {}),
      daily,
      summary: {
        today: `₹ ${Math.round(today)}`,
        week: `₹ ${Math.round(week)}`,
        month: `₹ ${Math.round(month)}`,
        totalRides: String(driver?.totalRides || 0),
      },
    })
  } catch (e: any) {
    console.error('[api/rides/driver/earnings]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
