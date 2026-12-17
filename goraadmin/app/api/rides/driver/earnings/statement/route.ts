export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { buildStatement, statementMonths, statementRange } from '@/lib/earnings-statement'

export async function OPTIONS() { return corsOptions() }

// GET /api/rides/driver/earnings/statement             → { months: ['2026-12', …] } (last 12, newest first)
// GET /api/rides/driver/earnings/statement?month=2026-11 → that IST month's statement (lib/earnings-statement):
//   { month, from, to, timezone, generatedAt, captain {name, captainId, vehicleNumber, vehicleType, zone},
//     summary {rides, distanceKm, durationMin, grossFares, fares, tips, tolls, parking, commission,
//              rideEarnings, cash, online, incentives, totalEarnings, captainPass, netEarnings, outstationTolls},
//     services [{service, rides, grossFares, commission, tips, tolls, parking, earnings, cash, online, distanceKm, outstationTolls}],
//     captainPasses [{planName, price, gst, total, paidVia, days, at}],
//     wallet {credits, debits, net, withdrawals, lines [{type, label, credit, debit, count}]},
//     days [{date, rides, earnings, commission, tips, cash, online, incentive}] }
// Read-only. The driver's own figures only (signed-in, live session).
export async function GET(req: NextRequest) {
  try {
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const now = new Date()
    const month = req.nextUrl.searchParams.get('month')
    if (!month) return withCors({ months: statementMonths(now) })
    const range = statementRange(month, now)
    if ('error' in range) return withCors({ error: range.error, code: 'BAD_MONTH' }, 400)
    await connectDB()
    const driver: any = await Driver.findById(act.id)
      .select('name serialNo vehicleRegistrationNumber vehicleNumber selectedVehicleTypeName vehicleType zoneName').lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    return withCors(await buildStatement(driver, range.month, now))
  } catch (e: any) {
    console.error('[api/rides/driver/earnings/statement]', e)
    return withCors({ error: 'Could not make the statement' }, 500)
  }
}
