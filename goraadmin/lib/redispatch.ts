// ─────────────────────────────────────────────────────────────────────────────
// Re-dispatch after a driver drops a ride (fix round s2, C5 + C1).
//
// A driver who cancels an accepted / arrived ride (and a driver whose pickup
// face check comes back a mismatch) no longer ends the rider's booking: the
// ride goes back to 'pending' and dispatch finds another driver.
//
//   • driver fields unset, the driver added to rejectedBy (never offered it
//     again), the offer ladder reset, reassignCount + 1, one driverCancels
//     entry { driverId, at, reason, by, fromStatus, noted };
//   • prepaid money, coupon, tip, fare, OTP and its attempt counters stay as
//     they are (nothing is refunded — the ride is still on);
//   • a ride booked for later keeps its time and goes back to the scheduled
//     ladder (it starts SCHEDULE_LEAD_MIN before it is due);
//   • nobody found → the normal "No driver found" close (its 3-minute timer
//     counts from redispatchedAt), with its refunds;
//   • the rider is told "Your captain cancelled. Finding you another captain."
//
// Penalties stay identical: a `by: 'driver'` entry counts once on the driver's
// dispatchStats.cancels, exactly like a cancelled ride did (noteRedispatchCancels;
// lib/dispatch sweepDriverCancels is the backstop). A face mismatch is
// `by: 'system'` and is never counted (it never was).
//
// NOT re-dispatched (the caller falls back to the old cancel):
//   • settings.dispatch.redispatchOnDriverCancel off (driver cancels only);
//   • reassignCount already MAX_REASSIGN (3);
//   • a split-fare share already paid (that money went to this driver);
//   • the rider reported the driver unreachable (report-issue is cancelling it).
// ─────────────────────────────────────────────────────────────────────────────
import Ride from '@/models/Ride'
import { pushToUserAsync } from './push'
import { riderMsg } from './rider-i18n'
import { safetySettings } from './safety-settings'

export const MAX_REASSIGN = 3

export type RedispatchOutcome =
  | { reassigned: true; ride: any }
  | { reassigned: false; why: 'not_live' | 'not_driver' | 'setting_off' | 'max_reassign' | 'split_paid' | 'unreachable' | 'changed' }

const UNSET_ON_REDISPATCH = [
  'acceptedAt', 'arrivedAt', 'offeredAt', 'offerExpiresAt', 'offerEtaMin',
  'predictedEtaMin', 'pickupCrowKm', 'etaMinPerKm', 'etaFactorSource', 'etaPredictedAt',
  'actualPickupMin', 'etaErrorMin', 'observedMinPerKm',
  'faceVerifyDueAt', 'arrivedFarKm', 'arrivedUnverified',
  // B16: the trip the cancelling captain would have finished first (batch
  // D11) is theirs, not the next captain's.
  'afterRideId',
]

/**
 * Sends the ride back to dispatch. `by` 'driver' = the driver cancelled
 * (subject to the switch), 'system' = a pickup face mismatch.
 */
