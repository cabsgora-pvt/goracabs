export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
// IST day buckets (`breakdown`) and any IST day range (`range`): lib/driver-earnings.
import { IST_MS, istDay, istBreakdown, rangeOf, istRange } from '@/lib/driver-earnings'

export async function OPTIONS() { return corsOptions() }

const DAY = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
function fmtDur(mins: number) {
  if (mins <= 0) return '—'
  const h = Math.floor(mins / 60), m = Math.round(mins % 60)
  return h > 0 ? `${h}h ${m}m` : `${m}m`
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
