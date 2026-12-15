// ─────────────────────────────────────────────────────────────────────────────
// Cancellation fee: what a rider cancelling after a driver accepted/arrived
// pays, where it comes from, and the driver's share.
//
//   configured  — the fee set for the ride's vehicle + service in its zone
//                 (Zones → Pricing), else the service's fee (Admin → Services)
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
// No fee at all (waived) when the rider cancels
//   • within settings.fares.freeCancelSeconds after the driver accepted
//     ('free_window'; 0 = off), or
//   • an accepted ride whose driver is late or unreachable (lib/driver-late,
//     'driver_late').
//
// GET /rides/:id/cancel-fee shows the rider exactly cancelFeePlan's numbers
// before they confirm; POST /cancel (lib/refunds cancelRide) applies them.
// ─────────────────────────────────────────────────────────────────────────────
import ServiceConfig from '@/models/ServiceConfig'
import Zone from '@/models/Zone'
import User from '@/models/User'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import Transaction from '@/models/Transaction'
import WalletTransaction from '@/models/WalletTransaction'
import { faresPolicy } from './fares-policy'
import { commissionPercentFor } from './commission'
import { driverLateness } from './driver-late'

export type FeePlan = {
  configured: number
  prepaidPart: number
  walletPart: number
  uncollected: number
  /** Where the rider's fee comes from, for the app's wording. */
  chargedFrom: 'prepaid' | 'wallet' | 'none'
  /** Why no fee applies although one is configured. */
  waived?: 'free_window' | 'driver_late'
}

const NONE: FeePlan = { configured: 0, prepaidPart: 0, walletPart: 0, uncollected: 0, chargedFrom: 'none' }

export const MAX_CANCEL_FEE = 5000

/**
 * A pricing row's own cancellation fee as saved: null (use the service's fee)
 * or whole rupees 0–5000. Anything else is refused with an error.
 */
export function cleanRowCancelFee(v: any): { value: number | null } | { error: string } {
  if (v === null || v === undefined || v === '') return { value: null }
  const n = Number(v)
  if (!Number.isFinite(n) || n < 0 || n > MAX_CANCEL_FEE) return { error: `Cancellation fee must be ₹0–₹${MAX_CANCEL_FEE.toLocaleString('en-IN')}, or blank for the service's fee` }
  return { value: Math.round(n) }
}

/**
 * The fee configured for `ride`: its zone's pricing row for the vehicle and
 * service when the admin set one there (0 = free to cancel), else the
 * service's fee. Rental packages have no row fee — the service's applies.
 */
export async function configuredCancelFee(ride: any): Promise<number> {
  const service = ride?.service || 'taxi'
  if (ride?.zoneId && ride?.vehicleType && service !== 'rental') {
    const z: any = await Zone.findById(ride.zoneId).select('pricing').lean().catch(() => null)
    const row = (z?.pricing || []).find((p: any) => p.service === service && p.vehicleTypeName === ride.vehicleType && p.isActive !== false)
    const own = cleanRowCancelFee(row?.cancellationFee)
    if ('value' in own && own.value !== null) return own.value
  }
  const cfg: any = await ServiceConfig.findOne({ service }).lean().catch(() => null)
  return Math.max(0, Math.round(Number(cfg?.cancellationFee) || 0))
}

/** What cancelling `ride` (by `by`) right now costs the rider. */
export async function cancelFeePlan(ride: any, by: string, now: Date = new Date()): Promise<FeePlan> {
  if (by !== 'rider' || !ride || !['accepted', 'arrived'].includes(ride.status)) return { ...NONE }
  const configured = await configuredCancelFee(ride)
  if (!configured) return { ...NONE }
  const freeSec = (await faresPolicy()).freeCancelSeconds
  const acceptedAt = ride.acceptedAt ? new Date(ride.acceptedAt).getTime() : NaN
  if (freeSec > 0 && Number.isFinite(acceptedAt) && now.getTime() - acceptedAt <= freeSec * 1000) return { ...NONE, waived: 'free_window' }
  if (ride.status === 'accepted' && (await driverLateness(ride, now)).late) return { ...NONE, waived: 'driver_late' }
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
        { returnDocument: 'after' },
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
          { $inc: { walletBalance: driverCredit, totalEarnings: driverCredit } }, { returnDocument: 'after' }).lean()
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
