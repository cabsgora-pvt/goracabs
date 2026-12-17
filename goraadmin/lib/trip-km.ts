import Ride from '@/models/Ride'
import { distanceKm } from './geo'
import { tripStepKm, maxTripKm } from './round-trip'

// ─────────────────────────────────────────────────────────────────────────────
// Round trip km counter (batch C3). /api/auth/driver/location calls this after
// it STORED a new fix — at most one per GEO_GUARD.STORE_EVERY_MS per driver,
// teleports and fake-GPS fixes already refused — with the driver's previous
// stored fix. The step between the two is added to the driver's ONGOING
// outstation round trip that has an included km (booked with a signed quote
// that carried one), so the end of the trip can bill the km above it
// (lib/round-trip roundTripExtra, lib/settlement completeRide).
//
// The km come from the server's own stored fixes, never from a number the
// app sends. Only steps that START after the trip started count, and the
// total is capped at MAX_TRIP_KMPH × the hours since the start.
// ─────────────────────────────────────────────────────────────────────────────

type Fix = { currentLat?: number | null; currentLng?: number | null; locationUpdatedAt?: Date | string | null }

/** The km this step adds, or 0 when it must not count. Pure (tested). */
export function roundTripStep(prev: Fix | null | undefined, lat: number, lng: number, now: Date, startedAt: Date | string | null | undefined): number {
  if (!prev || prev.currentLat == null || prev.currentLng == null || !prev.locationUpdatedAt || !startedAt) return 0
  const prevAt = new Date(prev.locationUpdatedAt).getTime()
  const start = new Date(startedAt).getTime()
  if (!Number.isFinite(prevAt) || !Number.isFinite(start) || prevAt < start || now.getTime() <= prevAt) return 0
  const straight = distanceKm({ lat: Number(prev.currentLat), lng: Number(prev.currentLng) }, { lat, lng })
  return tripStepKm(straight, now.getTime() - prevAt)
}

export async function trackRoundTripKm(driverId: string, prev: Fix | null | undefined, lat: number, lng: number, now: Date = new Date()): Promise<void> {
  if (!prev || prev.currentLat == null || !prev.locationUpdatedAt) return
  const ride: any = await Ride.findOne({
    driverId, status: 'ongoing', service: 'outstation', tripType: 'round_trip', rtIncludedKm: { $gt: 0 },
  }).select('_id startedAt').lean()
  if (!ride?.startedAt) return
  const step = roundTripStep(prev, lat, lng, now, ride.startedAt)
  if (!(step > 0)) return
  const cap = maxTripKm(now.getTime() - new Date(ride.startedAt).getTime())
  // One atomic pipeline update: concurrent steps (each from a different stored
  // fix) all add up, and the cap holds whatever the order.
  await Ride.collection.updateOne(
    { _id: ride._id, status: 'ongoing' },
    [{ $set: {
      rtGpsKm: { $round: [{ $min: [cap, { $add: [{ $ifNull: ['$rtGpsKm', 0] }, step] }] }, 6] },
      rtGpsAt: now,
    } }],
  )
}
