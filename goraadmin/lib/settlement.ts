// ─────────────────────────────────────────────────────────────────────────────
// Ride settlement — the ONE place where a finished ride moves money.
//
// Used by /rides/:id/complete (driver, rider for online rides, admin
// force-complete), /payment/razorpay/verify (a verified online payment) and
// /rides/:id/collect-cash (driver takes cash for an unpaid online ride).
//
// Rules
//   • A ride is completed only from status 'ongoing', by one atomic claim, so a
//     retried/doubled End, or an End racing a cancel, settles at most once.
//     The claim is also conditioned on the payment mode read with the ride, so
//     a mode change racing the End re-reads instead of settling the old mode.
//   • What the rider owes (riderAmountDue) is computed on the server:
//       billable (service final amount, else booked fare) + waiting charge
//       − split shares already collected + tip − server coupon discount
//       − anything prepaid at booking (outstation).
//   • cash    → the driver collected amountDue; the driver's wallet is debited
//               the commission and credited back the coupon discount (Gora
//               funds coupons: commission stays on the full fare).
//   • wallet  → the RIDER's wallet is debited amountDue atomically ($gte), then
//               the driver is credited their earning. Short wallet → the ride
//               switches to cash and is settled as a cash ride.
//   • online  → completed with paymentStatus 'pending'; the driver is NOT paid
//               until a verified Razorpay payment for this ride arrives
//               (settleOnlinePayment) or the driver takes cash (collectCash).
//               A payment above what is due gives the excess back to the
//               rider's wallet.
//   • outstation charged at booking → already paid; driver credited as online.
//               If the prepayment does not cover what is due at the end (extras,
//               an old booking that prepaid without the tip), the driver is
//               credited only what the prepayment covers and the SHORTFALL is
//               left due (paymentStatus 'pending', prepaidShortfall) — paid by
//               the rider online / from the wallet, or taken in cash.
//   • Money inputs are clamped: a non-finite or negative fare/tip/waiting/
//     coupon counts as 0, so a corrupt ride can never push NaN into a wallet.
//   • Only the assigned driver ends a ride; a rider may end only an online,
//     non-prepaid TAXI ride (rental/hire/delivery/outstation bill extras the
//     driver records, so the rider ending first would skip them).
//   • Rewards that follow a ride — the rider's referral, the driver's
//     incentives, the fleet owner's share — are paid only once the ride is
//     PAID (at completion for cash / wallet / prepaid, else when the payment
//     arrives), each idempotent (afterPaid).
//
// Resumable (exactly once per step)
//   The completion claim records the figures it settled on (settleFig) and
//   settlePending in the same atomic update. Every money move after it is a
//   step that can run at most once whatever retries it:
//     • a driver wallet move claims '<rideId>:<step>' on the driver
//       (Driver.settleRefs) in the same update that moves the money
//       (driverMove: 'c' completion credit, 'cash' cash settlement, 'p' credit
//       once a later payment arrives);
//     • the rider's wallet debit claims 'ride:<rideId>' on the rider (as
//       before, shared with /wallet/pay);
//     • status flips are conditional updates.
//   A crash between steps leaves settlePending set; the dispatch cron
//   (sweepUnfinishedSettlements) re-runs the same steps after 2 minutes — the
//   ones already done are no-ops — writes any ledger row the crash lost, and
//   flags the ride needsReview ('settlement_stuck') when it keeps failing.
// ─────────────────────────────────────────────────────────────────────────────
import crypto from 'crypto'
import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import User from '@/models/User'
import Transaction from '@/models/Transaction'
import WalletTransaction from '@/models/WalletTransaction'
import { commissionPercentFor, franchiseShareFor } from './commission'
import { chargedAtBooking } from './prepay'
import { paiseInc, snapPaise } from './paise'
import { distanceKm } from './geo'
import { roundTripExtra } from './round-trip'
import { rewardReferralAfterRide } from './referral'
import { payIncentivesAfterRide } from './incentives'
import { payFleetShare } from './fleet'
import PromoCode from '@/models/PromoCode'
import { emailRideReceipt } from './receipt-email'
import Settings from '@/models/Settings'

/** Rupee tolerance when comparing a gateway amount with what is due. */
export const PAY_TOLERANCE = 1

/** Settlement step keys kept per driver (Driver.settleRefs). */
export const SETTLE_REFS_KEEP = 2000
/** An unfinished settlement is resumed by the cron once it is this old. */
export const SETTLE_RESUME_AFTER_MS = 2 * 60_000
/** One resumer at a time per ride. */
export const SETTLE_LEASE_MS = 60_000
/** Resume attempts before the ride is flagged for an admin / given up on. */
export const SETTLE_REVIEW_AFTER = 3
export const SETTLE_MAX_ATTEMPTS = 10

/** A money input as a finite, non-negative number (anything else → 0). */
export function money(v: unknown): number {
  const n = Number(v)
  return Number.isFinite(n) && n > 0 ? n : 0
}

const r2 = (n: number) => Math.round((Number(n) || 0) * 100) / 100

/**
 * A split-fare share payment (rides/:id/split/pay). New ones carry ref
 * `split:<rideId>:<shareId>`; older ones were written with ref <rideId>, like
 * the rider's own ride payments, and are told apart by their note.
 */
export function isSplitShareDebit(tx: any): boolean {
  return String(tx?.ref || '').startsWith('split:') || /^Split payment for /.test(String(tx?.note || ''))
}

function serviceFinalOf(ride: any): number {
  return ride.service === 'rental' ? money(ride.finalFare)
    : ride.service === 'hire_driver' ? money(ride.hireFinalFare)
    : ride.service === 'delivery' ? money(ride.deliveryFinalFare)
    : 0
}

/** The coupon discount still to come off what the rider pays. A rental's fare
 *  already has it taken off at booking, so it is never subtracted again. */
export function couponOffOf(ride: any): number {
  if (ride.service === 'rental') return 0
  return money(ride.couponDiscount)
}

export type Figures = {
  fare: number            // full amount for records (base + tip + toll)
  baseFare: number        // commissionable amount (billable + waiting + round trip extra km)
  tip: number
  toll: number            // toll per km (ride.autoToll): no commission, all to the driver
  parking: number         // airport / station parking (ride.parkingCharge, lib/parking): the same
  splitCollected: number
  splitCommission: number
  remainingBase: number
  commission: number      // on the not-yet-settled portion
  driverEarning: number   // remainingBase − commission + tip
  coupon: number          // discount actually given on this settlement
  prepaid: number
  amountDue: number       // what the rider still has to pay
}

/** Pure arithmetic of a settlement at `commissionPercent`. */
export function figuresFor(ride: any, commissionPercent: number): Figures {
  const sf = serviceFinalOf(ride)
  const billable = sf > 0 ? sf : money(ride.fare)
  const waiting = money(ride.waitingChargeTotal)
  // Batch C3: an outstation round trip's km above what its fare covered,
  // billed at the end (completeRide sets it) — part of the fare, so the
  // commission, a prepayment shortfall and the invoice all include it.
  const rtExtra = money(ride.rtExtraKmCharge)
  const tip = money(ride.tip)
  const toll = money(ride.autoToll)
  const parking = money(ride.parkingCharge)
  const baseFare = billable + waiting + rtExtra
  const fare = baseFare + tip + toll + parking
  const splitCollected = Math.min(money(ride.splitCollected), baseFare)
  const splitCommission = money(ride.splitCommission)
  const remainingBase = baseFare - splitCollected
  const commission = Math.round((remainingBase * commissionPercent) / 100)
  const driverEarning = (remainingBase - commission) + tip + toll + parking
  const coupon = Math.min(couponOffOf(ride), Math.max(0, remainingBase))
  const prepaid = chargedAtBooking(String(ride.service || ''), String(ride.paymentMode || ''))
    ? money(ride.prepaidAmount) : 0
  const amountDue = Math.max(0, Math.round(remainingBase + tip + toll + parking - coupon - prepaid))
  return { fare, baseFare, tip, toll, parking, splitCollected, splitCommission, remainingBase, commission, driverEarning, coupon, prepaid, amountDue }
}

