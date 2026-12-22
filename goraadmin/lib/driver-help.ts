// ─────────────────────────────────────────────────────────────────────────────
// Batch D15: Captain Help Center.
//
// A captain stuck on the road posts what is wrong; approved, online captains
// within `radiusKm` are told (push) and see it in the app. One accepts — then
// each sees the other's name, phone and position. When the ASKER confirms they
// were helped, the admin's fee for that problem (settings.driverHelp.fees, 0 =
// free, the default for every type) moves from the asker's wallet to the
// helper's: two Transaction rows type 'help_fee'. Gora keeps nothing.
//
// Money safety: the fee is fixed when the request is made; asking for paid help
// needs that much in the wallet; the move happens once (feePaid claim); only
// the asker (or an admin) can complete; demo captains never pay or earn.
// ─────────────────────────────────────────────────────────────────────────────
import Driver from '@/models/Driver'
import HelpRequest from '@/models/HelpRequest'
import Transaction from '@/models/Transaction'
import { getSettingsAsync } from './settings'
import { crowKm } from './eta'
import { pushToDriverAsync } from './push'
import { driverMsg, helpTypeRef } from './driver-i18n'

export const HELP_TYPES = [
  { key: 'puncture', label: 'Flat tyre / puncture' },
  { key: 'battery', label: 'Battery down (jump start)' },
  { key: 'fuel', label: 'Out of fuel / CNG' },
  { key: 'breakdown', label: 'Vehicle breakdown' },
  { key: 'accident', label: 'Minor accident' },
  { key: 'other', label: 'Something else' },
] as const
export type HelpType = typeof HELP_TYPES[number]['key']
export const HELP_KEYS: string[] = HELP_TYPES.map(t => t.key)

export const HELP_DEFAULTS = { enabled: true, radiusKm: 5 }
export const HELP_RADIUS_MAX = 20
export const HELP_FEE_MAX = 2000
/** An open request with no taker this long is closed. */
export const HELP_OPEN_MIN = 45
/** Most captains told about one request. */
const HELP_PUSH_MAX = 25
/** A captain's position older than this does not count as "nearby". */
const HELP_FRESH_MS = 15 * 60_000

export type HelpSettings = { enabled: boolean; radiusKm: number; fees: Record<string, number> }

/** The settings from a stored section, defaults filled in. */
export function helpSettingsFrom(raw: any): HelpSettings {
  const r = Number(raw?.radiusKm)
  const fees: Record<string, number> = {}
  for (const k of HELP_KEYS) {
    const f = Number(raw?.fees?.[k])
    fees[k] = Number.isFinite(f) && f > 0 ? Math.min(HELP_FEE_MAX, Math.round(f)) : 0
  }
  return {
    enabled: raw?.enabled !== false,
    radiusKm: Number.isFinite(r) && r >= 1 ? Math.min(HELP_RADIUS_MAX, Math.round(r)) : HELP_DEFAULTS.radiusKm,
    fees,
  }
}

export async function helpSettings(): Promise<HelpSettings> {
  try { return helpSettingsFrom((await getSettingsAsync())?.driverHelp) } catch { return helpSettingsFrom(null) }
}

/** Checks an admin's save; { value } or { error }. */
export function cleanHelpSettings(b: any): { value: HelpSettings } | { error: string } {
  if (!b || typeof b !== 'object') return { error: 'Nothing to save' }
  if ('enabled' in b && typeof b.enabled !== 'boolean') return { error: 'On / off must be true or false' }
  const r = Number(b.radiusKm)
  if (!Number.isInteger(r) || r < 1 || r > HELP_RADIUS_MAX) return { error: `Radius must be a whole number of km from 1 to ${HELP_RADIUS_MAX}` }
  const fees: Record<string, number> = {}
  for (const k of HELP_KEYS) {
    const v = b.fees?.[k] === '' || b.fees?.[k] == null ? 0 : Number(b.fees[k])
    if (!Number.isInteger(v) || v < 0 || v > HELP_FEE_MAX) return { error: `Fee for "${labelOf(k)}" must be a whole number of rupees from 0 to ${HELP_FEE_MAX}` }
    fees[k] = v
  }
  return { value: { enabled: b.enabled !== false, radiusKm: r, fees } }
}

export function labelOf(type: any): string {
  return HELP_TYPES.find(t => t.key === type)?.label || 'Help'
}

/** Open, and not past its time. */
export function isLive(h: any, now = new Date()): boolean {
  return h?.status === 'open' && (!h.expiresAt || new Date(h.expiresAt).getTime() > now.getTime())
}

/** Closes open requests past their time (lazy — run on reads). */
export async function expireOldHelp(now = new Date()): Promise<void> {
  await HelpRequest.updateMany({ status: 'open', expiresAt: { $lte: now } }, { $set: { status: 'expired', cancelledAt: now, cancelledBy: 'system' } })
}

