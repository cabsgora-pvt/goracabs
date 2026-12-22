// ─────────────────────────────────────────────────────────────────────────────
// D8 (batch 2026-12-16): a daily limit on driver cancels.
//
// settings.drivers.maxCancelsPerDay (0 = off, the default). A driver who has
// cancelled that many rides today (IST calendar day) is taken offline, is not
// offered rides, and cannot go online again until the next IST day.
//
// A driver cancel is recorded one of two ways, never both for one cancel:
//   • the ride itself: status 'cancelled', cancelledBy 'driver', driverId,
//     cancelledAt (rides cancelled before that field existed: updatedAt —
//     lib/finance cancelledInWindow);
//   • a driverCancels[] entry {driverId, by:'driver', at} when the cancel sent
//     the ride back to dispatch (lib/redispatch).
// Demo (Play review) drivers are never limited.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import { safetySettings } from './safety-settings'
import { istMidnight, IST_MS, cancelledInWindow } from './finance'

export const CANCEL_LIMIT = 'CANCEL_LIMIT'

/** Today's IST calendar day as 'YYYY-MM-DD'. */
export function istYmd(nowMs = Date.now()): string {
  return new Date(nowMs + IST_MS).toISOString().slice(0, 10)
}

/** How many rides this driver cancelled since IST midnight today. */
export async function driverCancelsToday(driverId: any, nowMs = Date.now()): Promise<number> {
  if (!driverId || !mongoose.isValidObjectId(String(driverId))) return 0
  const id = new mongoose.Types.ObjectId(String(driverId))
  const sid = String(driverId)   // driverCancels[].driverId is stored as a String
  const since = istMidnight(0, nowMs)
  const [direct, redispatched] = await Promise.all([
    Ride.countDocuments({ driverId: id, status: 'cancelled', cancelledBy: 'driver', ...cancelledInWindow({ $gte: since }) }),
    Ride.aggregate([
      { $match: { driverCancels: { $elemMatch: { driverId: sid, by: 'driver', at: { $gte: since } } } } },
      { $unwind: '$driverCancels' },
      { $match: { 'driverCancels.driverId': sid, 'driverCancels.by': 'driver', 'driverCancels.at': { $gte: since } } },
      { $count: 'n' },
    ]),
  ])
  return direct + (redispatched[0]?.n || 0)
}

export function cancelLimitMessage(count: number, limit: number): string {
  return `You cancelled ${count} ride${count === 1 ? '' : 's'} today. The daily limit is ${limit}. You can go online again tomorrow.`
}

/**
 * The go-online refusal for a driver at or over today's limit, else null.
 * Stamps cancelBlockedDay so dispatch skips the driver for the rest of the day.
 */
export async function cancelLimitRefusal(driverId: any, nowMs = Date.now()):
  Promise<{ error: string; code: string; cancelsToday: number; limit: number } | null> {
  const limit = (await safetySettings()).drivers.maxCancelsPerDay
  if (!limit) return null
  const d: any = await Driver.findById(driverId).select('isDemo cancelBlockedDay').lean()
  if (!d || d.isDemo === true) return null
  const n = await driverCancelsToday(driverId, nowMs)
  const day = istYmd(nowMs)
  if (n < limit) {
    // The admin raised the limit since the block: lift it.
    if (d.cancelBlockedDay === day) await Driver.updateOne({ _id: d._id }, { $unset: { cancelBlockedDay: 1 } })
    return null
  }
  if (d.cancelBlockedDay !== day) await Driver.updateOne({ _id: d._id }, { $set: { cancelBlockedDay: day } })
  return { error: cancelLimitMessage(n, limit), code: CANCEL_LIMIT, cancelsToday: n, limit }
}

/**
 * After a driver cancel: at the limit → offline now and blocked for the day.
 * Returns the refusal (for the push / response) or null.
 */
export async function enforceCancelLimit(driverId: any, nowMs = Date.now()) {
  const r = await cancelLimitRefusal(driverId, nowMs)
  if (r) await Driver.updateOne({ _id: driverId, isOnline: true }, { $set: { isOnline: false } })
  return r
}