/** What the rider owes on this ride (commission-independent). */
export function riderAmountDue(ride: any): number {
  return figuresFor(ride, 0).amountDue
}

/**
 * The exact cash a driver must take from the rider for a cash ride right now:
 * billable (service final amount incl. rental/hire/delivery extras, else the
 * booked fare) + waiting + tip − coupon − split shares already paid − anything
 * prepaid. Tolls are not in it (the rider pays those to the driver directly).
 * Rental/hire/delivery responses should show this figure so the app and the
 * settlement never disagree.
 */
export function cashDueFor(ride: any): number {
  return riderAmountDue(ride)
}

export type Actor = { kind: 'driver' | 'rider' | 'admin'; id: string }

export type SettleResult = { status: number; body: any }

/** What the completion claim settled on, stored on the ride (settleFig). */
type Fig = {
  v: 1
  mode: string            // payment mode the claim was made with
  prepaid: boolean        // charged at booking (outstation wallet / online)
  pct: number             // commission %
  fare: number; baseFare: number; commission: number; splitCommission: number
  coupon: number; driverEarning: number; amountDue: number
}

// ── Exactly-once steps ───────────────────────────────────────────────────────

const stepKey = (rideId: any, step: string) => `${String(rideId)}:${step}`
const newToken = () => crypto.randomBytes(9).toString('base64url')

/**
 * Local test hook only (never in production): with SETTLE_FAILPOINTS=1 the
 * process stops a settlement at the named point when a one-shot row
 * { _id: name, rideId } exists in the qa_failpoints collection — the way a
 * crash would, so the resume can be tested on the real code path.
 */
async function failpoint(name: string, rideId: any): Promise<void> {
  if (process.env.SETTLE_FAILPOINTS !== '1' || process.env.NODE_ENV === 'production') return
  const db: any = mongoose.connection.db
  if (!db) return
  const r = await db.collection('qa_failpoints').deleteOne({ _id: name, rideId: String(rideId) })
  if (r?.deletedCount) throw new Error(`failpoint ${name}`)
}

/**
 * One driver wallet move of a ride's settlement, at most once: the step key is
 * claimed on the driver in the same atomic update that moves the money.
 * applied=false means it was already done (or the driver is gone).
 */
async function driverMove(rideId: any, driverId: any, step: string, inc: Record<string, number>): Promise<{ applied: boolean; balance?: number }> {
  const key = stepKey(rideId, step)
  // B23: in whole paise (lib/paise) — the figures are sums of 2-decimal parts.
  const u: any = await Driver.findOneAndUpdate(
    { _id: driverId, settleRefs: { $ne: key } },
    { $inc: paiseInc(inc), $push: { settleRefs: { $each: [key], $slice: -SETTLE_REFS_KEEP } } },
    { returnDocument: 'after' },
  ).select('walletBalance totalEarnings').lean()
  if (!u) return { applied: false }
  if ('totalEarnings' in inc) await snapPaise(Driver, u._id, 'totalEarnings', u.totalEarnings)
  return { applied: true, balance: await snapPaise(Driver, u._id, 'walletBalance', u.walletBalance) }
}

/** A resumed step whose money moved but whose ledger row the crash lost. */
async function repairRow(row: any): Promise<void> {
  if (await Transaction.exists({ driverId: row.driverId, ref: row.ref })) return
  if (!(await Driver.exists({ _id: row.driverId, settleRefs: String(row.ref).replace(/:coupon$/, '') }))) return
  const { balanceAfter: _b, ...rest } = row
  await Transaction.create({ ...rest, description: `${rest.description} (recorded late)` })
}

async function creditDriver(ride: any, driverId: any, earning: number, mode: string, fare: number, commission: number, step = 'c', repair = false) {
  const m = await driverMove(ride._id, driverId, step, { walletBalance: earning, totalEarnings: earning })
  const row = {
    driverId, rideId: ride._id, type: 'ride_earning',
    amount: earning, paymentMode: mode,
    description: `Earning on ${mode} ride ₹${fare} (admin took ₹${commission})`,
    balanceAfter: m.balance, ref: stepKey(ride._id, step),
  }
  if (m.applied) await Transaction.create(row)
  else if (repair) await repairRow(row)
  return m.applied ? m.balance as number | undefined : undefined
}

async function settleCashOnDriver(ride: any, driverId: any, f: { commission: number; coupon: number; driverEarning: number; fare: number }, pct: number, repair = false) {
  // The driver holds the cash the rider paid (fare − coupon). They owe Gora the
  // commission on the FULL fare, and Gora reimburses the coupon it granted.
  const delta = -f.commission + f.coupon
  const m = await driverMove(ride._id, driverId, 'cash', { walletBalance: delta, totalEarnings: f.driverEarning })
  const after = m.balance
  const key = stepKey(ride._id, 'cash')
  const rows: any[] = [{
    driverId, rideId: ride._id, type: 'commission',
    amount: -f.commission, paymentMode: 'cash',
    description: `Commission (${pct}%) on cash ride ₹${f.fare}`,
    balanceAfter: f.coupon > 0 ? (after != null ? after - f.coupon : undefined) : after,
    ref: key,
  }]
  if (f.coupon > 0) {
    rows.push({
      driverId, rideId: ride._id, type: 'ride_earning',
      amount: f.coupon, paymentMode: 'cash',
      description: `Coupon ${ride.couponCode || ''} ₹${f.coupon} reimbursed by Gora (rider paid ₹${f.fare - f.coupon} in cash)`.replace('  ', ' '),
      balanceAfter: after, ref: `${key}:coupon`,
    })
  }
  if (m.applied) { for (const r of rows) await Transaction.create(r) }
  else if (repair) { for (const r of rows) await repairRow(r) }
  return m.applied ? after as number | undefined : undefined
}

/** The wallet debit row of a wallet ride whose debit landed but whose row did not. */
async function repairRiderDebit(ride: any, amount: number): Promise<void> {
  const rows: any[] = await WalletTransaction.find({ userId: ride.riderId, type: 'debit', source: 'ride', ref: { $in: [String(ride._id), `void:${ride._id}`] } }).select('_id note ref').lean()
  const own = rows.filter(d => !isSplitShareDebit(d) && !(ride.prepaidVia === 'wallet' && String(d._id) === String(ride.prepaidRef || '')))
  if (own.length) return
  const u: any = await User.findById(ride.riderId).select('walletBalance').lean()
  await WalletTransaction.create({
    userId: ride.riderId, type: 'debit', amount, balanceAfter: u?.walletBalance || 0,
    note: `Ride payment (${ride.service || 'ride'}) (recorded late)`, source: 'ride', ref: String(ride._id),
  })
}

/**
 * Once a ride is PAID: the rider's referral reward, the driver's incentives
 * and the fleet owner's share — each idempotent on its own (referral claim,
 * IncentivePayout / FleetLedger unique indexes), so a repeat is harmless; the
 * settleSteps.payouts stamp only records that they ran.
 */
async function afterPaid(rideId: any): Promise<void> {
  const r: any = await Ride.findOne({ _id: rideId, status: 'completed', paymentStatus: 'paid' }).lean()
  if (!r || r.settleSteps?.payouts) return
  try { await rewardReferralAfterRide(r.riderId) } catch (e) { console.error('[settle] referral reward failed', e) }
  try { await payIncentivesAfterRide(r.driverId, r.completedAt ? new Date(r.completedAt) : new Date()) } catch (e) { console.error('[settle] incentive payout failed', e) }
  // Rides completed before settleFig existed had their fleet share taken at
  // completion already.
  const F: Fig | undefined = r.settleFig
  if (F) {
    try { await payFleetShare(r, { baseFare: F.baseFare, commission: F.commission, splitCommission: F.splitCommission }) } catch (e) { console.error('[settle] fleet share failed', e) }
  }
  await Ride.updateOne({ _id: r._id }, { $set: { 'settleSteps.payouts': new Date() } })
}

