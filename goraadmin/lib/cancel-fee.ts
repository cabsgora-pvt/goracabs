// ─────────────────────────────────────────────────────────────────────────────
// Cancellation fee: what a rider cancelling after a driver accepted/arrived
// pays, where it comes from, and the driver's share.
//
//   configured  — the service's fee (Admin → Services)
//   prepaidPart — kept from an upfront payment (outstation), as before
//   walletPart  — taken from the rider's wallet, only while the admin's switch
//                 settings.fares.cancellationFeeFromWallet is ON, and only as
//                 far as the balance covers it (a wallet never goes negative)
//   uncollected — the rest, recorded on the ride for reporting
//
// While the switch is ON the driver also gets what was collected minus the
// commission (lib/commission — a Captain Pass covering the service means 0%).
// With it OFF nothing changes from before: the prepaid part is kept, nothing
// else is charged, the driver gets nothing.
//
// GET /rides/:id/cancel-fee shows the rider exactly cancelFeePlan's numbers
// before they confirm; POST /cancel (lib/refunds cancelRide) applies them.
// ─────────────────────────────────────────────────────────────────────────────
import ServiceConfig from '@/models/ServiceConfig'
import User from '@/models/User'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import Transaction from '@/models/Transaction'
import WalletTransaction from '@/models/WalletTransaction'
import { faresPolicy } from './fares-policy'
import { commissionPercentFor } from './commission'

export type FeePlan = {
  configured: number
  prepaidPart: number
  walletPart: number
  uncollected: number
  /** Where the rider's fee comes from, for the app's wording. */
  chargedFrom: 'prepaid' | 'wallet' | 'none'
}

const NONE: FeePlan = { configured: 0, prepaidPart: 0, walletPart: 0, uncollected: 0, chargedFrom: 'none' }

/** What cancelling `ride` (by `by`) right now costs the rider. */
export async function cancelFeePlan(ride: any, by: string): Promise<FeePlan> {
  if (by !== 'rider' || !ride || !['accepted', 'arrived'].includes(ride.status)) return { ...NONE }
  const cfg: any = await ServiceConfig.findOne({ service: ride.service || 'taxi' }).lean().catch(() => null)
  const configured = Math.max(0, Math.round(Number(cfg?.cancellationFee) || 0))
  if (!configured) return { ...NONE }
  const prepaidPart = Math.min(configured, Math.max(0, Number(ride.prepaidAmount) || 0))
  let walletPart = 0
  const rest = configured - prepaidPart
  if (rest > 0 && ride.riderId && (await faresPolicy()).cancellationFeeFromWallet) {
    const u: any = await User.findById(ride.riderId).select('walletBalance').lean().catch(() => null)
    walletPart = Math.min(rest, Math.max(0, Math.floor(Number(u?.walletBalance) || 0)))
  }
  return {
    configured, prepaidPart, walletPart,
    uncollected: configured - prepaidPart - walletPart,
    chargedFrom: walletPart > 0 ? 'wallet' : prepaidPart > 0 ? 'prepaid' : 'none',
  }
}

/**
 * After the ride is cancelled: take plan.walletPart from the rider's wallet
 * (once per ride, never below zero) and, with the switch ON, pay the driver
 * their share of everything collected. Returns what was actually done; the
 * ride row is updated to match.
 */
export async function settleCancellationFee(ride: any, plan: FeePlan): Promise<{ walletFee: number; driverCredit: number }> {
  let walletFee = 0
  let driverCredit = 0
  if (plan.walletPart > 0 && ride.riderId) {
    const ref = `cancelfee:${ride._id}`
    if (!(await WalletTransaction.findOne({ ref }).lean())) {
      const u: any = await User.findOneAndUpdate(
        { _id: ride.riderId, walletBalance: { $gte: plan.walletPart } },
        { $inc: { walletBalance: -plan.walletPart } },
        { new: true },
      ).lean()
      if (u) {
        walletFee = plan.walletPart
        await WalletTransaction.create({
          userId: ride.riderId, type: 'debit', amount: walletFee, balanceAfter: u.walletBalance,
          note: `Cancellation fee for your ${ride.service || 'taxi'} ride`, source: 'cancellation_fee', ref,
        })
      }
    }
  }

  const collected = plan.prepaidPart + walletFee
  if (collected > 0 && ride.driverId && (await faresPolicy()).cancellationFeeFromWallet) {
    const already = await Transaction.findOne({ rideId: ride._id, type: 'cancellation_fee' }).lean()
    if (!already) {
      const driver: any = await Driver.findById(ride.driverId).lean()
      const pct = driver ? await commissionPercentFor(driver, ride) : 0
      driverCredit = Math.max(0, Math.round(collected * (1 - pct / 100)))
      if (driverCredit > 0) {
        const d: any = await Driver.findByIdAndUpdate(ride.driverId,
          { $inc: { walletBalance: driverCredit, totalEarnings: driverCredit } }, { new: true }).lean()
        await Transaction.create({
          driverId: ride.driverId, rideId: ride._id, type: 'cancellation_fee', amount: driverCredit,
          description: `Cancellation fee ₹${collected} (rider cancelled after you accepted; Gora took ${pct}%)`,
          balanceAfter: d?.walletBalance,
        })
      }
    }
  }

  // The ride shows what really happened: the wallet part moves from
  // "uncollected" to collected, or stays uncollected if the balance dropped.
  await Ride.updateOne({ _id: ride._id }, {
    $set: {
      cancellationFeeWallet: walletFee,
      cancellationFeeUncollected: plan.configured - plan.prepaidPart - walletFee,
      cancellationDriverCredit: driverCredit,
    },
  })
  return { walletFee, driverCredit }
}
