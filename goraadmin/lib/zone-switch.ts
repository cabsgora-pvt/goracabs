// ─────────────────────────────────────────────────────────────────────────────
// City (zone) change by the driver, and "You are now in X Zone. Switch?".
//
// • The driver changes city in the app (Account → My zone, or Yes on the
//   popup). It applies at once (switchDriverZone): no admin approval — this
//   replaced the zone_change request for apps that know it (selfSwitch).
//   Refused during an active ride.
// • A Captain Pass works only in the zone it was bought in (lib/commission
//   passValidIn). Changing city ENDS the active pass — no refund. The app
//   shows the City Change Alert first (the pass, its days left, that it ends).
// • A driver WITHOUT the admin's automatic zone (lib/zone-auto moves those
//   silently) whose fixes stay inside another active zone for the admin's
//   time (Settings driverApp.zoneSwitchAskMin, default 30 min, 0 = off) is
//   asked once: Driver.zoneSwitchAsk, read by the app (GET /auth/driver/zone).
//   The stay must be continuous: a silence longer than ZONE_DWELL_GAP_MS
//   (offline, no fixes) or an impossible jump starts it again. "No" is kept
//   (zoneSwitchDeclined) until the driver leaves that zone.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Driver from '@/models/Driver'
import Zone from '@/models/Zone'
import Ride from '@/models/Ride'
import DriverSubscription from '@/models/DriverSubscription'
import AccountRequest from '@/models/AccountRequest'
import PushNotification from '@/models/PushNotification'
import { pointInPolygon, distanceKm } from '@/lib/geo'
import { maxPlausibleKm } from '@/lib/geo-guard'
import { activeZonesCached } from '@/lib/zone-auto'
import { hasActiveSubscription } from '@/lib/commission'
import { planRules } from '@/lib/driver-gates'

/** Ride statuses during which the city cannot change (lib/ride-view ACTIVE_STATUSES). */
export const ZONE_SWITCH_BLOCKING_STATUSES = ['accepted', 'arrived', 'ongoing']

export const ZONE_ASK_DEFAULT_MIN = 30
export const ZONE_ASK_MIN_MIN = 10
export const ZONE_ASK_MAX_MIN = 240
/** Fixes needed inside the other zone (as lib/zone-auto). */
export const ZONE_ASK_MIN_FIXES = 3
/** A longer silence between fixes (offline, phone off) restarts the stay. */
export const ZONE_DWELL_GAP_MS = 20 * 60_000
/** Fixes closer together than this are not written (fewer writes per ping). */
export const ZONE_DWELL_STEP_MS = 60_000

const DAY = 24 * 60 * 60 * 1000

/** The admin's wait before asking, in minutes: 0 = never ask; blank / bad =
 *  ZONE_ASK_DEFAULT_MIN; otherwise ZONE_ASK_MIN_MIN–ZONE_ASK_MAX_MIN. */
export function zoneAskMinutes(settings: any): number {
  const v = settings?.driverApp?.zoneSwitchAskMin
  if (v === undefined || v === null || v === '') return ZONE_ASK_DEFAULT_MIN
  const n = Number(v)
  if (!Number.isFinite(n)) return ZONE_ASK_DEFAULT_MIN
  if (n <= 0) return 0
  return Math.min(ZONE_ASK_MAX_MIN, Math.max(ZONE_ASK_MIN_MIN, Math.round(n)))
}

/** Whole days left on a pass expiring at `expiresAt` (a part day counts). */
export function passDaysLeft(expiresAt: any, now = Date.now()): number {
  const t = expiresAt ? new Date(expiresAt).getTime() : NaN
  if (!Number.isFinite(t) || t <= now) return 0
  return Math.ceil((t - now) / DAY)
}

/** The active pass as the City Change Alert shows it, or null. */
export function passInfo(d: any, zoneNames: Map<string, string>, now = Date.now()) {
  if (!hasActiveSubscription(d, now)) return null
  const zid = String(d.subscriptionZoneId || '')
  return {
    planName: String(d.subscriptionPlanName || ''),
    expiresAt: d.subscriptionExpiresAt,
    daysLeft: passDaysLeft(d.subscriptionExpiresAt, now),
    // The zone it works in ('' = a pass from before the rule: every zone).
    zoneId: zid,
    zoneName: zid ? (zoneNames.get(zid) || (String(d.zoneId) === zid ? String(d.zoneName || '') : '')) : '',
  }
}