/** Clears settlePending — only for the run that queued it, once every step ran. */
async function finishSettlement(rideId: any, token: string): Promise<void> {
  await Ride.updateOne(
    { _id: rideId, settleToken: token, $or: [{ settleFig: null }, { 'settleSteps.done': { $ne: null } }] },
    { $set: { settlePending: false }, $unset: { settleLeaseAt: 1 } },
  )
}

/** What the money steps after the claim did (for the /complete reply). */
type CompletionOut = {
  mode: string
  walletAfter?: number
  paymentStatus: string
  switched: boolean
  riderWalletBalance?: number
  shortfall: number
  cod: { amount: number; balance?: number; pending?: number }
}

/**
 * Every money step of a claimed completion, from the figures the claim fixed
 * (ride.settleFig). Safe to run again: each step is a no-op once done.
 * `repair` (the cron's resume) also writes ledger rows a crash lost.
 */
async function runCompletionSteps(ride: any, opts: { repair?: boolean; walletAfter?: number } = {}): Promise<CompletionOut> {
  const F: Fig = ride.settleFig
  const id = String(ride._id)
  const driverId = ride.driverId
  const repair = !!opts.repair

  // The driver's ride count, once.
  const rc = await Ride.updateOne({ _id: ride._id, 'settleSteps.rides': null }, { $set: { 'settleSteps.rides': new Date() } })
  if (rc.modifiedCount) await Driver.updateOne({ _id: driverId }, { $inc: { totalRides: 1 } })

  let mode: string = F.mode
  let walletAfter = opts.walletAfter
  let paymentStatus = 'pending'
  let switched = false
  let riderWalletBalance: number | undefined
  let shortfall = 0
  const prepaid = F.prepaid

  if (prepaid && F.amountDue <= PAY_TOLERANCE) {
    // Outstation paid in full at booking (book refuses unless verified; a
    // rupee of rounding is not chased).
    const b = await creditDriver(ride, driverId, F.driverEarning, mode, F.fare, F.commission, 'c', repair)
    if (b != null) walletAfter = b
    await failpoint('after-credit', ride._id)
    await Ride.updateOne({ _id: ride._id, paymentStatus: 'pending' }, { $set: { paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date() } })
    paymentStatus = 'paid'
  } else if (prepaid) {
    // The prepayment does not cover everything due. Credit the driver only what
    // it covers (prepaid + Gora's coupon − commission = earning − shortfall);
    // the shortfall stays due (prepaidShortfall etc. were set by the claim)
    // and is credited when it is paid (online / wallet: step 'p') or is
    // already in the driver's hand (cash) — see collectCash.
    shortfall = F.amountDue
    const now = F.driverEarning - shortfall
    if (now > 0) {
      const b = await creditDriver(ride, driverId, now, mode, F.fare, F.commission, 'c', repair)
      if (b != null) walletAfter = b
    } else if (now < 0) {
      const m = await driverMove(ride._id, driverId, 'c', { walletBalance: now })
      const row = {
        driverId, rideId: ride._id, type: 'commission', amount: now, paymentMode: mode,
        description: `Commission not covered by the prepayment on ₹${F.fare}`, balanceAfter: m.balance, ref: stepKey(ride._id, 'c'),
      }
      if (m.applied) { walletAfter = m.balance; await Transaction.create(row) }
      else if (repair) await repairRow(row)
    }
  } else if (mode === 'wallet') {
    let debited = F.amountDue === 0
    if (ride.paymentSwitchedToCash && ride.paymentMode === 'cash') {
      // An earlier run of these steps found the wallet short and switched it.
      switched = true
      mode = 'cash'
      debited = false
    } else {
      if (F.amountDue > 0 && ride.riderId) {
        // Same claim key /wallet/pay takes with its own debit, so an installed
        // rider app paying in the gap after the status flip cannot debit twice:
        // whichever update lands first takes the money, the other sees the key.
        const key = `ride:${id}`
        const u: any = await User.findOneAndUpdate(
          { _id: ride.riderId, walletBalance: { $gte: F.amountDue }, walletRechargeRefs: { $ne: key } },
          { $inc: { walletBalance: -F.amountDue }, $push: { walletRechargeRefs: key } }, { returnDocument: 'after' },
        ).select('walletBalance').lean()
        if (u) u.walletBalance = await snapPaise(User, u._id, 'walletBalance', u.walletBalance)
        if (!u && await User.exists({ _id: ride.riderId, walletRechargeRefs: key })) {
          // /wallet/pay already took it (and wrote its own WalletTransaction),
          // or an earlier run of these steps did.
          debited = true
          if (repair) await repairRiderDebit(ride, F.amountDue)
        } else if (u) {
          debited = true
          riderWalletBalance = u.walletBalance
          await WalletTransaction.create({
            userId: ride.riderId, type: 'debit', amount: F.amountDue, balanceAfter: u.walletBalance,
            note: `Ride payment (${ride.service || 'ride'})`, source: 'ride', ref: id,
          })
        }
      }
      if (!debited) {
        // Rider's wallet is short: the driver collects cash instead — unless
        // a /wallet/pay landed in between (then it is paid from the wallet).
        const sw = await Ride.updateOne(
          { _id: ride._id, paymentMode: 'wallet', paymentStatus: 'pending' },
          { $set: { paymentMode: 'cash', paymentSwitchedToCash: true } },
        )
        if (sw.modifiedCount) { switched = true; mode = 'cash' } else {
          const cur: any = await Ride.findById(ride._id).select('paymentMode paymentStatus').lean()
          if (cur?.paymentMode === 'wallet' && cur.paymentStatus === 'paid') debited = true
          else if (cur?.paymentMode === 'cash') { switched = true; mode = 'cash' }
        }
      }
    }
    if (debited) {
      await failpoint('after-rider-debit', ride._id)
      const b = await creditDriver(ride, driverId, F.driverEarning, 'wallet', F.fare, F.commission, 'c', repair)
      if (b != null) walletAfter = b
      await Ride.updateOne({ _id: ride._id, paymentStatus: 'pending' }, { $set: { paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date(), riderWalletDebit: F.amountDue } })
      paymentStatus = 'paid'
    }
  }

  if (mode === 'cash' && !prepaid) {
    const b = await settleCashOnDriver(ride, driverId, F, F.pct, repair)
    if (b != null) walletAfter = b
    await failpoint('after-cash', ride._id)
    await Ride.updateOne({ _id: ride._id, paymentStatus: 'pending' }, { $set: { paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date(), ...(F.coupon > 0 ? { couponReimbursed: F.coupon } : {}) } })
    paymentStatus = 'paid'
  } else if (mode === 'online' && !prepaid) {
    // awaitingPayment was set by the claim.
    if (F.amountDue === 0) {
      // Nothing left to pay (split/coupon covered it): settle now.
      await Ride.updateOne({ _id: ride._id, paymentStatus: 'pending', paymentMode: 'online' }, { $set: { paymentStatus: 'paid', paidAt: new Date() } })
      const cur: any = await Ride.findById(ride._id).select('paymentStatus paymentMode onlinePayment').lean()
      if (cur?.paymentStatus === 'paid' && cur.paymentMode === 'online' && !cur.onlinePayment?.settled) {
        const b = await creditDriver(ride, driverId, F.driverEarning, 'online', F.fare, F.commission, 'c', repair)
        if (b != null) walletAfter = b
        paymentStatus = 'paid'
      }
    } else {
      // An installed rider app may have paid before the ride was ended.
      const s = await settleOnlinePayment(id, { repair })
      if (s.state === 'paid') { paymentStatus = 'paid'; walletAfter = s.driverWalletBalance ?? walletAfter }
    }
  }

  const cod = await settleCod(id)
  if (cod.balance != null) walletAfter = cod.balance

  await Ride.updateOne({ _id: ride._id }, { $set: { 'settleSteps.done': new Date() } })
  return { mode, walletAfter, paymentStatus, switched, riderWalletBalance, shortfall, cod }
}

