// ─────────────────────────────────────────────────────────────────────────────
// Fleet owners: a driver assigned to a fleet owner (admin driver page) drives
// that owner's car. When such a driver completes a ride, the owner's agreed
// commission % of the driver's earning on it (fare − Gora's commission; tips
// stay 100% the driver's) moves from the driver's wallet to the owner's
// balance. Gora pays the owner out of that balance from Admin → Fleet Owners
// (recordFleetPayout). Once per ride (FleetLedger unique index).
// ─────────────────────────────────────────────────────────────────────────────
import Driver from '@/models/Driver'
import FleetOwner from '@/models/FleetOwner'
import FleetLedger from '@/models/FleetLedger'
import Ride from '@/models/Ride'
import Transaction from '@/models/Transaction'

/** After a ride completes: the fleet owner's share, if the driver has one. Returns ₹ moved. */
export async function payFleetShare(ride: any, f: { baseFare: number; commission: number; splitCommission?: number }): Promise<number> {
  if (!ride?.driverId) return 0
  const driver: any = await Driver.findById(ride.driverId).select('fleetOwnerId').lean()
  if (!driver?.fleetOwnerId) return 0
  const owner: any = await FleetOwner.findById(driver.fleetOwnerId).lean()
  if (!owner || owner.status === 'blocked') return 0
  const percent = Math.min(100, Math.max(0, Number(owner.commissionPercent) || 0))
  if (!percent) return 0
  const base = Math.max(0, Math.round((f.baseFare || 0) - (f.commission || 0) - (f.splitCommission || 0)))
  const amount = Math.round((base * percent) / 100)
  if (!(amount > 0)) return 0

  try {
    await FleetLedger.create({ fleetOwnerId: owner._id, type: 'ride_share', amount, driverId: ride.driverId, rideId: ride._id, percent, base })
  } catch (e: any) {
    if (e?.code === 11000) return 0   // already taken for this ride
    throw e
  }
  const d: any = await Driver.findByIdAndUpdate(ride.driverId, { $inc: { walletBalance: -amount, totalEarnings: -amount } }, { returnDocument: 'after' }).lean()
  await Transaction.create({
    driverId: ride.driverId, rideId: ride._id, type: 'fleet_share', amount: -amount,
    description: `Fleet owner share (${percent}% of your ₹${base} earning) — ${owner.name || 'fleet owner'}`,
    balanceAfter: d?.walletBalance,
  })
  const o: any = await FleetOwner.findByIdAndUpdate(owner._id, { $inc: { balance: amount, totalEarned: amount } }, { returnDocument: 'after' }).lean()
  await FleetLedger.updateOne({ rideId: ride._id, type: 'ride_share' }, { $set: { balanceAfter: o?.balance } })
  await Ride.updateOne({ _id: ride._id }, { $set: { fleetShare: { fleetOwnerId: owner._id, percent, base, amount } } })
  return amount
}

/** Gora paid the owner `amount` (≤ their balance). */
export async function recordFleetPayout(ownerId: any, amount: number, note: string, by: string): Promise<{ ok: true; balance: number } | { ok: false; error: string }> {
  const a = Math.round(Number(amount) || 0)
  if (!(a > 0)) return { ok: false, error: 'Enter the amount paid' }
  const o: any = await FleetOwner.findOneAndUpdate(
    { _id: ownerId, balance: { $gte: a } },
    { $inc: { balance: -a, totalPaid: a } },
    { returnDocument: 'after' },
  ).lean()
  if (!o) return { ok: false, error: 'More than the balance owed' }
  await FleetLedger.create({ fleetOwnerId: ownerId, type: 'payout', amount: a, note: String(note || '').slice(0, 200), balanceAfter: o.balance, by })
  return { ok: true, balance: o.balance }
}
