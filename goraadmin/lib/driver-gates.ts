// ─────────────────────────────────────────────────────────────────────────────
// Who may go online / take a ride — two admin rules on top of the old gates.
//
// 1. Minimum wallet per service (Admin → Services → "Min driver wallet", in
//    ServiceConfig.minDriverWallet; 0 = none). A driver below a service's
//    minimum does not get that service's rides (offers, the request feed,
//    accept). Going online is refused only when NONE of the driver's services
//    is covered: they would get nothing.
//
// 2. Captain Pass / commission modes (Admin → Settings → Driver app,
//    settings.driverPlans {captainPass, commission}; both ON by default =
//    today's behaviour). At least one is always ON.
//      pass ON,  commission OFF → only drivers with an active pass go online
//      pass ON,  commission ON  → everyone (pass holders pay its commission,
//                                 the rest the zone commission)
//      pass OFF, commission ON  → everyone; a pass no longer counts — its
//                                 holders pay the normal commission, and no
//                                 new pass can be bought
// ─────────────────────────────────────────────────────────────────────────────
import ServiceConfig from '@/models/ServiceConfig'
import Settings from '@/models/Settings'
import { hasActiveSubscription, passValidIn } from './commission'

export const GATE_SERVICES = ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'] as const
export const SERVICE_LABEL: Record<string, string> = {
  taxi: 'taxi', rental: 'rental', outstation: 'outstation', delivery: 'parcel', hire_driver: 'Hire a Driver',
}
export const MAX_MIN_WALLET = 10000

// ── Minimum wallet per service ──
const TTL_MS = 30_000
let minCache: { at: number; mins: Record<string, number> } | null = null

/** Reads every service's minimum (cached 30 s). */
export async function warmServiceWalletMins(): Promise<Record<string, number>> {
  if (minCache && Date.now() - minCache.at < TTL_MS) return minCache.mins
  const rows: any[] = await ServiceConfig.find({}).select('service minDriverWallet').lean().catch(() => [])
  const mins: Record<string, number> = {}
  for (const r of rows) {
    const v = Math.round(Number(r?.minDriverWallet) || 0)
    if (v > 0) mins[String(r.service)] = Math.min(v, MAX_MIN_WALLET)
  }
  minCache = { at: Date.now(), mins }
  return mins
}

/** The service's minimum from the cache (0 before the first warm-up). */
export function serviceWalletMin(service: any): number {
  const key = String(service || 'taxi')
  return minCache?.mins[key] || 0
}

export function _clearWalletMinCache() { minCache = null }

/** The services a driver takes: their one active service, else taxi (unless
 *  the admin barred it) plus every opt-in service they turned on. */
export function driverTakes(driver: any): string[] {
  if (driver?.driverOnly) return ['hire_driver']
  if (driver?.activeService && (GATE_SERVICES as readonly string[]).includes(driver.activeService)) return [driver.activeService]
  const out: string[] = []
  if (driver?.allowTaxi !== false && driver?.acceptsTaxi !== false) out.push('taxi')
  if (driver?.acceptsRental && driver?.allowRental !== false) out.push('rental')
  if (driver?.acceptsOutstation && driver?.allowOutstation !== false) out.push('outstation')
  if (driver?.acceptsDelivery && driver?.allowDelivery !== false) out.push('delivery')
  if (driver?.acceptsHireDriver && driver?.allowHireDriver !== false) out.push('hire_driver')
  return out
}

/** Going online: refused only when every service the driver takes needs more
 *  in the wallet than they have (the smallest such minimum is named). */
export async function onlineWalletProblem(driver: any) {
  const mins = await warmServiceWalletMins()
  const services = driverTakes(driver)
  if (!services.length) return null
  const bal = Number(driver?.walletBalance) || 0
  const short = services.map(s => ({ s, min: mins[s] || 0 })).filter(x => x.min > bal)
  if (short.length < services.length) return null
  const lowest = short.sort((a, b) => a.min - b.min)[0]
  return {
    code: 'LOW_WALLET', minWallet: lowest.min, walletBalance: Math.round(bal), service: lowest.s,
    error: `Keep at least ₹${lowest.min} in your wallet to take ${SERVICE_LABEL[lowest.s] || lowest.s} rides. Your balance is ₹${Math.round(bal)}.`,
  }
}