const unsetAll = (d: any) => {
  const u: Record<string, 1> = {}
  if (d?.zoneDwell?.zoneId) u.zoneDwell = 1
  if (d?.zoneSwitchAsk?.zoneId) u.zoneSwitchAsk = 1
  if (d?.zoneSwitchDeclined?.zoneId) u.zoneSwitchDeclined = 1
  return u
}

/**
 * One stored fix of a driver (POST /auth/driver/location). `d` carries
 * zoneAuto zoneId zoneName zoneDwell zoneSwitchAsk zoneSwitchDeclined.
 * Returns 'asked' when this fix completed the stay and the ask was set.
 */
export async function trackZoneDwell(driverId: string, lat: number, lng: number, d: any, askMin: number, now = new Date()): Promise<'asked' | null> {
  if (!d || !Number.isFinite(lat) || !Number.isFinite(lng) || (lat === 0 && lng === 0)) return null
  // Automatic zone (admin) moves these drivers itself; the ask is off.
  if (d.zoneAuto || askMin <= 0) {
    const u = unsetAll(d)
    if (Object.keys(u).length) await Driver.updateOne({ _id: driverId }, { $unset: u })
    return null
  }
  const zones = await activeZonesCached()
  const here = { lat, lng }
  const inside = (z: any) => (z.polygonPath?.length || 0) >= 3 && pointInPolygon(here, z.polygonPath)
  const own = String(d.zoneId || '')
  const current = zones.find(z => String(z._id) === own)
  const target = current && inside(current) ? null : zones.find(z => String(z._id) !== own && inside(z))

  // At home, or in no zone: nothing to ask; a "No" ends with the stay.
  if (!target) {
    const u = unsetAll(d)
    if (Object.keys(u).length) await Driver.updateOne({ _id: driverId }, { $unset: u })
    return null
  }
  const tid = String(target._id)
  if (d.zoneSwitchDeclined?.zoneId === tid) return null

  const t = now.getTime()
  const dw = d.zoneDwell
  const lastAt = dw?.lastAt ? new Date(dw.lastAt).getTime() : NaN
  const restart = !dw?.zoneId || dw.zoneId !== tid || !dw.firstAt || !Number.isFinite(lastAt)
    || t - lastAt > ZONE_DWELL_GAP_MS
    || (dw.lastLat != null && dw.lastLng != null && distanceKm({ lat: dw.lastLat, lng: dw.lastLng }, here) > maxPlausibleKm(t - lastAt))
  if (restart) {
    const u: Record<string, 1> = {}
    if (d.zoneSwitchAsk?.zoneId && d.zoneSwitchAsk.zoneId !== tid) u.zoneSwitchAsk = 1
    if (d.zoneSwitchDeclined?.zoneId) u.zoneSwitchDeclined = 1
    await Driver.updateOne({ _id: driverId }, {
      $set: { zoneDwell: { zoneId: tid, zoneName: target.name, firstAt: now, lastAt: now, lastLat: lat, lastLng: lng, fixes: 1 } },
      ...(Object.keys(u).length ? { $unset: u } : {}),
    })
    return null
  }
  if (t - lastAt < ZONE_DWELL_STEP_MS) return null
  const fixes = (Number(dw.fixes) || 1) + 1
  const set: any = { 'zoneDwell.lastAt': now, 'zoneDwell.lastLat': lat, 'zoneDwell.lastLng': lng, 'zoneDwell.fixes': fixes }
  const due = d.zoneSwitchAsk?.zoneId !== tid
    && t - new Date(dw.firstAt).getTime() >= askMin * 60_000 && fixes >= ZONE_ASK_MIN_FIXES
  if (due) set.zoneSwitchAsk = { zoneId: tid, zoneName: target.name, at: now }
  const res = await Driver.updateOne({ _id: driverId, 'zoneDwell.zoneId': tid, zoneAuto: { $ne: true } }, { $set: set })
  return due && res.modifiedCount ? 'asked' : null
}

/** POST /auth/driver/zone/ask { zoneId, answer: 'no' }: not again while there. */
export async function declineZoneAsk(driverId: string, zoneId: string) {
  const now = new Date()
  const res = await Driver.updateOne(
    { _id: driverId, 'zoneSwitchAsk.zoneId': zoneId },
    { $set: { zoneSwitchDeclined: { zoneId, at: now } }, $unset: { zoneSwitchAsk: 1 } },
  )
  return res.modifiedCount > 0
}

export type SwitchOutcome = { status: number; body: any }

