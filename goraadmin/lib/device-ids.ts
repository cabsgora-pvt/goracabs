// ─────────────────────────────────────────────────────────────────────────────
// Device ids (fix round s2, C11).
//
// The apps send `x-device-id` (an install id). The server keeps the last
// DEVICE_ID_MAX distinct ids per rider in User.deviceIds (at OTP sign-in and
// at booking) and refuses, with 409 DEVICE_ALREADY_USED:
//   • applying a referral code when another account that shares a device id
//     already signed up with one;
//   • a once-per-rider coupon another account on the same device already used.
// Switch: settings.fraud.deviceChecks (default on). A request without the
// header is never blocked (old apps send none).
// ─────────────────────────────────────────────────────────────────────────────
import { NextRequest } from 'next/server'
import User from '@/models/User'
import Ride from '@/models/Ride'
import { safetySettings } from './safety-settings'

export const DEVICE_ID_MAX = 5
export const DEVICE_ALREADY_USED = 'DEVICE_ALREADY_USED'
const ID_RE = /^[A-Za-z0-9._:-]{1,128}$/

/** The request's device id, or null when missing or not a plausible id. */
export function deviceIdFrom(req: NextRequest | Request): string | null {
  const v = req.headers.get('x-device-id')
  if (typeof v !== 'string') return null
  const id = v.trim()
  return ID_RE.test(id) ? id : null
}

/** Adds the id to the rider's list (newest last, at most DEVICE_ID_MAX). Never throws. */
export async function rememberDevice(userId: any, deviceId: string | null): Promise<void> {
  if (!userId || !deviceId) return
  try {
    await User.updateOne(
      { _id: userId, deviceIds: { $ne: deviceId } },
      { $push: { deviceIds: { $each: [deviceId], $slice: -DEVICE_ID_MAX } } },
    )
  } catch { /* best effort */ }
}

/** The ids to check: this request's id plus the rider's stored ones. */
async function idsFor(userId: any, deviceId: string): Promise<string[]> {
  const u: any = userId ? await User.findById(userId).select('deviceIds').lean().catch(() => null) : null
  const ids = new Set<string>([deviceId, ...((u?.deviceIds || []) as string[])])
  return Array.from(ids).filter(Boolean)
}

/** Other accounts that share a device id with this request / rider. */
async function othersOnDevice(userId: any, deviceId: string): Promise<string[]> {
  const ids = await idsFor(userId, deviceId)
  const rows: any[] = await User.find({
    deviceIds: { $in: ids },
    ...(userId ? { _id: { $ne: userId } } : {}),
  }).select('_id').limit(50).lean()
  return rows.map(r => String(r._id))
}

/**
 * Referral (C11): has another account sharing a device with this request
 * already signed up with a referral code? False without the header or with
 * the check switched off.
 */
export async function deviceReferralUsed(req: NextRequest | Request, userId: any): Promise<boolean> {
  const deviceId = deviceIdFrom(req)
  if (!deviceId) return false
  if (!(await safetySettings()).fraud.deviceChecks) return false
  const ids = await idsFor(userId, deviceId)
  const hit = await User.exists({
    deviceIds: { $in: ids },
    referredBy: { $ne: null },
    ...(userId ? { _id: { $ne: userId } } : {}),
  })
  return !!hit
}

/**
 * Coupon (C11): has another account sharing a device with this request
 * already used this once-per-rider code (its claim is held, or a ride not
 * cancelled carries it)? False without the header or with the check off.
 */
export async function deviceCouponUsed(req: NextRequest | Request, userId: any, code: string): Promise<boolean> {
  const c = String(code || '').trim().toUpperCase()
  if (!c) return false
  const deviceId = deviceIdFrom(req)
  if (!deviceId) return false
  if (!(await safetySettings()).fraud.deviceChecks) return false
  const others = await othersOnDevice(userId, deviceId)
  if (!others.length) return false
  if (await User.exists({ _id: { $in: others }, walletRechargeRefs: `coupon:${c}` })) return true
  return !!(await Ride.exists({ riderId: { $in: others }, couponCode: c, status: { $ne: 'cancelled' } }))
}

export function deviceUsedReply(kind: 'referral' | 'coupon') {
  return {
    error: kind === 'referral'
      ? 'A referral code was already used on this phone.'
      : 'This coupon was already used on this phone.',
    code: DEVICE_ALREADY_USED,
  }
}
