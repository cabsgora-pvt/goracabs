export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { guardAdmin } from '@/lib/admin-guard'
import Zone from '@/models/Zone'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import { ETA_CONFIG } from '@/lib/eta'

// A driver who sent no position for this long is left off the map (counted in
// noSignal when still marked online). Between LOCATION_FRESH_MS and this the
// marker is shown faded with "last seen".
const SHOW_MS = 10 * 60_000
// Requests still looking for a driver: only recent ones (an old pending row is
// a stuck request, not a live one), and not scheduled for later.
const PENDING_MS = 30 * 60_000

type DriverStatus = 'free' | 'to_pickup' | 'on_ride'

/** What a driver is doing, from their open ride (none = free). */
function driverStatus(rideStatus: string | undefined): DriverStatus {
  if (rideStatus === 'ongoing') return 'on_ride'
  if (rideStatus === 'accepted' || rideStatus === 'arrived') return 'to_pickup'
  return 'free'
}

// GET /api/admin/live → { zones, drivers, rides, noSignal, at }
// The super admin's live map: every zone's boundary, every driver with a
// recent position (online, or on a ride) and what they are doing, and the
// rides that are open now. Admin-only; refreshed by the page every 10 s.
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  try {
    await connectDB()
    const now = Date.now()
    const shown = new Date(now - SHOW_MS)
    const [zones, rides] = await Promise.all([
      Zone.find({}).select('name isActive polygonPath centerLat centerLng').lean(),
      Ride.find({
        $or: [
          { status: { $in: ['accepted', 'arrived', 'ongoing'] } },
          {
            status: 'pending', createdAt: { $gte: new Date(now - PENDING_MS) },
            $or: [{ scheduledAt: null }, { scheduledAt: { $exists: false } }, { scheduledAt: { $lte: new Date(now + PENDING_MS) } }],
          },
        ],
      }).select('status service vehicleType riderName driverName driverId pickupLat pickupLng dropLat dropLng pickupAddress dropAddress zoneId createdAt')
        .sort({ createdAt: -1 }).limit(1000).lean(),
    ])

    const rideOf = new Map<string, any>()
    for (const r of rides as any[]) if (r.driverId && r.status !== 'pending') rideOf.set(String(r.driverId), r)

    const [online, noSignal] = await Promise.all([
      // Online with a recent fix, plus anyone on an open ride (whatever the toggle says).
      Driver.find({
        currentLat: { $ne: null }, currentLng: { $ne: null }, locationUpdatedAt: { $gte: shown },
        $or: [{ isOnline: true }, { _id: { $in: Array.from(rideOf.keys()) } }],
      }).select('name phone selectedVehicleTypeName vehicleNumber currentLat currentLng currentHeading locationUpdatedAt zoneId zoneName isOnline')
        .limit(3000).lean(),
      Driver.countDocuments({
        isOnline: true, status: 'approved',
        $or: [{ locationUpdatedAt: { $lt: shown } }, { locationUpdatedAt: null }, { currentLat: null }],
      }),
    ])

    const drivers = (online as any[]).map(d => {
      const r = rideOf.get(String(d._id))
      const at = d.locationUpdatedAt ? new Date(d.locationUpdatedAt).getTime() : 0
      return {
        id: String(d._id),
        name: d.name || '',
        phone: d.phone || '',
        vehicleType: d.selectedVehicleTypeName || '',
        plate: d.vehicleNumber || '',
        lat: d.currentLat, lng: d.currentLng,
        heading: Number(d.currentHeading) || 0,
        at: d.locationUpdatedAt || null,
        fresh: now - at <= ETA_CONFIG.LOCATION_FRESH_MS,
        online: !!d.isOnline,
        zoneId: d.zoneId ? String(d.zoneId) : '',
        zoneName: d.zoneName || '',
        status: driverStatus(r?.status),
        rideId: r ? String(r._id) : null,
      }
    })

    const out = (rides as any[]).map(r => ({
      id: String(r._id),
      status: r.status,
      service: r.service || 'taxi',
      vehicleType: r.vehicleType || '',
      riderName: r.riderName || '',
      driverName: r.driverName || '',
      driverId: r.driverId ? String(r.driverId) : null,
      pickup: r.pickupLat != null ? { lat: r.pickupLat, lng: r.pickupLng, address: r.pickupAddress || '' } : null,
      drop: r.dropLat != null ? { lat: r.dropLat, lng: r.dropLng, address: r.dropAddress || '' } : null,
      zoneId: r.zoneId ? String(r.zoneId) : '',
      createdAt: r.createdAt,
    }))

    return NextResponse.json({
      zones: (zones as any[]).map(z => ({
        id: String(z._id), name: z.name || '', isActive: z.isActive !== false,
        polygonPath: z.polygonPath || [], centerLat: z.centerLat, centerLng: z.centerLng,
      })),
      drivers, rides: out, noSignal, at: new Date(),
    })
  } catch (e: any) {
    console.error('[admin/live]', e?.message)
    return NextResponse.json({ error: 'Server error' }, { status: 500 })
  }
}