/**
 * The driver moves themselves to `toZoneId` now. Ends an active pass (no
 * refund) — unless the move is back to the city the pass was bought in (an
 * admin or automatic move took them away): there it works again. Withdraws a pending zone_change request, logs zoneHistory and the
 * driver's notification feed. A driver who is online stays online unless the
 * pass was required (admin: Captain Pass only) and has just ended.
 */
export async function switchDriverZone(driverId: string, toZoneId: unknown, via: 'manual' | 'popup'): Promise<SwitchOutcome> {
  const to = String(toZoneId || '')
  if (!mongoose.isValidObjectId(to)) return { status: 400, body: { error: 'Choose a city', code: 'BAD_ZONE' } }
  const zone: any = await Zone.findOne({ _id: to, isActive: true }).select('name').lean()
  if (!zone) return { status: 404, body: { error: 'This city is not available', code: 'ZONE_NOT_FOUND' } }
  const d: any = await Driver.findById(driverId)
    .select('zoneId zoneName isOnline subscriptionActive subscriptionExpiresAt subscriptionPlanName subscriptionZoneId')
    .lean()
  if (!d) return { status: 404, body: { error: 'Driver not found' } }
  if (String(d.zoneId || '') === to) return { status: 409, body: { error: `You are already in ${zone.name}`, code: 'SAME_ZONE' } }
  if (await Ride.exists({ driverId: { $in: [d._id, String(d._id)] }, status: { $in: ZONE_SWITCH_BLOCKING_STATUSES } })) {
    return { status: 409, body: { error: 'Finish your current ride before changing city', code: 'ON_RIDE' } }
  }

  const now = new Date()
  const zoneNames = new Map<string, string>([[to, zone.name]])
  const own = String(d.subscriptionZoneId || '')
  if (own && own !== to && own !== String(d.zoneId || '')) {
    const z: any = await Zone.findById(own).select('name').lean().catch(() => null)
    if (z?.name) zoneNames.set(own, z.name)
  }
  const info = passInfo(d, zoneNames, now.getTime())
  // Back to the pass's own city: it stays. Anywhere else it ends.
  const pass = info && !(info.zoneId && info.zoneId === to) ? info : null
  const rules = await planRules()
  // Captain Pass only (commission OFF): without a pass the driver cannot be
  // online, so an online driver whose pass ends here goes offline.
  const goOffline = !!pass && !!d.isOnline && !rules.commission

  const set: any = { zoneId: to, zoneName: zone.name }
  if (pass) Object.assign(set, { subscriptionActive: false, subscriptionExpiresAt: now })
  if (goOffline) set.isOnline = false
  const res = await Driver.updateOne(
    { _id: d._id, zoneId: d.zoneId ?? null },
    {
      $set: set,
      $unset: { zoneAutoCandidate: 1, zoneDwell: 1, zoneSwitchAsk: 1, zoneSwitchDeclined: 1 },
      $push: { zoneHistory: { from: d.zoneId || '', fromName: d.zoneName || '', to, toName: zone.name, by: via === 'popup' ? 'driver_popup' : 'driver', at: now } },
    },
  )
  if (!res.modifiedCount) return { status: 409, body: { error: 'Your city just changed. Please try again.', code: 'BUSY' } }

  if (pass) {
    await DriverSubscription.updateMany(
      { driverId: d._id, status: 'active' },
      { $set: { status: 'cancelled', endedAt: now, endReason: 'city_change' } },
    )
  }
  await AccountRequest.updateMany(
    { userType: 'driver', userId: d._id, kind: 'zone_change', status: 'pending' },
    { $set: { status: 'cancelled', handledAt: now, handledBy: 'self (changed city in the app)' } },
  ).catch(() => {})
  await PushNotification.create({
    title: 'City changed',
    message: pass
      ? `You changed your city from ${d.zoneName || 'your old city'} to ${zone.name}. Your Captain Pass (${pass.planName}) for ${pass.zoneName || d.zoneName || 'your old city'} has ended.`
      : info
        ? `You changed your city from ${d.zoneName || 'your old city'} to ${zone.name}. Your Captain Pass (${info.planName}) works here.`
        : `You changed your city from ${d.zoneName || 'your old city'} to ${zone.name}.`,
    target: 'specific', targetUserId: String(d._id), sentAt: now, deliveredCount: 1,
  }).catch(() => {})

  return {
    status: 200,
    body: {
      success: true, zoneId: to, zoneName: zone.name,
      passEnded: pass ? { planName: pass.planName, daysLeft: pass.daysLeft } : null,
      wentOffline: goOffline,
    },
  }
}