/** Approved, online captains near (lat, lng), nearest first (not `exceptId`). */
export async function captainsNear(lat: number, lng: number, radiusKm: number, opts: { exceptId?: any; isDemo?: boolean; limit?: number } = {}) {
  const dLat = radiusKm / 111
  const dLng = radiusKm / (111 * Math.max(0.2, Math.cos((lat * Math.PI) / 180)))
  const rows: any[] = await Driver.find({
    status: 'approved', isOnline: true,
    isDemo: opts.isDemo === true ? true : { $ne: true },
    ...(opts.exceptId ? { _id: { $ne: opts.exceptId } } : {}),
    currentLat: { $gte: lat - dLat, $lte: lat + dLat },
    currentLng: { $gte: lng - dLng, $lte: lng + dLng },
    locationUpdatedAt: { $gte: new Date(Date.now() - HELP_FRESH_MS) },
  }).select('_id name currentLat currentLng').limit(500).lean()
  return rows
    .map(d => ({ ...d, km: crowKm({ lat, lng }, { lat: d.currentLat, lng: d.currentLng }) }))
    .filter(d => d.km <= radiusKm)
    .sort((a, b) => a.km - b.km)
    .slice(0, opts.limit ?? HELP_PUSH_MAX)
}

/** Tells the captains near a new request (push). Returns how many. */
export async function notifyNearby(h: any, radiusKm: number): Promise<number> {
  if (typeof h.lat !== 'number' || typeof h.lng !== 'number') return 0
  // Not the asker, nor a captain who already said no (or withdrew).
  const skip = new Set((h.declinedBy || []).map(String))
  const near = (await captainsNear(h.lat, h.lng, radiusKm, { exceptId: h.driverId, isDemo: h.isDemo === true }))
    .filter(d => !skip.has(String(d._id)))
  const fee = Number(h.fee) || 0
  for (const d of near) {
    const params = { type: helpTypeRef(h.type), km: d.km.toFixed(1), fee }
    pushToDriverAsync(d._id, driverMsg(
      { key: 'help.near.title' },
      { key: fee > 0 ? 'help.near.bodyFee' : 'help.near.body', params },
      { channelId: 'ride_updates', data: { type: 'help_request', helpId: String(h._id) } },
    ))
  }
  return near.length
}

/**
 * The asker confirms they were helped (or an admin completes it): status done,
 * then — once — the fee from the asker's wallet to the helper's.
 * Returns the request after, or null when it was not 'accepted'.
 */
export async function completeHelp(id: any, filter: Record<string, any> = {}, now = new Date()) {
  const h: any = await HelpRequest.findOneAndUpdate(
    { _id: id, status: 'accepted', ...filter },
    { $set: { status: 'done', doneAt: now } },
    { returnDocument: 'after' },
  ).lean()
  if (!h) return null
  const fee = Math.round(Number(h.fee) || 0)
  if (fee > 0 && h.helperId && h.isDemo !== true) {
    const claim = await HelpRequest.updateOne({ _id: h._id, feePaid: { $ne: true } }, { $set: { feePaid: true } })
    if (claim.modifiedCount) {
      const label = labelOf(h.type)
      const a: any = await Driver.findByIdAndUpdate(h.driverId, { $inc: { walletBalance: -fee } }, { returnDocument: 'after' }).select('walletBalance').lean()
      await Transaction.create({ driverId: h.driverId, type: 'help_fee', amount: -fee, paymentMode: 'wallet',
        description: `Help from captain ${h.helperName || ''} (${label})`.replace('  ', ' '), balanceAfter: a?.walletBalance, ref: `help:${h._id}:paid` })
      const b: any = await Driver.findByIdAndUpdate(h.helperId, { $inc: { walletBalance: fee } }, { returnDocument: 'after' }).select('walletBalance').lean()
      await Transaction.create({ driverId: h.helperId, type: 'help_fee', amount: fee, paymentMode: 'wallet',
        description: `Helped captain ${h.askerName || ''} (${label})`.replace('  ', ' '), balanceAfter: b?.walletBalance, ref: `help:${h._id}:earned` })
      h.feePaid = true
    }
  }
  if (h.helperId) {
    pushToDriverAsync(h.helperId, driverMsg(
      { key: 'help.done.title' },
      fee > 0 && h.isDemo !== true
        ? { key: 'help.done.paid', params: { fee } }
        : { key: 'help.done.confirmed', params: { name: h.askerName || { key: 'help.theCaptain' } } },
      { channelId: 'ride_updates', data: { type: 'help_done', helpId: String(h._id) } },
    ))
  }
  return h
}

/** A request as a captain may see it: the other side's contact only once matched. */
export function helpView(h: any, me: string, extra: Record<string, any> = {}) {
  const mine = String(h.driverId) === me
  const helping = h.helperId && String(h.helperId) === me
  const matched = h.status === 'accepted' || h.status === 'done'
  return {
    id: String(h._id),
    type: h.type,
    label: labelOf(h.type),
    note: h.note || '',
    status: isLive(h) || h.status !== 'open' ? h.status : 'expired',
    fee: Number(h.fee) || 0,
    feePaid: h.feePaid === true,
    lat: h.lat, lng: h.lng,
    createdAt: h.createdAt, acceptedAt: h.acceptedAt || null, doneAt: h.doneAt || null,
    mine, helping: !!helping,
    askerName: h.askerName || '',
    askerPhone: helping && matched ? h.askerPhone || '' : '',
    helperName: h.helperName || '',
    helperPhone: mine && matched ? h.helperPhone || '' : '',
    ...extra,
  }
}
