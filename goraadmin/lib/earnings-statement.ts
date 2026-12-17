// ─────────────────────────────────────────────────────────────────────────────
// The driver's monthly earnings statement (GET /api/rides/driver/earnings/
// statement?month=YYYY-MM), which the driver app prints as a Gora Captain PDF.
//
// READ-ONLY: it only adds up what is stored; nothing here moves money.
//
// One IST calendar month (the current one up to today), the last
// STATEMENT_MONTHS months only. The ride figures and the per-day rows are
// lib/driver-earnings istRange — the exact code behind the Earnings screen's
// date range — so the statement and the Earnings screen show the same rides,
// earnings, cash / online split, commission, tips and incentives for the same
// month. On top of that:
//   • rides by service (Taxi, Parcel, …) with tolls and parking passed through,
//   • Captain Pass purchases (DriverSubscription rows bought that month),
//   • the wallet: every ledger row (Transaction) of the month by type, credits
//     and debits, and the withdrawals (requested, less any given back).
// Money words, exactly:
//   rideEarnings  = Σ driverEarning of completed rides (the Earnings screen)
//   grossFares    = rideEarnings + commission — what the rides billed: fares,
//                   tips, per-km tolls and parking (stored per ride as
//                   driverEarning = billed − commission, lib/settlement)
//   fares         = grossFares − tips − tolls − parking
//   totalEarnings = rideEarnings + incentives (the Earnings screen's total)
//   netEarnings   = totalEarnings − Captain Pass purchases
// Outstation tolls (tollCharge) the rider repays the driver in hand are not
// earnings (no commission, not in totalFare); listed apart.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import Transaction from '@/models/Transaction'
import DriverSubscription from '@/models/DriverSubscription'
import { IST_MS, istDay, istRange } from './driver-earnings'
import { captainIdOf } from './captain-id'

export const STATEMENT_MONTHS = 12
const MONTH_RE = /^(\d{4})-(\d{2})$/

/** 'YYYY-MM' of the IST month `back` months before `now`'s. */
export function istMonth(now: Date, back = 0): string {
  const ist = new Date(now.getTime() + IST_MS)
  const d = new Date(Date.UTC(ist.getUTCFullYear(), ist.getUTCMonth() - back, 1))
  return d.toISOString().slice(0, 7)
}

/** The months a statement can be asked for, newest first (this one included). */
export function statementMonths(now: Date = new Date()): string[] {
  return Array.from({ length: STATEMENT_MONTHS }, (_, i) => istMonth(now, i))
}

/**
 * The IST days a month's statement covers: the 1st to the last day, or to
 * today for the current month (as the Earnings screen's Month view).
 */
export function statementRange(month: any, now: Date = new Date()): { month: string; from: string; to: string } | { error: string } {
  const m = MONTH_RE.exec(String(month || ''))
  if (!m || Number(m[2]) < 1 || Number(m[2]) > 12) return { error: 'Pick a month like 2026-11' }
  const key = `${m[1]}-${m[2]}`
  if (!statementMonths(now).includes(key)) return { error: `Statements are available for the last ${STATEMENT_MONTHS} months` }
  const from = `${key}-01`
  const last = new Date(Date.UTC(Number(m[1]), Number(m[2]), 0)).toISOString().slice(0, 10)
  const today = istDay(now)
  return { month: key, from, to: last < today ? last : today }
}

const WALLET_LABEL: Record<string, string> = {
  ride_earning: 'Online ride earnings',
  commission: 'Commission on cash rides',
  recharge: 'Wallet recharges',
  withdrawal: 'Withdrawals',
  withdrawal_hold: 'Withdrawals requested',
  withdrawal_released: 'Withdrawals returned',
  subscription: 'Captain Pass (from wallet)',
  cod_remittance: 'Parcel cash on delivery sent to senders',
  admin_credit: 'Adjustments by Gora (credit)',
  admin_debit: 'Adjustments by Gora (debit)',
  split_reversal: 'Split fare reversals',
  cancellation_fee: 'Cancellation fees',
  incentive: 'Incentives',
  fleet_share: 'Fleet owner share',
  forfeit_on_deletion: 'Forfeited on account deletion',
  help_fee: 'Captain Help fees',
}
const WITHDRAWAL_TYPES = ['withdrawal', 'withdrawal_hold', 'withdrawal_released']
const SERVICE_ORDER = ['taxi', 'delivery', 'rental', 'outstation', 'hire_driver']
const serviceRank = (s: string) => { const i = SERVICE_ORDER.indexOf(s); return i < 0 ? SERVICE_ORDER.length : i }

const r0 = (v: any) => Math.round(Number(v) || 0)