/**
 * Complete an ongoing ride and settle it. `actor` must already be
 * authenticated; this checks they are allowed to end THIS ride.
 */
/** C3 (fix s2): a taxi trip that ends farther than this from its drop is flagged (fare unchanged). */
export const ENDED_AWAY_FROM_DROP_M = 1000
/** The stored driver fix counts as the end position when no fix came with the request and it is this fresh. */
const END_FIX_FRESH_MS = 10 * 60_000

/** The service's own finishing step still to come, or null (B2). */
export function jobNotFinished(ride: any): { error: string; code: string; phase: string } | null {
  const service = String(ride?.service || 'taxi')
  if (service === 'delivery') {
    const phase = String(ride.deliveryPhase || 'pending')
    if (!['delivered', 'returned', 'failed'].includes(phase)) {
      return { error: 'Mark the parcel delivered (or returned) before completing this trip.', code: 'DELIVERY_NOT_FINISHED', phase }
    }
  } else if (service === 'rental') {
    const phase = String(ride.rentalPhase || 'pending')
    if (phase !== 'completed') return { error: 'End the rental before completing this trip.', code: 'RENTAL_NOT_ENDED', phase }
  } else if (service === 'hire_driver') {
    const phase = String(ride.hirePhase || 'pending')
    if (phase !== 'completed') return { error: 'End the hire before completing this trip.', code: 'HIRE_NOT_ENDED', phase }
  }
  return null
}

export async function completeRide(rideId: string, actor: Actor, attempt = 0, opts: { endFix?: { lat: number; lng: number } | null } = {}): Promise<SettleResult> {
  const ride: any = await Ride.findById(rideId).lean()
  if (!ride) return { status: 404, body: { error: 'Ride not found' } }

  const prepaid = chargedAtBooking(String(ride.service || ''), String(ride.paymentMode || ''))
  const isDriver = actor.kind === 'driver' && !!ride.driverId && String(ride.driverId) === actor.id
  const isRider = actor.kind === 'rider' && !!ride.riderId && String(ride.riderId) === actor.id
  // A valid token that is not this ride's: 403, never 401 (a 401 makes the
  // driver app sign the driver out).
  if (!isDriver && !isRider && actor.kind !== 'admin') return { status: 403, body: { error: 'Not a participant in this ride', code: 'NOT_PARTICIPANT' } }
  // Installed rider apps end online taxi rides themselves before paying. That
  // stays allowed, but only as "driver ended it": the ride is left unpaid.
  // Rental / hire / delivery / outstation are always ended by the driver: their
  // extras (time, km, waiting) are recorded at the driver's end.
  if (isRider && ((ride.service || 'taxi') !== 'taxi' || ride.paymentMode !== 'online' || prepaid)) {
    return { status: 403, body: { error: 'Only the driver can end this ride', code: 'driverMustEnd' } }
  }

  if (ride.status === 'completed') return { status: 400, body: { error: 'Already completed', paymentStatus: ride.paymentStatus, amountDue: ride.amountDue } }
  if (ride.status !== 'ongoing') {
    return { status: 400, body: { error: `Ride is ${ride.status}; only an ongoing ride can be completed`, code: 'notOngoing', rideStatus: ride.status } }
  }
  if (!ride.driverId) return { status: 400, body: { error: 'Ride has no driver' } }
  // A rental / hire / parcel is ended by its own step first (rental end, hire
  // end, parcel delivered or returned), which records the final fare. Before
  // that the bill is not known, so only the admin override may complete it.
  if (actor.kind !== 'admin') {
    const unfinished = jobNotFinished(ride)
    if (unfinished) return { status: 409, body: unfinished }
  }

  const driver: any = await Driver.findById(ride.driverId).lean()
  const commissionPercent = await commissionPercentFor(driver, ride)
  // Batch C3: a round trip booked with an included km bills each whole km the
  // server counted above it (lib/round-trip, lib/trip-km) — decided here, once,
  // and stored on the ride so every later settlement step sees the same fare.
  const rtExtra = ride.service === 'outstation' && ride.tripType === 'round_trip' && Number(ride.rtIncludedKm) > 0
    ? roundTripExtra(Number(ride.rtGpsKm) || 0, Number(ride.rtIncludedKm), Number(ride.rtExtraKmRate) || 0)
    : null
  if (rtExtra) ride.rtExtraKmCharge = rtExtra.charge
  const f = figuresFor(ride, commissionPercent)
  const mode0: string = ride.paymentMode || 'cash'

  const set: any = {
    status: 'completed', completedAt: new Date(),
    totalFare: f.fare, commissionPercent,
    commissionAmount: f.splitCommission + f.commission,
    driverEarning: (f.splitCollected - f.splitCommission) + f.driverEarning,
    pendingCommission: f.commission, pendingDriverEarning: f.driverEarning, pendingCoupon: f.coupon,
    amountDue: f.amountDue,
    paymentStatus: 'pending',
  }
  if (rtExtra) {
    set.rtExtraKm = rtExtra.extraKm
    set.rtExtraKmCharge = rtExtra.charge
    // The invoice's distance for an outstation trip: the counted km when the
    // driver did not record one.
    if (!(Number(ride.actualDistance) > 0) && Number(ride.rtGpsKm) > 0) set.actualDistance = Math.round(Number(ride.rtGpsKm) * 10) / 10
  }
  if (ride.service === 'outstation') {
    set.outstationPhase = 'completed'
    // Billed at the fixed booked fare wherever it ends; far-off ends are flagged.
    const round = ride.tripType === 'round_trip'
    const endLat = round ? ride.pickupLat : ride.dropLat
    const endLng = round ? ride.pickupLng : ride.dropLng
    if (driver?.currentLat != null && driver?.currentLng != null && endLat != null && endLng != null) {
      const km = distanceKm({ lat: driver.currentLat, lng: driver.currentLng }, { lat: endLat, lng: endLng })
      if (km > 10) set.endedAwayKm = Math.round(km)
    }
  }
  // C3 (fix s2): a taxi trip ended more than ENDED_AWAY_FROM_DROP_M from its
  // drop is flagged for the admin. A flag only: nothing about the fare changes.
  if ((ride.service || 'taxi') === 'taxi' && ride.dropLat != null && ride.dropLng != null) {
    let end = opts.endFix || null
    if (!end && driver?.currentLat != null && driver?.currentLng != null && driver?.locationUpdatedAt
        && Date.now() - new Date(driver.locationUpdatedAt).getTime() <= END_FIX_FRESH_MS) {
      end = { lat: driver.currentLat, lng: driver.currentLng }
    }
    if (end) {
      const m = Math.round(distanceKm(end, { lat: ride.dropLat, lng: ride.dropLng }) * 1000)
      if (m > ENDED_AWAY_FROM_DROP_M) set.endedAwayFromDrop = { distanceM: m, lat: end.lat, lng: end.lng }
    }
  }
  try { set.franchiseShare = await franchiseShareFor(ride.zoneId, set.commissionAmount) } catch (e) { console.error('[complete] franchise share failed', e) }
  // A zone admin's own promo code: its discount comes out of their share of
  // this ride (it can go below 0 — then they owe Gora), not out of Gora's —
  // also when the zone earns no share on this ride (a pass driver paying no
  // commission, an admin whose access lapsed since booking).
  if (f.coupon > 0 && ride.couponCode && ride.couponSource !== 'app') {
    try {
      let owner = ride.couponZoneAdminId ? String(ride.couponZoneAdminId) : ''
      if (!owner) {
        // Booked before the owner was recorded on the ride.
        const zp: any = await PromoCode.findOne({ code: String(ride.couponCode).toUpperCase(), createdByZoneAdmin: { $ne: null } }).select('createdByZoneAdmin').lean()
        owner = zp?.createdByZoneAdmin ? String(zp.createdByZoneAdmin) : ''
      }
      if (owner) {
        const fs: any = set.franchiseShare
        if (fs?.zoneAdminId && String(fs.zoneAdminId) !== owner) {
          // The zone's share belongs to another zone admin now: an admin decides.
          console.warn('[complete] zone promo owner differs from the zone share holder', { rideId: String(ride._id), owner, holder: String(fs.zoneAdminId) })
          Object.assign(set, { needsReview: true, needsReviewAt: new Date(), reviewReason: 'zone_promo_owner_mismatch' })
        } else {
          const base = fs || { zoneAdminId: null, zoneId: ride.zoneId || null, percent: 0, base: Math.max(0, set.commissionAmount || 0), amount: 0, at: new Date() }
          set.franchiseShare = {
            ...base,
            zoneAdminId: fs?.zoneAdminId || new mongoose.Types.ObjectId(owner),
            promoDeduction: f.coupon,
            amount: Math.round(((base.amount || 0) - f.coupon) * 100) / 100,
          }
        }
      }
    } catch (e) { console.error('[complete] zone promo deduction failed', e) }
  }

  // What the steps below settle on, fixed with the claim (see top of file).
  const fig: Fig = {
    v: 1, mode: mode0, prepaid, pct: commissionPercent,
    fare: f.fare, baseFare: f.baseFare, commission: f.commission, splitCommission: f.splitCommission,
    coupon: f.coupon, driverEarning: f.driverEarning, amountDue: f.amountDue,
  }
  const token = newToken()
  Object.assign(set, { settleFig: fig, settlePending: true, settleQueuedAt: new Date(), settleToken: token, settleAttempts: 0 })
  if (prepaid && f.amountDue > PAY_TOLERANCE) {
    // The shortfall is due from the moment the ride completes, so a payment of
    // it racing the steps below credits the driver exactly what it covers.
    Object.assign(set, { prepaidShortfall: true, awaitingPayment: true, pendingDriverEarning: f.amountDue, pendingCommission: 0, pendingCoupon: 0 })
  } else if (mode0 === 'online' && !prepaid) {
    set.awaitingPayment = f.amountDue > 0
  }

  // The claim: only the request that flips ongoing → completed settles.
  // Also conditioned on the split total and the payment mode read above: a
  // co-rider paying their share, or the rider switching how they pay, in
  // between would otherwise be settled on stale figures. Then just recompute.
  const splitNow = ride.splitCollected ? ride.splitCollected : { $in: [0, null] }
  const modeNow = ride.paymentMode != null ? ride.paymentMode : null
  const claimed: any = await Ride.findOneAndUpdate({ _id: ride._id, status: 'ongoing', splitCollected: splitNow, paymentMode: modeNow }, { $set: set }, { returnDocument: 'after' }).lean()
  if (!claimed) {
    if (attempt < 3) {
      const st: any = await Ride.findById(ride._id).select('status').lean()
      if (st?.status === 'ongoing') return completeRide(rideId, actor, attempt + 1, opts)
    }
    const now: any = await Ride.findById(ride._id).select('status paymentStatus amountDue').lean()
    if (now?.status === 'completed') return { status: 400, body: { error: 'Already completed', paymentStatus: now.paymentStatus, amountDue: now.amountDue } }
    return { status: 400, body: { error: `Ride is ${now?.status || 'gone'}; only an ongoing ride can be completed`, code: 'notOngoing', rideStatus: now?.status } }
  }
  // Receipt email (switch in Mail settings): never waits for the mail server.
  void emailRideReceipt(claimed._id).catch(e => console.error('[complete] receipt email failed', e))
  await failpoint('after-claim', ride._id)

  const out = await runCompletionSteps(claimed, { walletAfter: driver?.walletBalance })
  // Rewards earned by this ride once it is paid; a failure never undoes the
  // settlement. An online ride gets them when its payment arrives.
  await afterPaid(ride._id)
  await finishSettlement(ride._id, token)

  const { mode, walletAfter, paymentStatus, switched, riderWalletBalance, shortfall, cod: codSettled } = out
  return {
    status: 200,
    body: {
      success: true,
      fare: f.fare, commissionPercent,
      adminProfit: f.commission,
      driverEarning: f.driverEarning,
      driverWalletBalance: walletAfter ?? 0,
      codSettled: codSettled.amount,
      ...(codSettled.pending ? { codPendingRemittance: codSettled.pending } : {}),
      paymentMode: mode,
      paymentStatus,
      amountDue: f.amountDue,
      couponDiscount: f.coupon,
      awaitingPayment: paymentStatus !== 'paid',
      // The exact cash to take from the rider (cash rides, and a prepaid trip's
      // shortfall when the driver takes it in cash).
      ...(mode === 'cash' && !prepaid ? { cashToCollect: f.amountDue } : {}),
      ...(shortfall > 0 ? { prepaidShortfall: true, cashToCollect: shortfall } : {}),
      ...(switched ? { paymentSwitchedToCash: true } : {}),
      ...(riderWalletBalance != null ? { riderWalletBalance } : {}),
    },
  }
}