/**
 * B7: the wallet block (global settings driverApp: on unless
 * walletBlockEnabled is false, at -maxNegativeWallet, default ₹500) — below
 * it no ride can be accepted (lib/dispatch driverEligibleFor WALLET_BLOCKED),
 * so going online is refused too. Same shape as onlineWalletProblem
 * (LOW_WALLET, which captain apps already handle); minWallet is the negative
 * floor, amountNeeded the whole rupees to add to reach it, walletBalance
 * (whole rupees) and maxNegativeWallet (the positive limit) for newer apps.
 */
export function walletBlockProblem(driver: any, settings: any) {
  const da = settings?.driverApp || {}
  const maxNeg = Math.abs(Number(da.maxNegativeWallet ?? 500))
  if (da.walletBlockEnabled === false || !Number.isFinite(maxNeg)) return null
  const bal = Number(driver?.walletBalance) || 0
  if (bal >= -maxNeg) return null
  return {
    code: 'LOW_WALLET', walletBlocked: true, minWallet: -maxNeg, maxNegativeWallet: maxNeg, walletBalance: Math.round(bal),
    amountNeeded: Math.ceil(-maxNeg - bal), service: driverTakes(driver)[0] || 'taxi',
    error: `Your wallet balance is ₹${Math.round(bal)}, below the allowed -₹${maxNeg}. Add at least ₹${Math.ceil(-maxNeg - bal)} to go online.`,
  }
}

/** One ride: refused when the driver's wallet is under its service's minimum. */
export async function rideWalletProblem(driver: any, ride: any) {
  await warmServiceWalletMins()
  const min = serviceWalletMin(ride?.service)
  const bal = Number(driver?.walletBalance) || 0
  if (min <= 0 || bal >= min) return null
  const svc = String(ride?.service || 'taxi')
  return {
    status: 403, code: 'LOW_WALLET', minWallet: min, walletBalance: Math.round(bal),
    error: `Keep at least ₹${min} in your wallet to take ${SERVICE_LABEL[svc] || svc} rides. Your balance is ₹${Math.round(bal)}.`,
  }
}

// ── Captain Pass / commission modes ──
export type PlanRules = { captainPass: boolean; commission: boolean }
let rulesCache: { at: number; rules: PlanRules } | null = null

/** The admin's modes (cached 10 s); both ON when never set. */
export async function planRules(): Promise<PlanRules> {
  if (rulesCache && Date.now() - rulesCache.at < 10_000) return rulesCache.rules
  const s: any = await Settings.findOne({ key: 'global' }).select('driverPlans').lean().catch(() => null)
  const rules = cleanPlanRules(s?.driverPlans)
  rulesCache = { at: Date.now(), rules }
  return rules
}

export function _clearPlanRulesCache() { rulesCache = null }

/** Saved / posted modes, cleaned: booleans, never both OFF (both ON then). */
export function cleanPlanRules(v: any): PlanRules {
  const captainPass = v?.captainPass !== false
  const commission = v?.commission !== false
  if (!captainPass && !commission) return { captainPass: true, commission: true }
  return { captainPass, commission }
}

/** Going online under the modes: only "pass ON, commission OFF" can refuse —
 *  a driver without an active pass for their current zone (a pass works only
 *  in the zone it was bought in, lib/commission passValidIn). */
export async function onlinePlanProblem(driver: any) {
  const rules = await planRules()
  if (rules.commission) return null
  if (hasActiveSubscription(driver) && passValidIn(driver, driver?.zoneId)) return null
  return { code: 'PASS_REQUIRED', error: 'Only Captain Pass drivers can take rides right now. Get a Captain Pass to go online.' }
}