/** The month's statement for one driver (see the header). */
export async function buildStatement(driver: any, month: string, now: Date = new Date()) {
  const range = statementRange(month, now)
  if ('error' in range) throw new Error(range.error)
  const driverId = new mongoose.Types.ObjectId(String(driver._id))
  const start = new Date(Date.parse(range.from + 'T00:00:00Z') - IST_MS)
  const end = new Date(Date.parse(range.to + 'T00:00:00Z') + 86400000 - IST_MS)

  // The Earnings screen's own figures for these days.
  const earn = await istRange(String(driver._id), range.from, range.to)
  const t = earn.totals as any

  const match = { driverId, status: 'completed', completedAt: { $gte: start, $lt: end } }
  const [svcRows, passes, txRows] = await Promise.all([
    Ride.aggregate([
      { $match: match },
      { $group: {
        _id: { $ifNull: ['$service', 'taxi'] },
        rides: { $sum: 1 },
        earning: { $sum: { $ifNull: ['$driverEarning', 0] } },
        commission: { $sum: { $ifNull: ['$commissionAmount', 0] } },
        tips: { $sum: { $ifNull: ['$tip', 0] } },
        tolls: { $sum: { $ifNull: ['$autoToll', 0] } },
        parking: { $sum: { $ifNull: ['$parkingCharge', 0] } },
        outstationTolls: { $sum: { $ifNull: ['$tollCharge', 0] } },
        cash: { $sum: { $cond: [{ $eq: ['$paymentMode', 'cash'] }, { $ifNull: ['$driverEarning', 0] }, 0] } },
        online: { $sum: { $cond: [{ $ne: ['$paymentMode', 'cash'] }, { $ifNull: ['$driverEarning', 0] }, 0] } },
        distanceKm: { $sum: { $ifNull: ['$distance', 0] } },
      } },
    ]),
    DriverSubscription.find({ driverId, createdAt: { $gte: start, $lt: end } })
      .select('planName price gstAmount total paidVia durationDays createdAt status').sort({ createdAt: 1 }).lean(),
    Transaction.aggregate([
      { $match: { driverId, createdAt: { $gte: start, $lt: end } } },
      { $group: {
        _id: '$type',
        credit: { $sum: { $cond: [{ $gt: ['$amount', 0] }, '$amount', 0] } },
        debit: { $sum: { $cond: [{ $lt: ['$amount', 0] }, '$amount', 0] } },
        count: { $sum: 1 },
      } },
    ]),
  ])

  const services = (svcRows as any[])
    .map(r => ({
      service: String(r._id || 'taxi'),
      rides: r.rides,
      grossFares: r0(r.earning + r.commission),
      commission: r0(r.commission),
      tips: r0(r.tips),
      tolls: r0(r.tolls),
      parking: r0(r.parking),
      earnings: r0(r.earning),
      cash: r0(r.cash),
      online: r0(r.online),
      distanceKm: Math.round((Number(r.distanceKm) || 0) * 10) / 10,
      outstationTolls: r0(r.outstationTolls),
    }))
    .sort((a, b) => serviceRank(a.service) - serviceRank(b.service))

  const sum = (k: 'tolls' | 'parking' | 'outstationTolls') => services.reduce((s, x) => s + x[k], 0)
  const tolls = sum('tolls'), parking = sum('parking')
  const grossFares = t.earning + t.commission
  const captainPasses = (passes as any[]).map(p => {
    const price = r0(p.price), gst = r0(p.gstAmount)
    return {
      planName: p.planName || 'Captain Pass', price, gst,
      total: Number(p.total) > 0 ? r0(p.total) : price + gst,
      paidVia: p.paidVia || 'wallet', days: Number(p.durationDays) || null, at: p.createdAt,
    }
  })
  const passTotal = captainPasses.reduce((s, p) => s + p.total, 0)

  const lines = (txRows as any[])
    .map(r => ({ type: String(r._id), label: WALLET_LABEL[String(r._id)] || String(r._id), credit: r0(r.credit), debit: r0(-r.debit), count: r.count }))
    .sort((a, b) => (b.credit + b.debit) - (a.credit + a.debit))
  const credits = lines.reduce((s, l) => s + l.credit, 0)
  const debits = lines.reduce((s, l) => s + l.debit, 0)
  const withdrawals = lines.filter(l => WITHDRAWAL_TYPES.includes(l.type)).reduce((s, l) => s + l.debit - l.credit, 0)

  const vehicleNumber = String(driver.vehicleRegistrationNumber || driver.vehicleNumber || '').toUpperCase()
  return {
    month: range.month,
    from: range.from,
    to: range.to,
    timezone: 'Asia/Kolkata',
    generatedAt: now.toISOString(),
    captain: {
      name: driver.name || '',
      captainId: driver.serialNo ? captainIdOf(driver.serialNo) : '',
      vehicleNumber,
      vehicleType: driver.selectedVehicleTypeName || driver.vehicleType || '',
      zone: driver.zoneName || '',
    },
    summary: {
      rides: t.rides,
      distanceKm: t.distanceKm,
      durationMin: t.durationMin,
      grossFares,
      fares: grossFares - t.tips - tolls - parking,
      tips: t.tips,
      tolls,
      parking,
      commission: t.commission,
      rideEarnings: t.earning,
      cash: t.cash,
      online: t.online,
      incentives: t.incentive,
      totalEarnings: t.earning + t.incentive,
      captainPass: passTotal,
      netEarnings: t.earning + t.incentive - passTotal,
      outstationTolls: sum('outstationTolls'),
    },
    services,
    captainPasses,
    wallet: { credits, debits, net: credits - debits, withdrawals, lines },
    // Every day of the range, as the Earnings screen's chart has them.
    days: (earn.days as any[]).map(d => ({
      date: d.date, rides: d.rides, earnings: d.earning, commission: d.commission, tips: d.tips,
      cash: d.cash, online: d.online, incentive: d.incentive,
    })),
  }
}