export async function redispatchRide(
  rideId: any,
  driverId: any,
  opts: { by: 'driver' | 'system'; reason: string },
): Promise<RedispatchOutcome> {
  const ride: any = await Ride.findById(rideId).lean()
  if (!ride || !['accepted', 'arrived'].includes(ride.status)) return { reassigned: false, why: 'not_live' }
  if (!ride.driverId || String(ride.driverId) !== String(driverId)) return { reassigned: false, why: 'not_driver' }
  if (opts.by === 'driver' && !(await safetySettings()).dispatch.redispatchOnDriverCancel) return { reassigned: false, why: 'setting_off' }
  if ((Number(ride.reassignCount) || 0) >= MAX_REASSIGN) return { reassigned: false, why: 'max_reassign' }
  if ((ride.splitRequests || []).some((s: any) => s?.status === 'paid')) return { reassigned: false, why: 'split_paid' }
  if (ride.unreachableCancelAt) return { reassigned: false, why: 'unreachable' }

  // Lazy imports: lib/dispatch imports lib/refunds, which the cancel path uses.
  const { rideLadderOpen, offerNext } = await import('./dispatch')
  const now = new Date()
  const ladderOpen = rideLadderOpen(ride, now)
  const entry = {
    driverId: String(driverId), at: now, reason: String(opts.reason || '').slice(0, 200),
    by: opts.by, fromStatus: ride.status,
    // A face mismatch is never a driver cancel on their record.
    noted: opts.by === 'system',
  }
  const set: Record<string, any> = {
    status: 'pending', driverId: null, driverName: null, driverPhone: null,
    offeredTo: null, offerRound: 0, offeredHistory: [],
    redispatchedAt: now,
    // An instant ride (or one already inside its lead time) restarts its
    // ladder now; a ride booked for later waits for activateScheduledRides.
    dispatchActivatedAt: ladderOpen ? now : null,
    faceVerifyTriggered: false,
  }
  if (ride.outstationPhase === 'driver_arriving') set.outstationPhase = 'pickup_pending'
  const updated: any = await Ride.findOneAndUpdate(
    {
      _id: ride._id, status: ride.status, driverId: ride.driverId, unreachableCancelAt: null,
      'splitRequests.status': { $ne: 'paid' },
      $or: [{ reassignCount: null }, { reassignCount: { $lt: MAX_REASSIGN } }],
    },
    {
      $set: set,
      $unset: Object.fromEntries(UNSET_ON_REDISPATCH.map(k => [k, 1])),
      $addToSet: { rejectedBy: String(driverId) },
      $inc: { reassignCount: 1 },
      $push: { driverCancels: entry },
    },
    { returnDocument: 'after' },
  ).lean()
  if (!updated) return { reassigned: false, why: 'changed' }

  if (opts.by === 'driver') await noteRedispatchCancels(updated._id).catch(() => {})

  pushToUserAsync(updated.riderId, riderMsg({ key: 'redispatch.title' }, { key: 'redispatch.body' }, {
    channelId: 'ride_updates',
    data: { type: 'ride_reassigned', rideId: String(updated._id) },
  }))

  if (ladderOpen) { try { await offerNext(String(updated._id)) } catch (e) { console.error('[redispatch] offer failed', e) } }
  return { reassigned: true, ride: updated }
}

/**
 * Counts each not-yet-noted 'driver' entry of this ride once on that driver
 * (dispatchStats.cancels) — the same count a cancelled ride got. Claimed per
 * entry (noted), so the cancel route and the cron backstop never count twice.
 */
export async function noteRedispatchCancels(rideId: any): Promise<number> {
  const { recordDriverEvent } = await import('./dispatch')
  let n = 0
  for (let i = 0; i < MAX_REASSIGN + 2; i++) {
    const r: any = await Ride.findOne({ _id: rideId }).select('driverCancels').lean()
    const list: any[] = r?.driverCancels || []
    const idx = list.findIndex(e => e && e.by === 'driver' && e.noted !== true)
    if (idx < 0) break
    const e = list[idx]
    const claimed = await Ride.updateOne(
      { _id: rideId, [`driverCancels.${idx}.noted`]: { $ne: true }, [`driverCancels.${idx}.driverId`]: e.driverId, [`driverCancels.${idx}.at`]: e.at },
      { $set: { [`driverCancels.${idx}.noted`]: true } },
    )
    if (claimed.modifiedCount && e.driverId) { await recordDriverEvent(e.driverId, 'cancels'); n++ }
  }
  return n
}

/** Backstop (cron 'driverCancels'): entries a crash left un-noted in the last day. */
export async function sweepRedispatchCancels(limit = 50, now: Date = new Date()): Promise<number> {
  const rows: any[] = await Ride.find({
    driverCancels: { $elemMatch: { by: 'driver', noted: { $ne: true } } },
    updatedAt: { $gte: new Date(now.getTime() - 24 * 3_600_000) },
  }).select('_id').limit(limit).lean()
  let n = 0
  for (const r of rows) { try { n += await noteRedispatchCancels(r._id) } catch { /* next */ } }
  return n
}