// Cash on delivery: the sender's money that travelled in the driver's pocket.
// Not revenue, never commissioned; stamped first so it can only move once.
//
// The sender is credited only what the driver's wallet can cover — down to the
// admin's maxNegativeWallet — never the whole rider-chosen COD regardless: a
// sender and a driver colluding on a ₹10,000 "COD" would otherwise mint wallet
// money backed by a driver balance that is never repaid. The rest is recorded
// as codPendingRemittance on the ride for an admin to collect and pay out.
// Every sender credit writes a WalletTransaction { source 'cod', ref 'cod:<rideId>' }.
async function maxNegativeWallet(): Promise<number> {
  try {
    const s: any = await Settings.findOne({ key: 'global' }).select('driverApp').lean()
    const v = Math.abs(Number(s?.driverApp?.maxNegativeWallet ?? 500))
    return Number.isFinite(v) ? v : 500
  } catch { return 500 }
}

async function settleCod(rideId: string): Promise<{ amount: number; balance?: number; pending?: number }> {
  const ride: any = await Ride.findOneAndUpdate(
    { _id: rideId, service: 'delivery', codCollected: { $gt: 0 }, codSettledAt: null },
    { $set: { codSettledAt: new Date() } }, { returnDocument: 'after' },
  ).lean()
  if (!ride) return { amount: 0 }
  const cod = Math.max(0, Math.round(money(ride.codCollected)))
  let balance: number | undefined
  let credited = 0
  try {
    if (ride.driverId) {
      const maxNeg = await maxNegativeWallet()
      // Optimistic on the balance read, so the cap holds against a parallel
      // wallet movement on the same driver.
      for (let attempt = 0; attempt < 5; attempt++) {
        const d: any = await Driver.findById(ride.driverId).select('walletBalance').lean()
        if (!d) break
        const before = Number(d.walletBalance) || 0
        const take = Math.min(cod, Math.max(0, Math.floor(before + maxNeg)))
        if (take <= 0) { balance = before; break }
        const updated: any = await Driver.findOneAndUpdate(
          { _id: ride.driverId, walletBalance: d.walletBalance ?? null },
          { $inc: { walletBalance: -take } }, { returnDocument: 'after' },
        ).select('walletBalance').lean()
        if (!updated) continue
        updated.walletBalance = await snapPaise(Driver, updated._id, 'walletBalance', updated.walletBalance)
        credited = take
        balance = updated.walletBalance
        await Transaction.create({
          driverId: ride.driverId, rideId: ride._id, type: 'cod_remittance',
          amount: -take, paymentMode: 'cash',
          description: `COD ₹${take} collected from receiver, owed to sender` + (take < cod ? ` (₹${cod - take} still to remit)` : ''),
          balanceAfter: balance,
        })
        break
      }
    }
    if (credited > 0 && ride.riderId) {
      const u: any = await User.findByIdAndUpdate(ride.riderId, { $inc: { walletBalance: credited } }, { returnDocument: 'after' }).select('walletBalance').lean()
      if (u) u.walletBalance = await snapPaise(User, u._id, 'walletBalance', u.walletBalance)
      if (u) {
        await WalletTransaction.create({
          userId: ride.riderId, type: 'credit', amount: credited, balanceAfter: u.walletBalance || 0,
          note: 'Cash on delivery collected for your parcel', source: 'cod', ref: `cod:${String(ride._id)}`,
        })
      }
    }
  } catch (e) {
    // Leave codSettledAt stamped: an unsettled balance is a reconciliation task,
    // a double payout is not recoverable.
    console.error('[complete] COD settlement failed', e)
  }
  const pending = Math.max(0, cod - credited)
  await Ride.updateOne({ _id: ride._id }, { $set: { codSenderCredited: credited, codPendingRemittance: pending } }).catch(() => {})
  if (pending > 0) console.warn('[complete] COD only partly remitted', { rideId: String(ride._id), cod, credited, pending })
  return { amount: credited, balance, pending }
}

