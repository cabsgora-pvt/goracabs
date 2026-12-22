// What a DRIVER may read of a ride. The pickup OTP and the parcel drop OTP are
// read out by the rider / receiver; a driver who could fetch them would make
// the check pointless. Every driver-facing ride response goes through here.
import { NextRequest } from 'next/server'
import { requireAdmin, requireDriverAuth, requireRiderSession } from './auth'

import { randomBytes } from 'crypto'

const DRIVER_HIDDEN = [
  'otp', 'dropOtp', 'otpAttempts', 'dropOtpAttempts', 'receiverPhoneNorm', 'refundLeaseAt',
  // The rider's money / promo / share link are none of the driver's business.
  'couponCode', 'couponSource', 'onlinePayment', 'prepaidRef', 'prepaidVia', 'prepaidUnlinked',
  'prepaidCaptured', 'prepaidExcessRefunded', 'shareToken', 'clientRequestId', 'issueReports',
  'refundAttempts', 'refundNextAt', 'unreachableCancelAt',
  // Fix s2: other drivers' cancels and the admin's face-check flag.
  'driverCancels', 'faceCheckFlag',
  // RideCheck answers (a rider's "Get help" must never reach the driver) and
  // the rider's auto-share with their contacts (lib/ride-check, lib/trip-share).
  'rideChecks', 'rideCheckTrack', 'rideCheckOpenAt', 'autoShare', 'riderAppVersion',
  // The round trip km record (lib/trip-km) is for the admin.
  'rtKm', 'rtKmRefused',
] as const

/** Phone fields on a ride, shown only while the trip is live (accepted/arrived/ongoing). */
export const RIDE_PHONE_FIELDS = ['riderPhone', 'senderPhone', 'receiverPhone', 'driverPhone', 'passengerPhone'] as const

export function driverSafeRide<T extends Record<string, any>>(ride: T): T {
  if (!ride) return ride
  const out: any = { ...ride }
  for (const k of DRIVER_HIDDEN) delete out[k]
  // Split payers are the rider's contacts: never their phone numbers.
  if (Array.isArray(out.splitRequests)) {
    out.splitRequests = out.splitRequests.map((s: any) => {
      const { phone: _p, phoneNorm: _n, payerPhone: _pp, ...rest } = s || {}
      return rest
    })
  }
  return out
}

// What a RIDER may read of their own ride (C13): no commission, driver pay,
// settlement bookkeeping, dispatch internals or admin-only flags.
const RIDER_HIDDEN = [
  'commissionAmount', 'commissionPercent', 'driverEarning', 'pendingCommission', 'pendingDriverEarning',
  'franchiseShare', 'fleetShare', 'splitCommission', 'couponZoneAdminId', 'couponReimbursed',
  'cancellationDriverCredit', 'settleFig', 'settlePending', 'settleQueuedAt', 'settleToken',
  'settleLeaseAt', 'settleAttempts', 'settleSteps', 'settlePayStep', 'refundLeaseAt',
  'adminRefundLeaseAt', 'adminRefundTotal', 'refundAttempts', 'refundNextAt',
  'rejectedBy', 'offeredHistory', 'offeredTo', 'offeredAt', 'offerExpiresAt', 'offerRound', 'offerEtaMin',
  'driverCancels', 'driverCancelNoted', 'redispatchedAt', 'dispatchActivatedAt',
  'predictedEtaMin', 'pickupCrowKm', 'etaMinPerKm', 'etaFactorSource', 'etaPredictedAt',
  'actualPickupMin', 'etaErrorMin', 'observedMinPerKm',
  'faceVerifyDueAt', 'faceVerifyTriggered', 'faceCheckFlag', 'endedAwayFromDrop', 'endedAwayKm', 'cashDispute',
  'arrivedFarKm', 'arrivedUnverified', 'unreachableCancelAt', 'noDriverFlaggedAt',
  'reviewResolvedBy', 'reviewNote', 'adminNote', 'afterRideId',
  // RideCheck internals (the rider sees only their own pending question: rideCheck).
  'rideChecks', 'rideCheckTrack', 'rideCheckOpenAt', 'riderAppVersion',
  // The round trip km record (lib/trip-km) is for the admin.
  'rtKm', 'rtKmRefused',
] as const

