export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { istMidnight } from '@/lib/finance'

export async function OPTIONS() { return corsOptions() }

// GET /api/rides/driver/summary → today's + week's earnings, rides, distance
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()

    // India days (IST), like /rides/driver/earnings — the server's own clock
    // (UTC on the VPS) put 00:00–05:30 IST rides on "yesterday".
    const now = Date.now()
    const todayStart = istMidnight(0, now)
    const weekStart = istMidnight(6, now) // last 7 days (incl today)

    const rides = await Ride.find({
      driverId: payload.id, status: 'completed',
      completedAt: { $gte: weekStart },
    }).select('driverEarning distance completedAt').lean() as any[]

    let today = 0, week = 0, todayRides = 0, todayDistance = 0
    for (const r of rides) {
      const earn = r.driverEarning || 0
      week += earn
      if (r.completedAt && new Date(r.completedAt) >= todayStart) {
        today += earn
        todayRides += 1
        todayDistance += r.distance || 0
      }
    }

    const driver: any = await Driver.findById(payload.id).select('totalRides totalEarnings').lean()

    return withCors({
      today: Math.round(today),
      week: Math.round(week),
      todayRides,
      todayDistance: Math.round(todayDistance),
      totalRides: driver?.totalRides || 0,
      totalEarnings: Math.round(driver?.totalEarnings || 0),
    })
  } catch (e: any) {
    console.error('[api/rides/driver/summary]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
