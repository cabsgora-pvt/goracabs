// ─────────────────────────────────────────────────────────────────────────────
// Money switches the admin controls (Settings → `fares`), all OFF by default so
// a deploy never changes what anyone pays:
//   surgeEnabled               — Zones → Surge rules raise taxi / parcel fares
//   cancellationFeeFromWallet  — a rider cancelling after a driver accepted
//                                pays the service's fee from their wallet
//                                (as far as the balance covers it), and the
//                                driver gets the fee minus commission
//   freeCancelSeconds          — a rider cancelling within this many seconds
//                                after a driver accepted pays no fee (0 = off;
//                                whole seconds 0–1800)
//   stopWaitMaxMinutes         — the most waiting minutes billed per stop on a
//                                multi-stop ride (after the free minutes);
//                                0 = no limit (as before), whole minutes 0–240
// ─────────────────────────────────────────────────────────────────────────────
import SurgePrice from '@/models/SurgePrice'
import Settings from '@/models/Settings'

export type FaresPolicy = { surgeEnabled: boolean; cancellationFeeFromWallet: boolean; freeCancelSeconds: number; stopWaitMaxMinutes: number }

export const MAX_FREE_CANCEL_SECONDS = 1800

/** settings.fares.freeCancelSeconds as saved: whole seconds 0–1800 (blank = 0). */
export function cleanFreeCancelSeconds(v: any): { value: number } | { error: string } {
  if (v === null || v === undefined || v === '') return { value: 0 }
  const n = Number(v)
  if (!Number.isFinite(n) || n < 0 || n > MAX_FREE_CANCEL_SECONDS) return { error: `Free cancel time must be 0–${MAX_FREE_CANCEL_SECONDS} seconds` }
  return { value: Math.round(n) }
}

export const MAX_STOP_WAIT_MINUTES = 240

/** settings.fares.stopWaitMaxMinutes as saved: whole minutes 0–240 (blank = 0 = no limit). */
export function cleanStopWaitMaxMinutes(v: any): { value: number } | { error: string } {
  if (v === null || v === undefined || v === '') return { value: 0 }
  const n = Number(v)
  if (!Number.isInteger(n) || n < 0 || n > MAX_STOP_WAIT_MINUTES) return { error: `Stop waiting limit must be a whole number of minutes from 0 to ${MAX_STOP_WAIT_MINUTES}` }
  return { value: n }
}

// Read straight from Mongo with a short cache of its own, so flipping a money
// switch takes effect within seconds on every route (the general settings
// cache keeps values for 30 s per route bundle).
const POLICY_CACHE_MS = 5_000
let policyCache: { at: number; value: FaresPolicy } | null = null

export async function faresPolicy(): Promise<FaresPolicy> {
  if (policyCache && Date.now() - policyCache.at < POLICY_CACHE_MS) return policyCache.value
  let f: any = {}
  try { f = ((await Settings.findOne({ key: 'global' }).select('fares').lean()) as any)?.fares || {} } catch { /* off */ }
  const free = cleanFreeCancelSeconds(f.freeCancelSeconds)
  const stopCap = cleanStopWaitMaxMinutes(f.stopWaitMaxMinutes)
  const value = {
    surgeEnabled: f.surgeEnabled === true, cancellationFeeFromWallet: f.cancellationFeeFromWallet === true,
    freeCancelSeconds: 'value' in free ? free.value : 0,
    stopWaitMaxMinutes: 'value' in stopCap ? stopCap.value : 0,
  }
  policyCache = { at: Date.now(), value }
  return value
}

const DAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday']
export const SURGE_MAX = 5

/** "19:30" → minutes after midnight, or null. */
function hm(s: any): number | null {
  const m = /^(\d{1,2}):(\d{2})$/.exec(String(s || '').trim())
  if (!m) return null
  const h = Number(m[1]), mi = Number(m[2])
  return h <= 24 && mi < 60 ? Math.min(24 * 60, h * 60 + mi) : null
}

/** India wall clock (IST, UTC+5:30) for `at`: day name and minute of the day. */
function ist(at: Date): { day: string; prev: string; min: number } {
  const t = new Date(at.getTime() + 330 * 60_000)
  const d = t.getUTCDay()
  return { day: DAYS[d], prev: DAYS[(d + 6) % 7], min: t.getUTCHours() * 60 + t.getUTCMinutes() }
}

/**
 * Whether an active rule covers the IST moment `at`. A window that runs past
 * midnight (19:00–06:00) belongs to the day it STARTS on: a Monday 19:00–06:00
 * rule covers Monday evening and the small hours of Tuesday. Equal start and
 * end = the whole day.
 */
export function surgeRuleCovers(rule: any, at: Date): boolean {
  if (!rule || rule.isActive === false) return false
  const s = hm(rule.startTime), e = hm(rule.endTime)
  if (s == null || e == null) return false
  const { day, prev, min } = ist(at)
  const on = (d: string) => !rule.dayOfWeek || rule.dayOfWeek === 'all' || rule.dayOfWeek === d
  if (s === e) return on(day)
  if (s < e) return on(day) && min >= s && min < e
  return (on(day) && min >= s) || (on(prev) && min < e)
}

/** The highest multiplier among `rules` covering `at`, or null for none (≤ 1). */
export function pickSurge(rules: any[], at: Date): { multiplier: number; reason: string } | null {
  let best: { multiplier: number; reason: string } | null = null
  for (const r of rules || []) {
    if (!surgeRuleCovers(r, at)) continue
    const m = Math.min(SURGE_MAX, Math.max(1, Number(r.surgeMultiplier) || 1))
    if (!best || m > best.multiplier) best = { multiplier: Math.round(m * 100) / 100, reason: String(r.reason || '') }
  }
  return best && best.multiplier > 1 ? best : null
}

/** Surge for a zone right now — null when the switch is off or no rule covers it. */
export async function surgeFor(zoneId: any, at = new Date()): Promise<{ multiplier: number; reason: string } | null> {
  if (!zoneId) return null
  if (!(await faresPolicy()).surgeEnabled) return null
  const rules = await SurgePrice.find({ zoneId, isActive: true }).lean().catch(() => [])
  return pickSurge(rules as any[], at)
}

/** Services surge applies to: the on-demand city ones. */
export const SURGE_SERVICES = ['taxi', 'delivery']
