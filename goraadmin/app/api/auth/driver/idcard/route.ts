export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { expiryDay } from '@/lib/doc-expiry'
import { captainIdOf } from '@/lib/captain-id'

export async function OPTIONS() { return corsOptions() }

// GET /api/auth/driver/idcard → Gora Captain ID card data (+ generated Gora ID)
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()

    const driver: any = await Driver.findById(payload.id)
    if (!driver) return withCors({ error: 'Driver not found' }, 404)

    // Lazily assign a stable sequential serial number
    if (!driver.serialNo) {
      const top: any = await Driver.findOne({ serialNo: { $exists: true, $ne: null } })
        .sort({ serialNo: -1 }).select('serialNo').lean()
      driver.serialNo = ((top?.serialNo as number) || 0) + 1
      await driver.save()
    }

    const vehicleNo = (driver.vehicleRegistrationNumber || driver.vehicleNumber || '').toString()
    const city = (driver.zoneName || driver.state || '').toString()
    // Simple Captain ID (client ask, Dec 2026): GC- and the driver's serial,
    // six digits — "GC-000123". It was GC-<plate>-<zone>-<serial>, which
    // changed with the vehicle and the zone.
    const goraId = captainIdOf(driver.serialNo)

    // The card holds while the driver's papers do: valid till the earliest
    // expiry date among their documents (licence, insurance, permit …).
    // null = no document carries an expiry date. The app stores dd-MM-yyyy,
    // admin inputs yyyy-MM-dd (lib/doc-expiry expiryDay reads both).
    let validTill: string | null = null, validTillDoc = ''
    for (const d of (driver.documents || []) as any[]) {
      const e = expiryDay(d?.expiryDate)
      if (!e) continue
      if (!validTill || e < validTill) { validTill = e; validTillDoc = String(d.name || d.type || '') }
    }

    return withCors({
      goraId,
      // Driver app 1.5.3: vehicle, zone and validity on the card.
      vehicleType: String(driver.selectedVehicleTypeName || driver.vehicleType || ''),
      vehicleModel: String(driver.vehicleModel || ''),
      zone: String(driver.zoneName || ''),
      validTill,
      validTillDoc,
      approved: driver.status === 'approved',
      name: driver.name || 'Driver',
      profilePicUrl: driver.profilePicUrl || '',
      joiningDate: driver.createdAt,
      city,
      mobile: driver.phone || '',
      vehicleNumber: vehicleNo,
      status: driver.status || 'pending',
      // Hire a Driver account: no vehicle rows on the card.
      driverOnly: !!driver.driverOnly,
    })
  } catch (e: any) {
    console.error('[api/auth/driver/idcard]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
