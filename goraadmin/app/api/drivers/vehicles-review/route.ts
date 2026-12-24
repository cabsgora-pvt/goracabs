export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { guardAdmin } from '@/lib/admin-guard'
import { parsePaging } from '@/lib/list-params'
import { pendingVehicles } from '@/lib/vehicle-review'

// GET ?page=&limit= → vehicles captains added in the app that wait for an
// admin to check their documents (lib/vehicle-review), longest waiting first:
// { rows: [{ driverId, driverName, driverPhone, zoneName, vehicleId,
//   registrationNumber, vehicleTypeName, model, year, documents, submittedAt }], total }
// Approve / reject: POST /api/drivers/{driverId}/vehicles/{vehicleId}/review.
export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const { page, limit, skip } = parsePaging(new URL(req.url).searchParams)
    const { total, rows } = await pendingVehicles(limit, skip)
    return NextResponse.json({ rows, total, page, limit }, { headers: { 'Cache-Control': 'no-store' } })
  } catch (e: any) {
    console.error('[api/drivers/vehicles-review]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