/** Give a verified-but-unusable online payment back to the rider's wallet. */
async function releaseOnlinePayment(rideId: string, paymentId: string, amount: number, riderId: any, why: string): Promise<number> {
  const rel = await Ride.updateOne(
    { _id: rideId, 'onlinePayment.paymentId': paymentId, 'onlinePayment.settled': { $ne: true } },
    { $unset: { onlinePayment: 1 } },
  )
  if (!rel.modifiedCount) return 0
  return refundRidePayment(riderId, paymentId, amount, why)
}

/** Credit a ride payment back to the rider's wallet, once per payment id. */
export async function refundRidePayment(riderId: any, paymentId: string, amount: number, why: string): Promise<number> {
  if (!riderId || !(amount > 0)) return 0
  const token = `ridepay-refund:${paymentId}`
  const u: any = await User.findOneAndUpdate(
    { _id: riderId, walletRechargeRefs: { $ne: token } },
    { $inc: { walletBalance: amount }, $push: { walletRechargeRefs: token } }, { returnDocument: 'after' },
  ).select('walletBalance').lean()
  if (!u) return 0
  u.walletBalance = await snapPaise(User, u._id, 'walletBalance', u.walletBalance)
  await WalletTransaction.create({
    userId: riderId, type: 'credit', amount, balanceAfter: u.walletBalance || 0,
    note: why, source: 'refund', ref: `refund:ridepay:${paymentId}`,
  })
  return amount
}

/**
 * The part of a settled online payment above what the ride cost, back to the
 * rider's wallet — once per payment (claim `ridepay-excess:<paymentId>` on the
 * rider, in the same update as the credit).
 */
async function refundOnlineExcess(ride: any, op: any): Promise<number> {
  const due = Number(ride.amountDue) || 0
  const excess = r2((Number(op?.amount) || 0) - due)
  if (!(excess >= 0.01) || !ride.riderId || !op?.paymentId) return 0
  const token = `ridepay-excess:${op.paymentId}`
  const u: any = await User.findOneAndUpdate(
    { _id: ride.riderId, walletRechargeRefs: { $ne: token } },
    { $inc: { walletBalance: excess }, $push: { walletRechargeRefs: token } }, { returnDocument: 'after' },
  ).select('walletBalance').lean()
  if (!u) return 0
  u.walletBalance = await snapPaise(User, u._id, 'walletBalance', u.walletBalance)
  await WalletTransaction.create({
    userId: ride.riderId, type: 'credit', amount: excess, balanceAfter: u.walletBalance || 0,
    note: `Refund: you paid ₹${excess} more than this ride cost`, source: 'refund', ref: `refund:ridepay-excess:${op.paymentId}`,
  })
  await Ride.updateOne({ _id: ride._id }, { $set: { onlineExcessRefunded: excess } })
  return excess
}

/** The driver's credit (and any excess back to the rider) once an online payment paid the ride. */
async function finishOnlinePaid(ride: any, op: any, repair: boolean): Promise<number | undefined> {
  const earning = Number(ride.pendingDriverEarning) || 0
  const commission = Number(ride.pendingCommission) || 0
  await failpoint('online-after-flip', ride._id)
  const bal = await creditDriver(ride, ride.driverId, earning, 'online', Number(ride.totalFare) || 0, commission, 'p', repair)
  try { await refundOnlineExcess(ride, op) } catch (e) { console.error('[settle] excess refund failed', e); if (!repair) throw e }
  return bal
}

export type OnlineSettle = {
  state: 'none' | 'held' | 'paid' | 'already' | 'short' | 'refunded'
  amountDue?: number
  paid?: number
  refunded?: number
  driverWalletBalance?: number
}

/**
 * Settle a completed online ride from the verified payment attached to it.
 * Exactly once: the paymentStatus pending→paid flip is conditioned on this
 * payment, and the driver's credit is a step claimed on the driver ('p'). A
 * payment that cannot pay the ride (short, ride already paid or turned to
 * cash) goes back to the wallet; the part of one above what is due, too.
 */
export async function settleOnlinePayment(rideId: string, opts: { repair?: boolean } = {}): Promise<OnlineSettle> {
  const ride: any = await Ride.findById(rideId).lean()
  const op = ride?.onlinePayment
  if (!ride || !op?.paymentId) return { state: 'none' }
  if (op.settled) {
    // Settled by this code (settlePayStep 'p'): make sure its steps ran — a
    // no-op when they did (a crash between the flip and the credit).
    if (ride.settlePayStep === 'p' && ride.paymentStatus === 'paid' && ride.paymentMode === 'online' && ride.driverId) {
      await finishOnlinePaid(ride, op, !!opts.repair)
      await afterPaid(ride._id)
    }
    return { state: 'already', paid: op.amount, amountDue: ride.amountDue }
  }
  if (ride.status === 'cancelled') {
    const refunded = await releaseOnlinePayment(rideId, op.paymentId, op.amount, ride.riderId, 'Refund: online payment for a cancelled ride')
    return { state: 'refunded', refunded, paid: op.amount }
  }
  if (ride.status !== 'completed') return { state: 'held', paid: op.amount }
  if (ride.paymentStatus === 'paid' || ride.paymentMode !== 'online') {
    const refunded = await releaseOnlinePayment(rideId, op.paymentId, op.amount, ride.riderId, 'Refund: this ride was already paid')
    return { state: 'refunded', refunded, paid: op.amount }
  }
  const due = Number(ride.amountDue) || 0
  if ((Number(op.amount) || 0) < due - PAY_TOLERANCE) {
    const refunded = await releaseOnlinePayment(rideId, op.paymentId, op.amount, ride.riderId, `Refund: online payment ₹${op.amount} was less than the ₹${due} due`)
    return { state: 'short', refunded, paid: op.amount, amountDue: due }
  }
  const token = newToken()
  const flipped: any = await Ride.findOneAndUpdate(
    { _id: rideId, status: 'completed', paymentMode: 'online', paymentStatus: 'pending', 'onlinePayment.paymentId': op.paymentId, 'onlinePayment.settled': { $ne: true } },
    {
      $set: {
        paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date(), 'onlinePayment.settled': true,
        settlePayStep: 'p', settlePending: true, settleQueuedAt: new Date(), settleToken: token,
      },
    },
    { returnDocument: 'after' },
  ).lean()
  if (!flipped) {
    const again = await settleOnlinePaymentStateAfterRace(rideId, op)
    return again
  }
  const bal = await finishOnlinePaid(flipped, op, false)
  await afterPaid(flipped._id)
  await finishSettlement(flipped._id, token)
  return { state: 'paid', paid: op.amount, amountDue: due, driverWalletBalance: bal }
}

