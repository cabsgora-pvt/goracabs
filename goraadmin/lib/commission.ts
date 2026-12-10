// ─────────────────────────────────────────────────────────────────────────────
// Commission: who pays what, and the franchise's part of it.
//
// Rate (both modes):
//   • a driver with an active subscription pays the plan's
//     commissionPercentWhileActive (normally 0);
//   • otherwise the zone pricing commission for that vehicle + service, fixed
//     on the ride when it was booked (rides/book).
// The same rule is used for the whole ride (/complete) and for split-fare
// shares paid early (/split/pay), so a subscribed driver never pays
// commission on part of a fare.
//
// Franchise mode ON, and the ride's zone is held by a zone admin whose access
// is active (or in its read-only grace period):
//   • of each ride's commission, the zone admin's revenueSharePercent is theirs,
//     the rest is Gora's;
//   • a subscribed driver pays no ride commission, so instead the zone admin
//     gets the same % of the subscription price the driver paid while in their
//     zone.
// Each share is SNAPSHOTTED when it is earned (zone admin, %, base, ₹), so a
// later change of %, zones or mode never rewrites past months. Franchise mode
// OFF (or no eligible zone admin): the snapshot records ₹0 and all of it is
// Gora's. Nothing is paid automatically: lib/zone-admin computeSettlement adds
// the snapshots up per month and the super admin records payouts.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Zone from '@/models/Zone'
import ZoneAdmin from '@/models/ZoneAdmin'
import { isFranchiseMode } from './franchise'
import { accessState } from './zone-admin'

/** The fallback when a ride has no commission % and its zone sets none. */
export const DEFAULT_COMMISSION_PERCENT = 20

export function hasActiveSubscription(driver: any, now = Date.now()): boolean {
  return !!(driver && driver.subscriptionActive && driver.subscriptionExpiresAt
    && new Date(driver.subscriptionExpiresAt).getTime() > now)
}

/**
 * A pass works only in the zone it was bought in (Driver.subscriptionZoneId,
 * set at purchase). A pass from before this rule (no zone), or a ride / driver
 * with no zone, is not held back. Changing city ends the pass (lib/zone-switch);
 * this also covers a zone the admin changed, so the pass waits for its own city.
 */
export function passValidIn(driver: any, zoneId: any): boolean {
  const own = String(driver?.subscriptionZoneId || '')
  const here = String(zoneId || '')
  if (!own || !here) return true
  return own === here
}

/** Every service a Captain Pass can be limited to (admin → Driver app → plans). */
export const PASS_SERVICES = ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver']

/** The services a plan applies to, cleaned; [] = all services. */
export function passServicesOf(plan: any): string[] {
  const list: string[] = Array.isArray(plan?.services) ? plan.services.map((s: any) => String(s)) : []
  return Array.from(new Set(list.filter(s => PASS_SERVICES.includes(s))))
}

/**
 * Whether the driver's pass applies to this ride's service. The plan's
 * services are copied onto the driver at purchase (subscriptionServices); none
 * listed — or a pass bought before services were enforced — covers every
 * service, as the admin's "Applies to services (none = all)" says.
 */
export function passCoversService(driver: any, ride: any): boolean {
  const list = Array.isArray(driver?.subscriptionServices) ? driver.subscriptionServices.map((s: any) => String(s)) : []
  if (!list.length) return true
  return list.includes(String(ride?.service || 'taxi'))
}

/**
 * Whether the driver's subscription covers this ride. It must be active now,
 * apply to the ride's service, AND have started no later than the moment the
 * driver accepted the ride — so a 1-day pass bought half-way through a big
 * trip does not wipe its commission. Renewals keep subscriptionStartedAt
 * (subscription/buy only resets it on a fresh purchase), so a continuously
 * subscribed driver is unaffected. Rides with no acceptedAt (legacy) or
 * drivers with no start date keep the old rule.
 */
export function subscriptionCoversRide(driver: any, ride: any, now = Date.now()): boolean {
  if (!hasActiveSubscription(driver, now)) return false
  if (!passCoversService(driver, ride)) return false
  // Only in the pass's own city (the ride's zone is where it was booked).
  if (!passValidIn(driver, ride?.zoneId)) return false
  const accepted = ride?.acceptedAt ? new Date(ride.acceptedAt).getTime() : NaN
  const started = driver?.subscriptionStartedAt ? new Date(driver.subscriptionStartedAt).getTime() : NaN
  if (Number.isFinite(accepted) && Number.isFinite(started) && started > accepted) return false
  return true
}

/** The commission % this driver pays on this ride. */
export async function commissionPercentFor(driver: any, ride: any): Promise<number> {
  // A pass counts only while the admin's Captain Pass mode is ON
  // (lib/driver-gates); paused, its holders pay the normal commission.
  if (subscriptionCoversRide(driver, ride) && (await planRulesLazy()).captainPass) {
    return Math.max(0, Number(driver.subscriptionCommissionPercent) || 0)
  }
  if (ride.commissionPercent != null) return ride.commissionPercent
  const zone: any = ride.zoneId ? await Zone.findById(ride.zoneId).select('pricing').lean() : null
  const p = zone?.pricing?.find((x: any) => x.vehicleTypeName === ride.vehicleType && x.service === ride.service && x.isActive !== false)
  return p?.commissionPercent != null ? p.commissionPercent : DEFAULT_COMMISSION_PERCENT
}

export type FranchiseShare = {
  zoneAdminId: mongoose.Types.ObjectId | null
  zoneId: mongoose.Types.ObjectId | null
  percent: number
  base: number     // ₹ the % applies to (ride commission, or subscription price)
  amount: number   // ₹ owed to the zone admin
  at: Date
}

/**
 * The franchise share of `base` ₹ earned in `zoneId` right now. Always returns
 * a snapshot — ₹0 with zoneAdminId null when franchise mode is off or no
 * eligible zone admin holds the zone.
 */
export async function franchiseShareFor(zoneId: any, base: number): Promise<FranchiseShare> {
  const at = new Date()
  const zid = zoneId && mongoose.isValidObjectId(String(zoneId)) ? new mongoose.Types.ObjectId(String(zoneId)) : null
  const none: FranchiseShare = { zoneAdminId: null, zoneId: zid, percent: 0, base: Math.max(0, base || 0), amount: 0, at }
  if (!zid || !(base > 0)) return none
  if (!(await isFranchiseMode())) return none
  const admin: any = await ZoneAdmin.findOne({ zoneIds: zid }).select('status subscriptionEndAt revenueSharePercent').lean()
  if (!admin) return none
  const state = accessState(admin)
  if (state !== 'active' && state !== 'grace') return none
  const percent = Math.min(100, Math.max(0, Number(admin.revenueSharePercent) || 0))
  const amount = Math.round(base * percent) / 100
  return { zoneAdminId: admin._id, zoneId: zid, percent, base, amount, at }
}

// driver-gates imports this module, so it is loaded lazily here (no cycle).
async function planRulesLazy(): Promise<{ captainPass: boolean; commission: boolean }> {
  try {
    const m = await import('./driver-gates')
    return await m.planRules()
  } catch {
    return { captainPass: true, commission: true }
  }
}