/** A ride as its rider may see it (C13). Keeps everything the rider app reads. */
export function riderSafeRide<T extends Record<string, any>>(ride: T): T {
  if (!ride) return ride
  const out: any = { ...ride }
  for (const k of RIDER_HIDDEN) delete out[k]
  // Batch D11: the captain took this ride while finishing another trip nearby
  // (not which trip). Only until they reach the pickup.
  if (ride.afterRideId && ride.status === 'accepted') out.afterCurrentTrip = true
  if (out.fareBreakdown && typeof out.fareBreakdown === 'object' && 'commission' in out.fareBreakdown) {
    const { commission: _c, ...fb } = out.fareBreakdown
    out.fareBreakdown = fb
  }
  return out
}

/** Removes every phone number from a ride (and its delivery stops) — for a ride that is not live. */
export function withoutPhones<T extends Record<string, any>>(ride: T): T {
  if (!ride) return ride
  const out: any = { ...ride }
  for (const k of RIDE_PHONE_FIELDS) delete out[k]
  if (Array.isArray(out.deliveryStops)) out.deliveryStops = out.deliveryStops.map(({ receiverPhone: _r, ...s }: any) => s)
  return out
}

// ── Share link ───────────────────────────────────────────────────────────────
/** A fresh public share token: 24 random bytes (192 bit), url-safe. */
export function newShareToken(): string {
  return randomBytes(24).toString('base64url')
}
/** Plausible share token shape (avoids a DB lookup for junk). */
export function isShareToken(t: any): boolean {
  return typeof t === 'string' && /^[A-Za-z0-9_-]{22,64}$/.test(t)
}

// ── Review flags and new bookings ────────────────────────────────────────────
/** A ride flagged needsReview this long ago no longer stops its rider booking again. */
export const REVIEW_BLOCK_GRACE_MS = 30 * 60_000
const BLOCKING_STATUSES = ['pending', 'accepted', 'arrived', 'ongoing']

/** A booking due more than this far ahead is "booked for later" (C2): it does
 *  not block a ride now, and a ride now does not block it (rides/book). */
export const SCHEDULED_AHEAD_MS = 10 * 60 * 1000

/** When a ride is due: the earliest of scheduledAt / departureAt / hireStartAt, or null. */
export function rideStartsAt(ride: any): Date | null {
  let best: number | null = null
  for (const k of ['scheduledAt', 'departureAt', 'hireStartAt']) {
    const v = ride?.[k]
    if (!v) continue
    const t = new Date(v).getTime()
    if (Number.isFinite(t) && (best === null || t < best)) best = t
  }
  return best === null ? null : new Date(best)
}

/**
 * A pending / accepted ride booked for later: any of its due times is more
 * than SCHEDULED_AHEAD_MS ahead (the same rule as the rides/book query).
 */
export function isUpcoming(ride: any, now: Date = new Date()): boolean {
  if (!ride || !['pending', 'accepted'].includes(ride.status)) return false
  const later = now.getTime() + SCHEDULED_AHEAD_MS
  return ['scheduledAt', 'departureAt', 'hireStartAt'].some(k => {
    const v = ride[k]
    if (!v) return false
    const t = new Date(v).getTime()
    return Number.isFinite(t) && t > later
  })
}

/**
 * Does this ride stop its rider booking another one? Yes while it is
 * pending/accepted/arrived/ongoing — unless it was flagged needsReview more
 * than REVIEW_BLOCK_GRACE_MS ago (a stuck ride an admin has not resolved yet
 * must not lock the rider out), or it is booked for later (isUpcoming, C2).
 * rides/book applies the same rules in its active-ride query.
 */
export function blocksNewBooking(ride: any, now: Date = new Date()): boolean {
  if (!ride || !BLOCKING_STATUSES.includes(ride.status)) return false
  if (isUpcoming(ride, now)) return false
  if (ride.needsReview === true) {
    const at = ride.needsReviewAt ? new Date(ride.needsReviewAt).getTime() : 0
    if (now.getTime() - at >= REVIEW_BLOCK_GRACE_MS) return false
  }
  return true
}

