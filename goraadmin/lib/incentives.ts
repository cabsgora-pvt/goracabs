// ─────────────────────────────────────────────────────────────────────────────
// Driver incentives (Admin → Incentives): each active rule's progress for a
// driver, and the automatic payout. When a completed ride takes a driver to a
// rule's target, the reward goes to their wallet at once — once per rule per
// period (models/IncentivePayout's unique index), as a Transaction 'incentive'.
// ─────────────────────────────────────────────────────────────────────────────
import IncentiveRule from '@/models/IncentiveRule'
import IncentivePayout from '@/models/IncentivePayout'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import Transaction from '@/models/Transaction'
import { istParts } from './eta'

const IST_OFFSET_MS = 5.5 * 60 * 60 * 1000

/** Start of the current day/week/month in IST, as a UTC Date. */
export function periodStart(period: string, now = new Date()): Date {
  const ist = new Date(now.getTime() + IST_OFFSET_MS)
  const y = ist.getUTCFullYear(), m = ist.getUTCMonth(), d = ist.getUTCDate()
  let startIst: Date
  if (period === 'month') startIst = new Date(Date.UTC(y, m, 1))
  else if (period === 'week') startIst = new Date(Date.UTC(y, m, d - ((ist.getUTCDay() + 6) % 7)))   // Monday
  else startIst = new Date(Date.UTC(y, m, d))
  return new Date(startIst.getTime() - IST_OFFSET_MS)
}

/** End of the period, for the deadline label. */
export function periodEnd(period: string, now = new Date()): Date {
  const start = periodStart(period, now)
  if (period === 'month') {
    const ist = new Date(start.getTime() + IST_OFFSET_MS)
    return new Date(Date.UTC(ist.getUTCFullYear(), ist.getUTCMonth() + 1, 1) - IST_OFFSET_MS)
  }
  return new Date(start.getTime() + (period === 'week' ? 7 : 1) * 24 * 60 * 60 * 1000)
}

export type IncentiveItem = {
  id: string; title: string; description: string; metric: string
  target: number; current: number; progress: number; achieved: boolean
  reward: number; period: string; endsAt: string
  paid: boolean; paidAt: string | null
}

/** Every active rule that applies to this driver, with their progress this period. */
export async function driverIncentives(driverId: any, now = new Date()): Promise<IncentiveItem[]> {
  const driver: any = await Driver.findById(driverId).select('selectedVehicleTypeName zoneId').lean()
  const rules: any[] = await IncentiveRule.find({
    isActive: true,
    $and: [
      { $or: [{ validFrom: null }, { validFrom: { $exists: false } }, { validFrom: { $lte: now } }] },
      { $or: [{ validTo: null }, { validTo: { $exists: false } }, { validTo: { $gte: now } }] },
    ],
  }).sort({ createdAt: 1 }).lean()
  if (!rules.length) return []

  // One ride fetch covers every rule — the longest window we might need.
  const widest = rules.some(r => r.period === 'month') ? 'month' : rules.some(r => r.period === 'week') ? 'week' : 'day'
  // Only PAID rides count: an online ride the rider never paid earns nothing.
  const rides: any[] = await Ride.find({ driverId, status: 'completed', paymentStatus: 'paid', completedAt: { $gte: periodStart(widest, now) } })
    .select('completedAt service vehicleType zoneId driverEarning').lean()
  const paidRows: any[] = await IncentivePayout.find({ driverId, ruleId: { $in: rules.map(r => r._id) } }).lean()

  return rules
    // Rules narrowed to a vehicle/zone the driver is not on simply do not apply.
    .filter(r => !(r.vehicleTypeName && driver?.selectedVehicleTypeName !== r.vehicleTypeName)
      && !(r.zoneId && String(driver?.zoneId || '') !== String(r.zoneId)))
    .map(r => {
      const period = r.period || 'day'
      const from = periodStart(period, now)
      const to = periodEnd(period, now)
      const windowed = rides.filter(ride => {
        // The period containing `now` only (B13: `now` may be a past ride's
        // completion time, so later rides must not count in it).
        if (!ride.completedAt || new Date(ride.completedAt) < from || new Date(ride.completedAt) >= to) return false
        if (r.service && ride.service !== r.service) return false
        if (r.vehicleTypeName && ride.vehicleType !== r.vehicleTypeName) return false
        if (r.zoneId && String(ride.zoneId || '') !== String(r.zoneId)) return false
        if ((r.startHour || 0) !== (r.endHour || 0)) {          // IST hour window; start == end = all day
          const h = istParts(new Date(ride.completedAt)).hour
          const s = r.startHour || 0, e = r.endHour || 0
          if (!(s < e ? (h >= s && h < e) : (h >= s || h < e))) return false
        }
        return true
      })
      const current = r.metric === 'earnings'
        ? Math.round(windowed.reduce((sum, x) => sum + (x.driverEarning || 0), 0))
        : windowed.length
      const target = r.target || 0
      const paid = paidRows.find(p => String(p.ruleId) === String(r._id) && new Date(p.periodStart).getTime() === from.getTime())
      return {
        id: String(r._id),
        title: r.title || '',
        description: r.description || '',
        metric: r.metric || 'rides',
        target,
        current,
        progress: +(target > 0 ? Math.min(1, current / target) : 0).toFixed(3),
        achieved: target > 0 && current >= target,
        reward: r.rewardAmount || 0,
        period,
        endsAt: periodEnd(period, now).toISOString(),
        paid: !!paid,
        paidAt: paid ? new Date(paid.paidAt || paid.createdAt).toISOString() : null,
      }
    })
}

/** After a completed ride: pay every rule this driver has just reached.
 *  B13: `at` is the ride's completion time — an online ride paid after its
 *  period ended (completed 23:58, paid 00:02) counts in, and pays, the period
 *  it was completed in. */
export async function payIncentivesAfterRide(driverId: any, at: Date = new Date()): Promise<number> {
  const now = at && !Number.isNaN(new Date(at).getTime()) ? new Date(at) : new Date()
  if (!driverId) return 0
  // C8: no incentive payouts to reviewer demo drivers.
  if (await Driver.exists({ _id: driverId, isDemo: true })) return 0
  let total = 0
  for (const it of await driverIncentives(driverId, now)) {
    if (!it.achieved || it.paid || !(it.reward > 0)) continue
    const amount = Math.round(it.reward)
    try {
      await IncentivePayout.create({ driverId, ruleId: it.id, title: it.title, periodStart: periodStart(it.period, now), amount, paidAt: new Date() })
    } catch (e: any) {
      if (e?.code === 11000) continue   // already paid this period (a racing completion)
      throw e
    }
    const d: any = await Driver.findByIdAndUpdate(driverId, { $inc: { walletBalance: amount, totalEarnings: amount } }, { returnDocument: 'after' }).lean()
    await Transaction.create({
      driverId, type: 'incentive', amount,
      description: `Incentive: ${it.title || 'bonus'} (${it.target} ${it.metric === 'earnings' ? '₹ earned' : 'rides'})`,
      balanceAfter: d?.walletBalance,
    })
    total += amount
  }
  return total
}
