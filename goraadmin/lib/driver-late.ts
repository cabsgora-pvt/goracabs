// ─────────────────────────────────────────────────────────────────────────────
// Is the driver of an ACCEPTED ride late (or unreachable)?
//
// One rule, used by
//   • POST /rides/:id/report-issue 'driver_unreachable' — a fee-free automatic
//     cancel only when the driver is late; otherwise the report is recorded
//     for support and the rider is told the driver is on the way;
//   • lib/cancel-fee — a rider cancelling an accepted ride whose driver is
//     late pays no cancellation fee (the GET /rides/:id/cancel-fee preview
//     shows the same).
//
// Late = status 'accepted' (not yet at the pickup) AND either
//   • the driver's app has sent no location for DRIVER_SILENT_MS (2 min), or
//   • now is past the pickup promised at accept: acceptedAt + the ETA told to
//     the rider (ride.predictedEtaMin) + LATE_GRACE_MIN (5 min); when no ETA
//     was recorded, acceptedAt + LATE_NO_ETA_MIN (15 min).
// A ride booked for later is measured from its due time instead (the driver
// is expected AT the pickup then; due + 5 min, or the accept-time rule above
// if that is later), and its driver's location
// only counts from 30 min before it is due — nobody is late for a trip that
// is hours away.
// ─────────────────────────────────────────────────────────────────────────────
import Driver from '@/models/Driver'

export const DRIVER_SILENT_MS = 2 * 60_000
export const LATE_GRACE_MIN = 5
export const LATE_NO_ETA_MIN = 15
/** A booked-for-later ride's driver should be on the move from this long before it is due. */
export const SCHEDULED_MOVE_BEFORE_MS = 30 * 60_000

export type Lateness = {
  late: boolean
  why?: 'no_location' | 'past_eta'
  /** When the driver counts as late (whatever their location). */
  lateAt?: Date
  /** Minutes until the pickup promised at accept (≥ 1), when one was recorded. */
  etaMin?: number
}

/** When a ride is due: the latest of createdAt and any scheduled start (as lib/dispatch rideDueAt). */
function dueAtMs(ride: any): number {
  let t = ride?.createdAt ? new Date(ride.createdAt).getTime() : 0
  for (const f of ['scheduledAt', 'departureAt', 'hireStartAt']) {
    const v = ride?.[f] ? new Date(ride[f]).getTime() : NaN
    if (Number.isFinite(v) && v > t) t = v
  }
  return t
}

/** Ride fields driverLateness reads (for routes that select). */
export const LATENESS_FIELDS = 'status driverId acceptedAt predictedEtaMin createdAt scheduledAt departureAt hireStartAt'

export async function driverLateness(ride: any, now: Date = new Date()): Promise<Lateness> {
  if (!ride || ride.status !== 'accepted' || !ride.driverId || !ride.acceptedAt) return { late: false }
  const t = now.getTime()
  const accepted = new Date(ride.acceptedAt).getTime()
  if (!Number.isFinite(accepted)) return { late: false }
  const due = dueAtMs(ride)
  const later = due > accepted
  const eta = Number(ride.predictedEtaMin)
  const knownEta = ride.predictedEtaMin != null && Number.isFinite(eta) && eta >= 0
  const byAccept = accepted + (knownEta ? eta + LATE_GRACE_MIN : LATE_NO_ETA_MIN) * 60_000
  // A ride for later accepted only minutes before it is due still gets the
  // time the driver needs to get there.
  const lateAtMs = later ? Math.max(due + LATE_GRACE_MIN * 60_000, byAccept) : byAccept
  const lateAt = new Date(lateAtMs)

  if (!later || t >= due - SCHEDULED_MOVE_BEFORE_MS) {
    const d: any = await Driver.findById(ride.driverId).select('locationUpdatedAt').lean()
    const seen = d?.locationUpdatedAt ? new Date(d.locationUpdatedAt).getTime() : 0
    if (!seen || t - seen > DRIVER_SILENT_MS) return { late: true, why: 'no_location', lateAt }
  }
  if (t > lateAtMs) return { late: true, why: 'past_eta', lateAt }
  const etaMin = knownEta && !later ? Math.max(1, Math.ceil((accepted + eta * 60_000 - t) / 60_000)) : undefined
  return { late: false, lateAt, ...(etaMin != null ? { etaMin } : {}) }
}