/** Mongo filter twin of blocksNewBooking's review exception (AND it into the active-ride query). */
export function notStaleReviewFilter(now: Date = new Date()): Record<string, any> {
  return { $or: [{ needsReview: { $ne: true } }, { needsReviewAt: { $gt: new Date(now.getTime() - REVIEW_BLOCK_GRACE_MS) } }] }
}

export type RideActor = { role: 'rider' | 'driver' | 'admin'; id: string }

/**
 * Who is calling about this ride, derived from the token only:
 *   rider token  → 'rider'  (must be the ride's rider)
 *   driver token → 'driver' (must be the ride's assigned driver)
 *   admin token  → 'admin'
 * Returns { actor } or { status, error } to return as-is.
 */
export async function rideActor(
  req: NextRequest,
  ride: { riderId?: any; driverId?: any },
): Promise<{ actor: RideActor } | { status: number; error: string; code: string }> {
  const d = requireDriverAuth(req) as any
  if (d?.id) {
    if (ride.driverId && String(ride.driverId) === String(d.id)) return { actor: { role: 'driver', id: String(d.id) } }
    return { status: 403, error: 'Not your ride', code: 'NOT_PARTICIPANT' }
  }
  const u = (await requireRiderSession(req)) as any
  if (u?.id) {
    if (ride.riderId && String(ride.riderId) === String(u.id)) return { actor: { role: 'rider', id: String(u.id) } }
    return { status: 403, error: 'Not your ride', code: 'NOT_PARTICIPANT' }
  }
  const a = (await requireAdmin(req)) as any
  if (a?.id) return { actor: { role: 'admin', id: String(a.id) } }
  return { status: 401, error: 'Unauthorized', code: 'UNAUTHORIZED' }
}

export const ACTIVE_STATUSES = ['accepted', 'arrived', 'ongoing']

/**
 * An uploaded file reference, normalised to its relative "/uploads/<name>"
 * path, or null when it is anything else. The apps send either the relative
 * path /api/upload returned or that path prefixed with the server base URL
 * (AppConfig.imageUrl); only the path is kept, so a foreign host can never be
 * stored. The apps' imageUrl() turns the relative path back into a full URL.
 */
export function uploadPath(u: any): string | null {
  if (typeof u !== 'string' || u.length > 400) return null
  let path = u.trim()
  if (/^https?:\/\//i.test(path)) {
    try { path = new URL(path).pathname } catch { return null }
  }
  // /uploads/<file> (public) or /api/files/<name> (private uploads, served with auth).
  const ok = /^\/uploads\/[A-Za-z0-9._\-\/]+$/.test(path) || /^\/api\/files\/[A-Za-z0-9._\-]+$/.test(path)
  if (!ok || path.includes('..')) return null
  return path
}
export function isUploadPath(u: any): boolean { return uploadPath(u) !== null }
/** C9: a private upload (/api/files/<name>), never a public /uploads/ link. */
export function isPrivateUpload(u: any): boolean { return !!uploadPath(u)?.startsWith('/api/files/') }

/**
 * The value to STORE for an uploaded-file reference sent by an app, or null
 * when it is not one: a relative /uploads/… path as-is, or a full URL as-is
 * when it points at THIS server (its host is the request's host) and its path
 * is an /uploads/… file. Kept verbatim so app screens that show the stored
 * URL directly keep working.
 */
export function uploadRef(u: any, req: NextRequest): string | null {
  const path = uploadPath(u)
  if (!path) return null
  const raw = String(u).trim()
  if (!/^https?:\/\//i.test(raw)) return path
  try {
    const host = new URL(raw).host.toLowerCase()
    const own = [req.headers.get('x-forwarded-host'), req.headers.get('host'), req.nextUrl?.host]
      .filter(Boolean).map(h => String(h).split(',')[0].trim().toLowerCase())
    return own.includes(host) ? raw : path
  } catch { return null }
}
