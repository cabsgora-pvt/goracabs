// Waiting at a multi-stop ride's stop (B9, POST /rides/:id/stop).
//
// A stop marked reached WITH the driver's location is "near tracked": every
// stored location ping of the driver while they wait there and are within
// STOP_NEAR_M of it moves the stop's lastNearAt forward. When the driver
// resumes from far away (they drove off and tapped "resume" later), the wait
// is billed only up to lastNearAt + STOP_NEAR_PING_MS, not until the tap. A
// driver who stays near the stop is billed exactly as before.
import Ride from '@/models/Ride'
import { distanceKm } from './geo'

/** Within this of the stop counts as "at the stop" (metres; the same 250 m as marking it reached). */
export const STOP_NEAR_M = 250
/** One location ping interval: the slowest regular ping of the captain app (15 s). */
export const STOP_NEAR_PING_MS = 15_000

/** A stored location ping of `driverId`: keep the waiting stop's lastNearAt. */
export async function trackStopNear(driverId: string, lat: number, lng: number, now: Date = new Date()): Promise<boolean> {
  const ride: any = await Ride.findOne({ driverId, status: 'ongoing', isWaitingAtStop: true }).select('_id stops').lean()
  if (!ride || !Array.isArray(ride.stops)) return false
  const i = ride.stops.findIndex((s: any) => s && s.reachedAt && !s.done && s.nearTracked === true)
  if (i < 0) return false
  const s = ride.stops[i]
  if (typeof s.lat !== 'number' || typeof s.lng !== 'number') return false
  if (distanceKm({ lat, lng }, { lat: s.lat, lng: s.lng }) * 1000 > STOP_NEAR_M) return false
  // `$type: 'date'`, not `$ne: null`: on a path with an array index MongoDB
  // also reads the index as a field of every element (missing there = null),
  // so `stops.0.reachedAt: { $ne: null }` never matches.
  const res = await Ride.updateOne(
    { _id: ride._id, status: 'ongoing', [`stops.${i}.done`]: { $ne: true }, [`stops.${i}.reachedAt`]: { $type: 'date' } },
    { $max: { [`stops.${i}.lastNearAt`]: now } },
  )
  return res.modifiedCount > 0
}

/**
 * When a stop's billed wait ends, as epoch ms: `nowMs`, unless the stop is near
 * tracked and every fresh fix of the driver (`fixDistancesM`, metres from the
 * stop) is farther than STOP_NEAR_M — then lastNearAt (or the wait's start)
 * plus one ping interval, never before the wait started nor after now.
 */
export function stopWaitEndMs(stop: any, fixDistancesM: number[], nowMs: number): number {
  if (!stop?.nearTracked || stop.reachedNoFix || !stop.waitStartedAt || !fixDistancesM.length) return nowMs
  if (Math.min(...fixDistancesM) <= STOP_NEAR_M) return nowMs
  const started = new Date(stop.waitStartedAt).getTime()
  const lastNear = stop.lastNearAt ? new Date(stop.lastNearAt).getTime() : started
  return Math.max(started, Math.min(nowMs, lastNear + STOP_NEAR_PING_MS))
}