async function settleOnlinePaymentStateAfterRace(rideId: string, op: any): Promise<OnlineSettle> {
  const r: any = await Ride.findById(rideId).lean()
  if (r?.onlinePayment?.paymentId === op.paymentId && r.onlinePayment.settled) return { state: 'already', paid: op.amount }
  if (r?.onlinePayment?.paymentId === op.paymentId) {
    const refunded = await releaseOnlinePayment(rideId, op.paymentId, op.amount, r.riderId, 'Refund: this ride was already paid')
    return { state: 'refunded', refunded, paid: op.amount }
  }
  return { state: 'none' }
}

/**
 * Driver took cash for a completed online ride the rider has not paid:
 * it becomes a cash ride, and the commission is debited like any cash ride.
 */
export async function collectCash(rideId: string, driverId: string): Promise<SettleResult> {
  const ride: any = await Ride.findById(rideId).lean()
  if (!ride) return { status: 404, body: { error: 'Ride not found' } }
  if (!ride.driverId || String(ride.driverId) !== driverId) return { status: 403, body: { error: 'Not a participant in this ride', code: 'NOT_PARTICIPANT' } }
  if (chargedAtBooking(String(ride.service || ''), String(ride.paymentMode || ''))) {
    if (ride.prepaidShortfall && ride.status === 'completed' && ride.paymentStatus !== 'paid') return collectShortfallCash(ride)
    return { status: 400, body: { error: 'This trip was paid at booking', code: 'prepaid' } }
  }
  if (ride.status !== 'completed') return { status: 400, body: { error: 'End the ride first', code: 'notCompleted' } }
  if (ride.paymentStatus === 'paid') return { status: 400, body: { error: 'This ride is already paid', code: 'alreadyPaid', paymentMode: ride.paymentMode } }
  if (ride.paymentMode !== 'online') return { status: 400, body: { error: 'Only an unpaid online ride can be paid in cash' } }

  const token = newToken()
  const flipped: any = await Ride.findOneAndUpdate(
    { _id: rideId, driverId: ride.driverId, status: 'completed', paymentMode: 'online', paymentStatus: 'pending', 'onlinePayment.paymentId': { $exists: false } },
    {
      $set: {
        paymentMode: 'cash', paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date(), cashCollectedAt: new Date(), paymentSwitchedToCash: true,
        settlePayStep: 'cash', settlePending: true, settleQueuedAt: new Date(), settleToken: token,
      },
    },
    { returnDocument: 'after' },
  ).lean()
  if (!flipped) {
    const now: any = await Ride.findById(rideId).select('paymentStatus paymentMode onlinePayment').lean()
    if (now?.onlinePayment?.paymentId) return { status: 409, body: { error: 'The rider has just paid online', code: 'paidOnline' } }
    return { status: 400, body: { error: 'This ride is already paid', code: 'alreadyPaid', paymentMode: now?.paymentMode } }
  }
  const due = Number(flipped.amountDue) || 0
  const { bal, commission } = await collectCashSteps(flipped, false)
  await afterPaid(flipped._id)
  await finishSettlement(flipped._id, token)
  return { status: 200, body: { success: true, paymentMode: 'cash', paymentStatus: 'paid', cashToCollect: due, commission, driverWalletBalance: bal ?? 0 } }
}

/** collect-cash's money step (step 'cash' on the driver), from the pending figures. */
async function collectCashSteps(ride: any, repair: boolean): Promise<{ bal?: number; commission: number }> {
  const commission = Number(ride.pendingCommission) || 0
  const earning = Number(ride.pendingDriverEarning) || 0
  const f = { commission, coupon: Math.max(0, Number(ride.pendingCoupon) || 0), driverEarning: earning, fare: Number(ride.totalFare) || 0 }
  await failpoint('cash-after-flip', ride._id)
  const bal = await settleCashOnDriver(ride, ride.driverId, f, Number(ride.commissionPercent) || 0, repair)
  if (f.coupon > 0) await Ride.updateOne({ _id: ride._id }, { $set: { couponReimbursed: f.coupon } })
  return { bal, commission }
}

// A prepaid trip's shortfall taken in cash: the driver already holds exactly
// what they were not credited at completion, so only the status moves.
async function collectShortfallCash(ride: any): Promise<SettleResult> {
  const token = newToken()
  const flipped: any = await Ride.findOneAndUpdate(
    { _id: ride._id, status: 'completed', prepaidShortfall: true, paymentStatus: 'pending', 'onlinePayment.paymentId': { $exists: false } },
    { $set: { paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date(), cashCollectedAt: new Date(), settlePending: true, settleQueuedAt: new Date(), settleToken: token } },
    { returnDocument: 'after' },
  ).lean()
  if (!flipped) {
    const now: any = await Ride.findById(ride._id).select('paymentStatus onlinePayment').lean()
    if (now?.onlinePayment?.paymentId) return { status: 409, body: { error: 'The rider has just paid online', code: 'paidOnline' } }
    return { status: 400, body: { error: 'This ride is already paid', code: 'alreadyPaid' } }
  }
  await afterPaid(flipped._id)
  await finishSettlement(flipped._id, token)
  const due = Number(flipped.amountDue) || 0
  const d: any = await Driver.findById(flipped.driverId).select('walletBalance').lean()
  return { status: 200, body: { success: true, paymentMode: 'cash', paymentStatus: 'paid', cashToCollect: due, commission: 0, driverWalletBalance: d?.walletBalance ?? 0 } }
}

/**
 * The rider pays a COMPLETED, unpaid wallet ride from their Gora wallet
 * (/wallet/pay with a rideId). Only a completed ride: before that the amount is
 * not final (extensions, waiting, extras) — the driver's End settles a wallet
 * ride itself. The amount is the server's amountDue, debited once under the
 * claim key `ride:<id>` that /complete uses too; the driver is credited what
 * was left pending (a prepaid trip's shortfall). A debit that loses the race to
 * another settlement is refunded at once — unless that settlement was the
 * End's own wallet step, which counted THIS debit (riderWalletDebit set).
 */
export async function payRideFromWallet(rideId: string, userId: string, note = 'Ride payment'): Promise<SettleResult> {
  const ride: any = await Ride.findById(rideId).lean()
  if (!ride) return { status: 404, body: { error: 'Ride not found' } }
  if (String(ride.riderId || '') !== String(userId)) return { status: 403, body: { error: 'Not your ride', code: 'NOT_PARTICIPANT' } }
  const balanceOf = async () => ((await User.findById(userId).select('walletBalance').lean()) as any)?.walletBalance || 0

  const claimKey = `ride:${rideId}`
  // Paid already: by the End's wallet step / an earlier /wallet/pay (their
  // debit rows carry ref <rideId>). Not the outstation prepayment linked to
  // this ride (lib/prepay re-tags its debit to ref <rideId>) — a trip whose
  // prepayment fell short still owes its shortfall — and not split shares.
  const ownDebits: any[] = await WalletTransaction.find({ userId, type: 'debit', source: 'ride', ref: rideId }).select('_id note ref').lean()
  const paidByDebit = ownDebits.some(d => !isSplitShareDebit(d) && !(ride.prepaidVia === 'wallet' && String(d._id) === String(ride.prepaidRef || '')))
  const already =
    ride.paymentStatus === 'paid' ||
    (ride.riderWalletDebit || 0) > 0 ||
    paidByDebit ||
    !!(await User.exists({ _id: userId, walletRechargeRefs: claimKey }))
  if (already) return { status: 200, body: { success: true, alreadyPaid: true, balance: await balanceOf() } }
  if (ride.status !== 'completed') {
    return { status: 409, body: { error: 'This ride can be paid once it has ended', code: 'notPayableYet', rideStatus: ride.status } }
  }
  if (ride.paymentMode !== 'wallet') return { status: 400, body: { error: 'This ride is not paid by wallet' } }
  const amt = ride.amountDue != null ? Math.max(0, Math.round(money(ride.amountDue))) : riderAmountDue(ride)
  if (amt <= 0) return { status: 200, body: { success: true, alreadyPaid: true, balance: await balanceOf() } }

  const updated: any = await User.findOneAndUpdate(
    { _id: userId, walletBalance: { $gte: amt }, walletRechargeRefs: { $ne: claimKey } },
    { $inc: { walletBalance: -amt }, $push: { walletRechargeRefs: claimKey } }, { returnDocument: 'after' },
  ).select('walletBalance').lean()
  if (updated) updated.walletBalance = await snapPaise(User, updated._id, 'walletBalance', updated.walletBalance)
  if (!updated) {
    const u: any = await User.findById(userId).select('walletBalance walletRechargeRefs').lean()
    if (!u) return { status: 404, body: { error: 'User not found' } }
    if ((u.walletRechargeRefs || []).includes(claimKey)) return { status: 200, body: { success: true, alreadyPaid: true, balance: u.walletBalance || 0 } }
    return { status: 402, body: { error: 'Insufficient wallet balance', balance: u.walletBalance || 0, amountDue: amt } }
  }
  const row: any = await WalletTransaction.create({
    userId, type: 'debit', amount: amt, balanceAfter: updated.walletBalance,
    note, source: 'ride', ref: rideId,
  })
  const token = newToken()
  const flipped: any = await Ride.findOneAndUpdate(
    { _id: rideId, status: 'completed', paymentMode: 'wallet', paymentStatus: { $ne: 'paid' } },
    {
      $set: {
        paymentStatus: 'paid', awaitingPayment: false, paidAt: new Date(), riderWalletDebit: amt,
        // A prepaid trip's shortfall: the driver's pending credit is now due.
        ...(ride.prepaidShortfall ? { settlePayStep: 'p' } : {}),
        settlePending: true, settleQueuedAt: new Date(), settleToken: token,
      },
    },
    { returnDocument: 'after' },
  ).lean()
  if (!flipped) {
    const cur: any = await Ride.findById(rideId).select('paymentStatus paymentMode riderWalletDebit').lean()
    if (cur?.paymentStatus === 'paid' && cur.paymentMode === 'wallet' && (Number(cur.riderWalletDebit) || 0) > 0) {
      // The End's wallet step saw this debit's claim key and settled the ride
      // with it: this debit IS the payment — nothing to give back.
      return { status: 200, body: { success: true, amount: amt, balance: updated.walletBalance } }
    }
    // Settled some other way in between: give this debit straight back.
    const back: any = await User.findByIdAndUpdate(userId, { $inc: { walletBalance: amt } }, { returnDocument: 'after' }).select('walletBalance').lean()
    if (back) back.walletBalance = await snapPaise(User, back._id, 'walletBalance', back.walletBalance)
    await WalletTransaction.updateOne({ _id: row._id }, { $set: { ref: `void:${rideId}` } })
    await WalletTransaction.create({
      userId, type: 'credit', amount: amt, balanceAfter: back?.walletBalance || 0,
      note: 'Refund: this ride was already paid', source: 'refund', ref: `refund:${rideId}:walletpay:${row._id}`,
    })
    return { status: 200, body: { success: true, alreadyPaid: true, balance: back?.walletBalance || 0 } }
  }
  // Only a prepaid trip's shortfall left a driver credit pending; any other
  // completed wallet ride is credited by the End's own steps.
  if (flipped.prepaidShortfall && flipped.driverId) await walletShortfallStep(flipped, false)
  await afterPaid(flipped._id)
  await finishSettlement(flipped._id, token)
  return { status: 200, body: { success: true, amount: amt, balance: updated.walletBalance } }
}

/** A prepaid trip's shortfall paid from the wallet: the driver's pending credit (step 'p'). */
async function walletShortfallStep(ride: any, repair: boolean): Promise<void> {
  await failpoint('wallet-after-flip', ride._id)
  const earning = money(ride.pendingDriverEarning)
  if (earning > 0) await creditDriver(ride, ride.driverId, earning, 'wallet', money(ride.totalFare), money(ride.pendingCommission), 'p', repair)
}

// ── Resume (cron) ────────────────────────────────────────────────────────────

/** Re-runs whatever a crash left of one ride's settlement (see top of file). */
async function resumeSettlement(leased: any): Promise<void> {
  const token = String(leased.settleToken || '')
  if (leased.status !== 'completed') {
    await Ride.updateOne({ _id: leased._id, settleToken: token }, { $set: { settlePending: false }, $unset: { settleLeaseAt: 1 } })
    return
  }
  if (leased.settleFig && !leased.settleSteps?.done) await runCompletionSteps(leased, { repair: true })
  const cur: any = await Ride.findById(leased._id).lean()
  if (cur.paymentStatus === 'paid' && cur.driverId) {
    if (cur.settlePayStep === 'p') {
      if (cur.paymentMode === 'online' && cur.onlinePayment?.settled) await finishOnlinePaid(cur, cur.onlinePayment, true)
      else if (cur.paymentMode === 'wallet' && cur.prepaidShortfall) await walletShortfallStep(cur, true)
    } else if (cur.settlePayStep === 'cash' && cur.paymentMode === 'cash') {
      await collectCashSteps(cur, true)
    }
  }
  // COD stamped by a run that did not finish it: whether the sender was paid
  // cannot be told safely, so an admin checks it.
  if (cur.service === 'delivery' && cur.codSettledAt && cur.codSenderCredited == null && cur.needsReview !== true) {
    await Ride.updateOne({ _id: cur._id, needsReview: { $ne: true } }, { $set: { needsReview: true, needsReviewAt: new Date(), reviewReason: 'cod_settlement_unfinished' } })
  }
  await afterPaid(cur._id)
  await finishSettlement(cur._id, token)
}

/**
 * Resumes settlements a crash left half-done (settlePending older than
 * SETTLE_RESUME_AFTER_MS), oldest first, one runner per ride (lease). A ride
 * that keeps failing is flagged needsReview ('settlement_stuck') after
 * SETTLE_REVIEW_AFTER attempts and left alone after SETTLE_MAX_ATTEMPTS.
 * Run by POST /api/cron/dispatch.
 */
export async function sweepUnfinishedSettlements(limit = 25, now: Date = new Date()): Promise<number> {
  const queuedBefore = new Date(now.getTime() - SETTLE_RESUME_AFTER_MS)
  const leaseCut = new Date(now.getTime() - SETTLE_LEASE_MS)
  const free = { $or: [{ settleLeaseAt: null }, { settleLeaseAt: { $lt: leaseCut } }] }
  const tries = { $or: [{ settleAttempts: null }, { settleAttempts: { $lt: SETTLE_MAX_ATTEMPTS } }] }
  const rows: any[] = await Ride.find({ settlePending: true, settleQueuedAt: { $lt: queuedBefore }, $and: [free, tries] })
    .sort({ settleQueuedAt: 1 }).select('_id').limit(limit).lean()
  let resumed = 0
  for (const r of rows) {
    const leased: any = await Ride.findOneAndUpdate(
      { _id: r._id, settlePending: true, $and: [free, tries] },
      { $set: { settleLeaseAt: now }, $inc: { settleAttempts: 1 } },
      { returnDocument: 'after' },
    ).lean()
    if (!leased) continue
    try {
      await resumeSettlement(leased)
      resumed++
    } catch (e) {
      console.error('[settle] resume failed', String(r._id), e)
      if ((Number(leased.settleAttempts) || 0) >= SETTLE_REVIEW_AFTER) {
        await Ride.updateOne({ _id: r._id, needsReview: { $ne: true } },
          { $set: { needsReview: true, needsReviewAt: new Date(), reviewReason: 'settlement_stuck' } }).catch(() => {})
      }
    }
  }
  return resumed
}
