export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import User from '@/models/User'
import Zone from '@/models/Zone'
import VehicleType from '@/models/VehicleType'
import { parcelMaxKgOf } from '@/lib/vehicle-tiers'
import { distanceKm, pointInPolygon } from '@/lib/geo'
// NB: local `roadDistanceKm` below is the trip distance — do not import the
// eta.ts helper of the same name into this file.
import { demoSide } from '@/lib/review-access'
import { availableDriverFilter, getEtaFactor, rankCandidates, refineCandidatesWithTraffic, MATRIX_REFINE, ETA_CONFIG } from '@/lib/eta'
import { holdOf, holdMessage } from '@/lib/account-hold'
import RidePreference from '@/models/RidePreference'
import { offerNext, withoutBusyDrivers, busyDriverIds, dispatchBoundsFor, cachedGlobalSettings } from '@/lib/dispatch'
import mongoose from 'mongoose'
import { chargedAtBooking, claimPrepayment, refundClaimedPrepayment, refundRefusedPrepayment, refundPrepayExcess, type Linked } from '@/lib/prepay'
import { quoteRental, type RentalQuote } from '@/lib/rental-pricing'
import { evaluatePromo, redeemPromo, releasePromo, type PromoResult } from '@/lib/promo'
import { deviceIdFrom, rememberDevice, deviceCouponUsed, deviceUsedReply } from '@/lib/device-ids'
import { verifyQuote, quoteCell, ENFORCE_QUOTES, stopsKey, weightKey, hireHours, parcelWeight } from '@/lib/quote'
import { limitHit, limitPeek } from '@/lib/rate-limit'
import { requireRider, requireActiveRider } from '@/lib/auth'
import { newRideOtp, ensureRidePin } from '@/lib/ride-otp'
import { withCors, corsOptions } from '@/lib/cors'
import { getSettingsAsync } from '@/lib/settings'
import { notStaleReviewFilter, SCHEDULED_AHEAD_MS, riderSafeRide } from '@/lib/ride-view'
import { normalizePhone } from '@/lib/phone'
import { surgeFor, SURGE_SERVICES } from '@/lib/fares-policy'
import { isServiceOff, SERVICE_OFF_MESSAGE } from '@/lib/service-switch'
import { hireRates } from '@/lib/ride-extras'
import { packageSizeLabel } from '@/lib/parcel-size-label'
import { roundTripDays } from '@/lib/round-trip'
import { PARKING_SERVICES, linesFromKey } from '@/lib/parking'

export async function OPTIONS() { return corsOptions() }

const MAX_TIP = 500
const MAX_COD = 10000
/** Upper bound on a prepayment that may back a booking; any excess over what
 *  the booking needs is refunded to the wallet at once. */
const MAX_PREPAY = 100000
// A booking more than SCHEDULED_AHEAD_MS ahead (lib/ride-view, shared with
// /rides/active) is a scheduled one: it does not block a live ride.
/** Rides one account may create per window (429 BOOKING_LIMIT beyond it). */
const BOOKING_LIMIT = { count: 10, windowMs: 10 * 60 * 1000 }
/** Scheduled rides (due more than SCHEDULED_AHEAD_MS ahead) a rider may hold
 *  open at once — pending or accepted (409 SCHEDULED_LIMIT beyond it). */
const MAX_OPEN_SCHEDULED = 3

// The reply for a booking that already exists (retry / same clientRequestId).
function duplicateReply(r: any) {
  return {
    success: true, duplicate: true,
    // C13: no commission figures for the rider.
    ride: riderSafeRide({
      id: r._id, otp: r.otp, status: r.status, fare: r.fare, tip: r.tip,
      totalFare: r.totalFare, distance: r.distance,
      duration: r.duration, routePolyline: r.routePolyline, fareBreakdown: r.fareBreakdown,
      couponCode: r.couponCode || '', couponDiscount: r.couponDiscount || 0,
      clientRequestId: r.clientRequestId,
    }),
  }
}

// Rider app builds before 1.2.2 send the picked wall-clock time with no zone
// ("2026-10-28T17:15:00.000"), which new Date() reads as UTC: a 5:15 PM IST
// hire was stored as 10:45 PM IST, and a rental's night charge was judged
// 5½ hours late. A zone-less time is the rider's IST wall clock.
function clientTime(v: unknown): Date | undefined {
  if (v == null || v === '') return undefined
  const s = String(v)
  const zoned = /(Z|[+-]\d{2}:?\d{2})$/i.test(s) || !s.includes('T')
  const d = new Date(zoned ? s : s + '+05:30')
  return isNaN(d.getTime()) ? undefined : d
}

// Helper: ask Google Directions for road distance + duration + polyline
async function fetchDirections(originLat: number, originLng: number, destLat: number, destLng: number) {
  try {
    const s: any = await getSettingsAsync()
    const key = s?.maps?.googleMapsApiKey || s?.maps?.javascriptApiKey || ''
    if (!key) return null
    const url = `https://maps.googleapis.com/maps/api/directions/json` +
      `?origin=${originLat},${originLng}` +
      `&destination=${destLat},${destLng}` +
      `&mode=driving&departure_time=now&traffic_model=best_guess` +
      `&key=${key}`
    // Bounded: a slow Google answer must not hold the booking (the client's
    // distance/duration are the fallback, as on any failure).
    const r = await fetch(url, { signal: AbortSignal.timeout(4000) })
    const data = await r.json()
    if (data.status !== 'OK' || !data.routes?.length) return null
    const leg = data.routes[0].legs?.[0] || {}
    return {
      polyline: data.routes[0].overview_polyline?.points || '',
      distanceKm: +((leg.distance?.value || 0) / 1000).toFixed(2),
      durationMin: Math.round(((leg.duration_in_traffic?.value ?? leg.duration?.value) || 0) / 60),
    }
  } catch (e) {
    console.error('[Directions in book] failed', e)
    return null
  }
}

// Keeps only active admin-defined preference keys that apply to this service.
async function cleanPreferences(raw: any, service: string): Promise<string[] | undefined> {
  if (!Array.isArray(raw) || raw.length === 0) return undefined
  const keys = raw.map((k: any) => String(k)).slice(0, 10)
  const rows: any[] = await RidePreference.find({ key: { $in: keys }, isActive: true }).select('key services').lean()
  const ok = rows.filter(r => !r.services?.length || r.services.includes(service)).map(r => r.key)
  return ok.length ? ok : undefined
}

// POST booking → creates ride (status pending). Online matching drivers pick it up via polling.
//
// Outstation is paid BEFORE this call (wallet or Razorpay). If the booking is
// then refused — account on hold, quote expired, any error — before a ride
// exists, that payment backs nothing, so it is given back to the rider's Gora
// wallet right here and the reply says so (`refunded`). Once a ride exists,
// its money is handled by linkPrepayment and the cancel refunds instead.
export async function POST(req: NextRequest) {
  let b: any
  try { b = await req.json() } catch { return withCors({ error: 'Invalid request' }, 400) }
  if (!b || typeof b !== 'object') return withCors({ error: 'Invalid request' }, 400)
  const ctx = { rideCreated: false, refundHandled: false }
  const res = await book(req, b, ctx)
  if (res.status < 400 || ctx.rideCreated || ctx.refundHandled) return res

  const auth = requireRider(req) as any
  if (!auth?.id) return res
  const refund = await refundRefusedPrepayment(String(auth.id), b)
  if (!refund) return res
  const body = await res.clone().json().catch(() => ({}))
  return withCors({ ...body, refunded: refund.amount, refundedTo: 'wallet', walletBalance: refund.balance }, res.status)
}

async function book(req: NextRequest, b: any, ctx: { rideCreated: boolean; refundHandled: boolean }) {
  try {
    await connectDB()

    // The rider is whoever the token says — never a riderId from the body —
    // and the account must still be usable (not blocked/deleted, session live).
    const active = await requireActiveRider(req)
    if (!active.ok) {
      return active.code === 'UNAUTHORIZED'
        ? withCors({ error: 'Please sign in to book', code: 'unauthorized' }, 401)
        : withCors({ error: active.error, code: active.code }, active.status)
    }
    const riderId = String(active.id)
    const user: any = await User.findById(riderId).lean().catch(() => null)
    if (!user) return withCors({ error: 'Please sign in to book', code: 'unauthorized' }, 401)
    if (user.status === 'deleted') return withCors({ error: 'This account has been deleted.' }, 403)
    const hold = holdOf(user)
    if (hold.held) return withCors({ error: holdMessage(hold), accountHold: true, holdKind: hold.kind }, 403)
    const riderName = user.name || (typeof b.riderName === 'string' ? b.riderName.slice(0, 80) : undefined)
    const riderPhone = user.phone

    // Booking for someone else (every service): the passenger's name and phone
    // go to the driver once the ride is accepted. Old apps send nothing (self);
    // the outstation screen used to send only the label 'Someone else'.
    const forOther = b.bookingFor === 'other' || b.bookingFor === 'Someone else'
    let passengerName: string | undefined, passengerPhone: string | undefined
    if (forOther) {
      passengerName = typeof b.passengerName === 'string' ? b.passengerName.trim().slice(0, 60) : ''
      passengerPhone = normalizePhone(b.passengerPhone) || undefined
      if (!passengerName || passengerName.length < 2 || !passengerPhone) {
        return withCors({ error: "Add the passenger's name and a valid 10-digit mobile number", code: 'PASSENGER_REQUIRED' }, 400)
      }
      if (passengerPhone === normalizePhone(riderPhone)) {
        return withCors({ error: 'That is your own number — choose "Myself" instead', code: 'PASSENGER_IS_RIDER' }, 400)
      }
    }

    // The start OTP (a parcel's collection OTP) is the rider's permanent ride
    // PIN, the same for every ride and service they book (Rapido-style). It
    // used to be a fresh code per ride, so riders never knew which to read out.
    // Made now if this rider has none yet. The attempt limits (lib/ride-otp)
    // are per ride, as before.
    const otp = (await ensureRidePin(riderId)) || newRideOtp()
    // A parcel's receiver handover OTP stays a fresh code per ride: it is
    // shared with whoever receives it.
    const dropOtp = newRideOtp()

    const service = b.service || 'taxi'
    if (!['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'].includes(service)) {
      return withCors({ error: 'Unknown service' }, 400)
    }
    // Admin → Services: a service switched off takes no bookings.
    if (await isServiceOff(service)) return withCors({ error: SERVICE_OFF_MESSAGE, code: 'SERVICE_OFF' }, 403)
    // A parcel's weight, as /fare/estimate checks it (lib/quote parcelWeight).
    let parcelKg = 0
    if (service === 'delivery') {
      const pw = parcelWeight(b.weightKg)
      if ('status' in pw) return withCors({ error: pw.error, code: pw.code, maxKg: pw.maxKg }, pw.status)
      parcelKg = pw.kg
      // The chosen vehicle type's own parcel limit (Admin → Vehicle types →
      // Parcel max kg; 0 = none), as /fare/estimate shows it.
      if (parcelKg > 0 && b.vehicleType) {
        const vt: any = await VehicleType.findOne({ name: String(b.vehicleType) }).select('parcelMaxKg').lean()
        const vtMax = parcelMaxKgOf(vt?.parcelMaxKg)
        if (vtMax > 0 && parcelKg > vtMax) {
          return withCors({ error: `${b.vehicleType} carries parcels up to ${vtMax} kg. Pick a bigger vehicle or a smaller size.`, code: 'VEHICLE_WEIGHT_LIMIT', maxKg: vtMax }, 400)
        }
      }
    }

    // ── Money fields the rider may set: bounded here ──
    let tip = 0
    if (b.tip != null && b.tip !== '') {
      tip = Number(b.tip)
      if (typeof b.tip === 'boolean' || !Number.isFinite(tip) || tip < 0 || tip > MAX_TIP) {
        return withCors({ error: `Tip must be between ₹0 and ₹${MAX_TIP}`, code: 'invalidTip' }, 400)
      }
      tip = Math.round(tip)
    }
    let itemValue = 0
    if (b.itemValue != null && b.itemValue !== '') {
      itemValue = Number(b.itemValue)
      if (!Number.isFinite(itemValue) || itemValue < 0) return withCors({ error: 'Invalid item value' }, 400)
    }
    let codAmount = 0
    if (b.codAmount != null && b.codAmount !== '' && Number(b.codAmount) !== 0) {
      codAmount = Number(b.codAmount)
      const cap = Math.min(itemValue > 0 ? itemValue : Infinity, MAX_COD)
      if (service !== 'delivery') return withCors({ error: 'Cash on delivery is only for parcels', code: 'invalidCod' }, 400)
      if (!Number.isFinite(codAmount) || codAmount < 0 || codAmount > cap) {
        return withCors({ error: `Cash on delivery must be between ₹0 and ₹${cap}`, code: 'invalidCod' }, 400)
      }
      codAmount = Math.round(codAmount)
    }

    // ── Idempotency: the same clientRequestId returns the ride it made ──
    const clientRequestId = typeof b.clientRequestId === 'string' && b.clientRequestId.trim()
      ? b.clientRequestId.trim().slice(0, 64) : undefined
    if (clientRequestId) {
      const prev: any = await Ride.findOne({ riderId, clientRequestId }).lean()
      if (prev) return withCors(duplicateReply(prev))
    }

    // A repeat of a booking already made: the app stops waiting after 20 s and
    // the rider taps Book again while the first request is still finishing.
    // Hand back that ride instead of creating a second one — but only for the
    // signed-in rider (the reply carries the pickup OTP), only when every part
    // of the booking matches (two parcels from home to two receivers are two
    // bookings), and never when this request carries its own prepayment: that
    // must be linked to a ride, not dropped.
    const sameTime = (a: unknown, stored: any) => {
      const x = clientTime(a)?.getTime() ?? null
      const y = stored ? new Date(stored).getTime() : null
      return x === y || (x !== null && y !== null && Math.abs(x - y) < 60_000)
    }
    const near = (aLat: any, aLng: any, bLat: any, bLng: any) =>
      (aLat == null && bLat == null) ||
      (aLat != null && bLat != null && distanceKm({ lat: aLat, lng: aLng }, { lat: bLat, lng: bLng }) < 0.1)
    if (b.pickupLat != null && b.pickupLng != null && !chargedAtBooking(service, b.paymentMode === 'cod' ? 'cash' : (b.paymentMode || 'cash'))) {
      const recent: any = await Ride.findOne({
        riderId, service, vehicleType: b.vehicleType, status: 'pending',
        createdAt: { $gte: new Date(Date.now() - 2 * 60 * 1000) },
      }).sort({ createdAt: -1 }).lean()
      const same = recent
        && near(b.pickupLat, b.pickupLng, recent.pickupLat, recent.pickupLng)
        && near(b.dropLat ?? b.pickupLat, b.dropLng ?? b.pickupLng, recent.dropLat, recent.dropLng)
        && sameTime(b.scheduledAt, recent.scheduledAt)
        && sameTime(b.departureAt, recent.departureAt)
        && sameTime(b.hireStartAt, recent.hireStartAt)
        && String(b.receiverPhone || '') === String(recent.receiverPhone || '')
        && Number(b.packageHours || 0) === Number(recent.packageHours || 0)
        && String(b.tripType || 'one_way') === String(recent.tripType || 'one_way')
      if (same) return withCors(duplicateReply(recent))
    }

    // C11: remember this phone's install id (best effort, never blocks).
    const deviceId = deviceIdFrom(req)
    await rememberDevice(riderId, deviceId)

    // ── C4: an unpaid online ride must be paid first ──
    // A completed ride paid online whose payment never came through (amountDue
    // still owed). Demo rides never block. Nothing is charged or changed here.
    const unpaid: any = await Ride.findOne({
      riderId, status: 'completed', paymentMode: 'online', paymentStatus: { $ne: 'paid' },
      amountDue: { $gt: 0 }, isDemo: { $ne: true },
    }).sort({ completedAt: -1 }).select('_id amountDue').lean()
    if (unpaid) {
      const due = Number(unpaid.amountDue) || 0
      const shown = Number.isInteger(due) ? String(due) : due.toFixed(2)
      return withCors({
        error: `Please pay ₹${shown} for your last ride before booking a new one.`,
        code: 'UNPAID_RIDE', rideId: String(unpaid._id), amountDue: due,
      }, 409)
    }

    // ── One live ride at a time (a future scheduled booking does not count) ──
    const soon = Date.now() + SCHEDULED_AHEAD_MS
    const isFuture = (v: unknown) => (clientTime(v)?.getTime() ?? 0) > soon
    const newIsScheduled = isFuture(b.scheduledAt) || isFuture(b.departureAt) || isFuture(b.hireStartAt)
    if (!newIsScheduled) {
      const later = new Date(soon)
      const active: any = await Ride.findOne({
        riderId, status: { $in: ['pending', 'accepted', 'arrived', 'ongoing'] },
        $nor: [
          { status: { $in: ['pending', 'accepted'] }, scheduledAt: { $gt: later } },
          { status: { $in: ['pending', 'accepted'] }, departureAt: { $gt: later } },
          { status: { $in: ['pending', 'accepted'] }, hireStartAt: { $gt: later } },
        ],
        // A ride flagged for review more than 30 min ago no longer blocks booking.
        $and: [notStaleReviewFilter()],
      }).select('_id status service').lean()
      if (active) {
        return withCors({
          error: 'You already have a ride in progress. Finish or cancel it before booking another.',
          code: 'activeRide', activeRideId: String(active._id), activeRideStatus: active.status,
        }, 409)
      }
    } else {
      // At most MAX_OPEN_SCHEDULED rides booked for later, open at once.
      const later = new Date(soon)
      const open = await Ride.countDocuments({
        riderId, status: { $in: ['pending', 'accepted'] },
        $or: [{ scheduledAt: { $gt: later } }, { departureAt: { $gt: later } }, { hireStartAt: { $gt: later } }],
      })
      if (open >= MAX_OPEN_SCHEDULED) {
        return withCors({
          error: `You already have ${open} rides booked for later. Cancel one to book another.`,
          code: 'SCHEDULED_LIMIT', limit: MAX_OPEN_SCHEDULED,
        }, 409)
      }
    }

    // Per account: at most BOOKING_LIMIT.count rides CREATED per window (each
    // created ride is counted below). Checked before anything is redeemed or
    // claimed, so a refusal here gives back a prepayment through the wrapper
    // above; a retry that found its ride above never gets here.
    if ((await limitPeek(`book:${riderId}`, BOOKING_LIMIT.windowMs)) >= BOOKING_LIMIT.count) {
      return withCors({
        error: 'Too many bookings in a short time. Please wait a few minutes and try again.',
        code: 'BOOKING_LIMIT', limit: BOOKING_LIMIT.count, windowMin: Math.round(BOOKING_LIMIT.windowMs / 60_000),
      }, 429)
    }

    // The zone the pickup is actually in, from its coordinates alone.
    let pickupZone: any = null
    if (b.pickupLat != null && b.pickupLng != null) {
      const zones = await Zone.find({ isActive: true }).lean() as any[]
      for (const z of zones) {
        if (z.polygonPath?.length >= 3 && pointInPolygon({ lat: b.pickupLat, lng: b.pickupLng }, z.polygonPath)) {
          pickupZone = z; break
        }
      }
      if (!pickupZone) {
        let nd = Infinity
        for (const z of zones) {
          const d = distanceKm({ lat: b.pickupLat, lng: b.pickupLng }, { lat: z.centerLat || 0, lng: z.centerLng || 0 })
          if (d < nd) { nd = d; pickupZone = z }
        }
        if (nd > 25) pickupZone = null
      }
    }

    // The ride's zone is where its pickup is. A zoneId in the body used to win:
    // no app sends one, but a crafted request could price a rental from a
    // cheaper zone's packages, or send the ride to another zone's drivers.
    const zone: any = pickupZone
    const zoneId = zone ? zone._id : undefined

    // Pricing row for this vehicle in this zone+service
    let pricingRow: any = null
    let commissionPercent = 20
    if (zone?.pricing) {
      // An inactive row (kept only for its rates) counts as no row.
      pricingRow = zone.pricing.find((x: any) => x.vehicleTypeName === b.vehicleType && x.service === service && x.isActive !== false) || null
      if (pricingRow?.commissionPercent != null) commissionPercent = pricingRow.commissionPercent
    }

    // Ask Google for actual road distance + duration + polyline (fallback to client-sent values)
    let routePolyline = ''
    let roadDistanceKm = b.distance
    let roadDurationMin = b.duration
    // Skip the (billed) Directions call when there is no real drop — rental
    // sends dropLat/dropLng equal to pickup, so this was one wasted Google
    // request per rental booking that only ever produced distance ≈ 0.
    const hasRealDrop = b.pickupLat != null && b.pickupLng != null
      && b.dropLat != null && b.dropLng != null
      && !(Math.abs(b.dropLat - b.pickupLat) < 1e-6 && Math.abs(b.dropLng - b.pickupLng) < 1e-6)
    if (hasRealDrop) {
      const dir = await fetchDirections(b.pickupLat, b.pickupLng, b.dropLat, b.dropLng)
      if (dir) {
        routePolyline = dir.polyline
        roadDistanceKm = dir.distanceKm
        roadDurationMin = dir.durationMin
      }
    }

    // Compute fare from pricing row + road distance/duration
    let computedFare = Number(b.fare) || 0
    let breakdown: any = null
    if (pricingRow && roadDistanceKm != null && roadDurationMin != null) {
      const base = pricingRow.baseFare || 0
      const perKm = pricingRow.perKm || 0
      const perMin = pricingRow.perMin || 0
      const minFare = pricingRow.minFare || 0
      const distanceCharge = +(roadDistanceKm * perKm).toFixed(2)
      const timeCharge = +(roadDurationMin * perMin).toFixed(2)
      let subtotal = +(base + distanceCharge + timeCharge).toFixed(2)
      if (subtotal < minFare) subtotal = minFare
      // Same surge as /fare/estimate (only used when the client sent no fare;
      // a quoted fare already carries it).
      const sg = SURGE_SERVICES.includes(service) ? await surgeFor(zone?._id) : null
      const surge = sg ? Math.round(subtotal * (sg.multiplier - 1)) : 0
      const tax = 0    // tax hook
      const total = +(subtotal + surge + tax).toFixed(2)
      const commission = +((total * commissionPercent) / 100).toFixed(2)
      breakdown = { base, perKm, perMin, minFare, distanceKm: roadDistanceKm, durationMin: roadDurationMin, distanceCharge, timeCharge, subtotal, surge, tax, commission }
      // Only override the client-sent fare when the client didn't send one (server is the source of truth going forward)
      if (!b.fare) computedFare = total
    }

    // ── Rental: price on the server, never from the request body ──
    // zone.pricing never holds rental rows, so the generic block above always
    // left the client's fare standing. Everything money-related for a rental is
    // recomputed here from the zone's configured packages.
    let rentalQuote: RentalQuote | null = null
    let promo: PromoResult | null = null
    let couponRedeemed = false
    if (service === 'rental') {
      // The night charge is judged from when the rental really starts: its
      // departure (or scheduled) time, but never a time already past — a stale
      // departureAt from the app used to price the night from the past.
      const asked = clientTime(b.departureAt) ?? clientTime(b.scheduledAt)
      const startAt = asked && asked.getTime() > Date.now() ? asked : new Date()
      rentalQuote = quoteRental({
        zone,
        vehicleType: b.vehicleType,
        hours: b.packageHours,
        startAt,
      })
      if (!rentalQuote) {
        return withCors({ error: 'No rental package available for this vehicle in this zone' }, 400)
      }
      computedFare = rentalQuote.fare
      commissionPercent = rentalQuote.commissionPercent
      if (!Number.isFinite(computedFare) || computedFare <= 0) {
        return withCors({ error: 'This fare is not valid. Please refresh and try again.', code: 'invalidFare' }, 400)
      }

      // A rental's fare has its (server-validated) coupon taken off here, as
      // before; every other service keeps the full fare (see below).
      promo = await evaluatePromo(b.couponCode, computedFare, pickupZone?._id, { service, riderId })  // where the pickup is, never a zone the client names
      // C11: a once-per-rider coupon is also once per phone.
      if (promo.applied && (promo.perRiderLimit || 1) <= 1 && (await deviceCouponUsed(req, riderId, promo.code))) {
        return withCors(deviceUsedReply('coupon'), 409)
      }
      if (promo.applied && !(await redeemPromo(promo, riderId))) promo = { ...promo, discount: 0, applied: false, reason: 'You have already used this code' }
      if (promo.applied) { couponRedeemed = true; computedFare = Math.max(0, computedFare - promo.discount) }
    }

    // ── Non-rental services: the fare must be one WE signed ──
    // book cannot recompute outstation/hire/delivery pricing without duplicating
    // those formulas (and risking drift from the quoted price), so /fare/estimate
    // signs the fare it just produced and we verify it here.
    let quoteWarning: string | null = null
    let signed: Record<string, string | number> | null = null
    if (service !== 'rental') {
      // Everything else that changes the price must match what was signed.
      const tripType = String(b.tripType || 'one_way')
      const x: Record<string, string | number> =
        service === 'outstation' ? { tripType, stops: stopsKey(Array.isArray(b.multiStops) && b.multiStops.length ? b.multiStops : b.stops) }
        : service === 'hire_driver' ? { tripType, hours: hireHours(b.hireTotalHours) }
        : service === 'delivery' ? { weight: weightKey(parcelKg), stops: stopsKey(b.stops) }
        : {}
      let check = verifyQuote(b.quoteToken, {
        service,
        vehicleType: b.vehicleType,
        // Hire is priced on hours alone, so /fare/estimate signs it without a
        // drop; the rider app still sends one (pickup again), so ignore it here.
        cell: service === 'hire_driver'
          ? quoteCell(b.pickupLat, b.pickupLng, null, null)
          : quoteCell(b.pickupLat, b.pickupLng, b.dropLat, b.dropLng),
        x,
      })
      // Taxi stops: installed rider apps quote WITHOUT stops and book with
      // them, so a stop-less quote is still accepted (logged); a quote that
      // was signed WITH stops must match them exactly.
      if (check.ok && service === 'taxi') {
        const want = stopsKey(b.stops)
        const got = String(check.x.stops ?? '')
        if (got !== want) {
          if (got) check = { ok: false, reason: 'Quote stops mismatch' }
          else console.warn('[book] taxi stops not in quote (old app)', { stops: want })
        }
      }
      // Outstation round trip priced on the rider's dates (lib/round-trip):
      // the booked dates must give the same days.
      if (check.ok && service === 'outstation' && check.x.dd != null && check.x.dd !== '') {
        const days = roundTripDays(b.departureAt, b.returnAt)
        if (String(days ?? '') !== String(check.x.dd)) check = { ok: false, reason: 'Quote dates mismatch' }
      }
      if (check.ok) {
        computedFare = check.fare        // authoritative: exactly what was quoted
        signed = check.x
      } else if (ENFORCE_QUOTES) {
        return withCors({ error: `Fare quote rejected: ${check.reason}. Please refresh and try again.` }, 400)
      } else {
        // Rollout grace: older app builds do not send a token yet. Log loudly so
        // the gap is visible, then flip ENFORCE_QUOTE_TOKEN=1 once they update.
        quoteWarning = check.reason
        console.warn('[book] unsigned fare accepted', { service, vehicleType: b.vehicleType, fare: computedFare, reason: check.reason })
      }
    }

    // Toll per km (lib/toll): inside the quoted price but kept apart from the
    // fare — no commission or coupon on it, all of it to the driver. Only from
    // a signed quote; an unsigned (old app) booking has none.
    const autoToll = ['taxi', 'delivery', 'outstation'].includes(service) ? Math.max(0, Math.round(Number(signed?.toll) || 0)) : 0
    if (autoToll > 0) computedFare = Math.round(computedFare - autoToll)
    // Airport / station parking (lib/parking): the same — inside the quoted
    // price, kept apart from the fare, all of it to the driver; where it
    // applies (parkingLines) comes from the signed quote too.
    const parkingCharge = (PARKING_SERVICES as readonly string[]).includes(service) ? Math.max(0, Math.round(Number(signed?.parking) || 0)) : 0
    const parkingLines = parkingCharge > 0 ? linesFromKey(signed?.pk) : []
    if (parkingCharge > 0) computedFare = Math.round(computedFare - parkingCharge)

    const fare = computedFare
    // Never a ride on a non-finite / zero / negative fare, whatever the quote
    // enforcement mode (an unsigned old-app fare included). A rental may reach
    // 0 only through its coupon (checked before the discount above).
    if (service !== 'rental' && (!Number.isFinite(fare) || fare <= 0)) {
      return withCors({ error: 'This fare is not valid. Please refresh and try again.', code: 'invalidFare' }, 400)
    }
    // The per-km breakdown above is the taxi formula. Every other service is
    // priced elsewhere (signed quote, rental packages), so on an outstation ride
    // it stored ₹2535 / commission 507 beside a fare of ₹3450. Keep only what is
    // true for those: the route measured and the fare actually booked.
    if (breakdown && service !== 'taxi') {
      breakdown = {
        distanceKm: breakdown.distanceKm, durationMin: breakdown.durationMin,
        subtotal: fare, surge: 0, tax: 0,
        commission: +((fare * commissionPercent) / 100).toFixed(2),
      }
    }
    // What the rider pays as booked: fare + tip + toll per km (lib/toll) + parking (lib/parking).
    const totalFare = fare + tip + autoToll + parkingCharge

    // ── Coupon, every service except rental (done above): validated and
    // redeemed on the server; the fare stays full and the discount comes off
    // what the rider pays at completion (lib/settlement.ts). Gora funds it.
    if (service !== 'rental') {
      promo = await evaluatePromo(b.couponCode, fare, pickupZone?._id, { service, riderId })
      // C11: a once-per-rider coupon is also once per phone.
      if (promo.applied && (promo.perRiderLimit || 1) <= 1 && (await deviceCouponUsed(req, riderId, promo.code))) {
        return withCors(deviceUsedReply('coupon'), 409)
      }
      if (promo.applied && !(await redeemPromo(promo, riderId))) promo = { ...promo, discount: 0, applied: false, reason: 'You have already used this code' }
      if (promo.applied) couponRedeemed = true
    }
    const couponDiscount = promo?.applied ? promo.discount : 0
    const releaseCoupon = async () => { if (couponRedeemed && promo) await releasePromo(promo.code, promo.source, riderId) }

    // ── Hire: hours and rate are the server's (signed quote / zone pricing) ──
    const hireTotalHours = service === 'hire_driver'
      ? (Number(signed?.hours) || hireHours(b.hireTotalHours)) : 0
    const hirePerHour = service === 'hire_driver'
      ? (signed?.perHour != null ? Number(signed.perHour) || 0 : hireRates(pricingRow, String(b.tripType || 'one_way') === 'round_trip').perHour) : 0

    // Installed builds of the rider app send 'cod' for a parcel with cash on
    // delivery switched on. The Ride schema only accepts cash / wallet / online,
    // so every such booking failed validation and was never created. With COD on,
    // the app has always collected the fare as cash, so that is what it is.
    const paymentMode = b.paymentMode === 'cod' ? 'cash' : (b.paymentMode || 'cash')
    if (!['cash', 'wallet', 'online'].includes(paymentMode)) { await releaseCoupon(); return withCors({ error: 'Invalid payment mode' }, 400) }

    // ── Charged at booking (outstation wallet/online): no verified payment
    // covering the fare, no ride. Claimed against the id the ride will get, so
    // one payment can back one ride only; a short payment is given back.
    const rideObjectId = new mongoose.Types.ObjectId()
    let linked: Linked | null = null
    // What must be prepaid: the whole trip as booked — fare + tip − coupon. The
    // tip is part of it: settlement credits the driver the tip, so prepaying
    // without it left Gora paying the driver's tip.
    let required = 0
    if (chargedAtBooking(service, paymentMode)) {
      required = Math.max(0, Math.round(fare + tip - couponDiscount + autoToll + parkingCharge))
      linked = await claimPrepayment({ _id: rideObjectId, service, paymentMode, fare, totalFare, createdAt: new Date(), maxPrepay: MAX_PREPAY }, riderId, b)
      if (!linked || linked.amount < required - 1) {
        await releaseCoupon()
        let refund = null
        if (linked) { refund = await refundClaimedPrepayment(riderId, linked); ctx.refundHandled = true }
        return withCors({
          error: linked
            ? `Your payment of ₹${linked.amount} does not cover the ₹${required} fare. It was added to your Gora wallet; please pay again.`
            : `Please pay ₹${required} to book this trip.`,
          code: 'prepaymentRequired', amountDue: required, fare, tip, couponDiscount, autoToll, parkingCharge,
          ...(refund ? { refunded: refund.amount, refundedTo: 'wallet', walletBalance: refund.balance } : {}),
        }, 402)
      }
    }

    let ride: any
    try {
    ride = await Ride.create({
      _id: rideObjectId,
      riderId, riderName, riderPhone,
      // C8: a reviewer demo rider's ride is a demo ride (isolated dispatch).
      ...(user.isDemo === true ? { isDemo: true } : {}),
      bookingFor: forOther ? 'other' : 'self',
      ...(forOther ? { passengerName, passengerPhone } : {}),
      pickupAddress: b.pickupAddress, dropAddress: b.dropAddress,
      pickupLat: b.pickupLat, pickupLng: b.pickupLng,
      dropLat: b.dropLat, dropLng: b.dropLng,
      service, vehicleType: b.vehicleType,
      fare, tip, totalFare, commissionPercent,
      distance: roadDistanceKm, duration: roadDurationMin,
      routePolyline,
      fareBreakdown: breakdown,
      paymentMode,
      zoneId, otp, status: 'pending',
      preferences: await cleanPreferences(b.preferences, service),
      preferFemaleDriver: !!b.preferFemaleDriver,
      // Outstation-only fields (silently ignored for other services)
      tripType: b.tripType || 'one_way',
      cityFrom: b.cityFrom,
      cityTo: b.cityTo,
      departureAt: clientTime(b.departureAt),
      returnAt: clientTime(b.returnAt),
      // Round trip: the days and the minimum km it was priced for (signed).
      ...(service === 'outstation' && String(b.tripType || '') === 'round_trip' && signed
        ? {
            ...(Number(signed.days) > 0 ? { rtDays: Math.round(Number(signed.days)) } : {}),
            ...(Number(signed.mk) > 0 ? { rtMinKm: Math.round(Number(signed.mk)) } : {}),
            // Batch C3: the km the fare covers + the extra km rate (signed).
            ...(Number(signed.ik) > 0 && Number(signed.xr) > 0
              ? { rtIncludedKm: Math.round(Number(signed.ik)), rtExtraKmRate: Number(signed.xr), rtGpsKm: 0 }
              : {}),
          }
        : {}),
      numPassengers: b.numPassengers || 1,
      multiStops: Array.isArray(b.multiStops) ? b.multiStops : [],
      // From the signed quote's breakdown only, never the body.
      nightHaltCharge: service === 'outstation' ? Number(signed?.nh) || 0 : 0,
      emptyReturnCharge: service === 'outstation' ? Number(signed?.er) || 0 : 0,
      // Rental-only fields — all server-derived, request body is not trusted
      packageHours: rentalQuote ? rentalQuote.hours : 0,
      packageKm: rentalQuote ? rentalQuote.km : 0,
      extraHourRate: rentalQuote ? rentalQuote.extraHourRate : 0,
      extraKmRate: rentalQuote ? rentalQuote.extraKmRate : 0,
      nightChargeRental: rentalQuote ? rentalQuote.nightCharge : 0,
      rentalPhase: service === 'rental' ? 'pending' : undefined,
      // Hire-a-driver fields
      hireStartAt: clientTime(b.hireStartAt),
      hireEndAt: clientTime(b.hireEndAt),
      hireTotalHours,
      hirePerHour,
      // The zone's hire extras now, so a later price change never alters this ride.
      hireRates: service === 'hire_driver' && pricingRow ? {
        nightCharge: Number(pricingRow.hireNightCharge) || 0,
        overtimePerHour: Number(pricingRow.hireOvertimePerHour) || 0,
        foodPerDay: Number(pricingRow.hireFoodPerDay) || 0,
        overnightCharge: Number(pricingRow.hireOvernightCharge) || 0,
      } : undefined,
      transmission: b.transmission || '',
      // Multi-stop (in-city)
      stops: Array.isArray(b.stops) && b.stops.length ? b.stops.map((s: any) => ({ address: s.address, lat: s.lat, lng: s.lng })) : undefined,
      // Delivery fields
      senderName: b.senderName, senderPhone: b.senderPhone,
      receiverName: b.receiverName, receiverPhone: b.receiverPhone,
      itemType: b.itemType, weightKg: service === 'delivery' ? parcelKg : (b.weightKg || 0),
      ...(autoToll > 0 ? { autoToll } : {}),
      ...(parkingCharge > 0 ? { parkingCharge, parkingLines } : {}),
      parcelPhotos: Array.isArray(b.parcelPhotos) ? b.parcelPhotos : [],
      dropOtp: service === 'delivery' ? dropOtp : undefined,
      deliveryPhase: service === 'delivery' ? 'pending' : undefined,
      packageSize: service === 'delivery' ? await packageSizeLabel(b.packageSize) : '',
      isFragile: !!b.isFragile,
      itemValue,
      codAmount,
      // A rental booked for a future departureAt is a SCHEDULED ride. It used to
      // land only in `departureAt` (an outstation field), leaving scheduledAt
      // unset — so a rental booked for next week was broadcast to drivers
      // immediately and then aged out of the feed after 15 minutes.
      scheduledAt: clientTime(b.scheduledAt)
        ?? (service === 'rental' && (clientTime(b.departureAt)?.getTime() ?? 0) > Date.now() + 60_000
            ? clientTime(b.departureAt)
            : undefined),
      deliveryStops: Array.isArray(b.deliveryStops) && b.deliveryStops.length ? b.deliveryStops : undefined,
      // Charged before booking: the verified payment claimed above. Only what
      // the booking needs is kept; the excess is refunded right after create.
      ...(linked ? {
        prepaidAmount: Math.min(linked.amount, required), prepaidVia: linked.via, prepaidRef: linked.ref,
        ...(linked.amount > required ? { prepaidCaptured: linked.amount } : {}),
      } : {}),
      prepaidUnlinked: false,
      couponCode: promo?.applied ? promo.code : undefined,
      couponDiscount,
      couponSource: promo?.applied ? promo.source : undefined,
      // A zone admin's own code: whose it is, fixed now, so the settlement takes
      // its discount out of THEIR share whatever happens to the zone's share.
      ...(promo?.applied && promo.zoneAdminId ? { couponZoneAdminId: promo.zoneAdminId } : {}),
      clientRequestId,
    })
    } catch (e: any) {
      await releaseCoupon()
      if (linked) { await refundClaimedPrepayment(riderId, linked); ctx.refundHandled = true }
      // Two requests with the same clientRequestId: the other one won.
      if (e?.code === 11000 && clientRequestId) {
        const prev: any = await Ride.findOne({ riderId, clientRequestId }).lean()
        if (prev) return withCors(duplicateReply(prev))
      }
      throw e
    }
    // From here the payment belongs to this ride — a later error must not
    // also refund it.
    ctx.rideCreated = true
    // Counts towards BOOKING_LIMIT (checked above).
    await limitHit(`book:${riderId}`, BOOKING_LIMIT.count, BOOKING_LIMIT.windowMs).catch(() => true)

    // Paid more than the booking needs: the excess goes back to the wallet now.
    let excessRefunded = 0
    if (linked && linked.amount > required) {
      const excess = Math.round((linked.amount - required) * 100) / 100
      const r = await refundPrepayExcess(riderId, linked, excess)
      if (r) {
        excessRefunded = r.amount
        await Ride.updateOne({ _id: ride._id }, { $set: { prepaidExcessRefunded: r.amount } }).catch(() => {})
      }
    }

    // Offer the ride to the best-ranked captain and push them, instead of
    // listing it to everyone at once. Best-effort: a dispatch failure must
    // never fail the booking — the ride simply stays in the open pool.
    let offeredDriverId: string | null = null
    try { offeredDriverId = await offerNext(String(ride._id)) } catch (e) { console.error('[book] offer failed', e) }

    // ── Pick the best driver by ETA, not by raw crow-flies distance ──
    // Fresh location + not already on a ride + inside a sane pickup radius.
    let nearest: any = null
    let nearestKm: number | null = null
    let nearestEtaMin: number | null = null

    if (b.pickupLat != null && b.pickupLng != null) {
      const pickup = { lat: b.pickupLat, lng: b.pickupLng }
      const [factor, drivers] = await Promise.all([
        getEtaFactor(pickup),
        Driver.find(availableDriverFilter({
          ...(zoneId ? { zoneId: String(zoneId) } : {}),
          isDemo: demoSide(user.isDemo),
          selectedVehicleTypeName: b.vehicleType,
          // Matches offerNext()'s own female-first-then-everyone fallback, so
          // this preview ETA doesn't promise a driver the real dispatch isn't
          // actually about to look for.
          ...(b.preferFemaleDriver ? { gender: 'female' } : {}),
        })).select('name currentLat currentLng selectedVehicleTypeName driverOnly').lean() as Promise<any[]>,
      ])

      const byId = new Map<string, any>((drivers as any[]).map(d => [String(d._id), d]))
      const busy = await busyDriverIds((drivers as any[]).map(d => String(d._id)))
      // Same rule as the dispatch ladder: a driver with an active ride is not a
      // candidate at all, so this preview never names one the ladder won't offer.
      // Same pickup-ETA cap as the offer ladder for an instant ride.
      const bounds = dispatchBoundsFor(ride, await cachedGlobalSettings())
      let ranked = rankCandidates(withoutBusyDrivers(drivers, busy), pickup, factor, new Map(), bounds).slice(0, ETA_CONFIG.CANDIDATE_POOL)

      if (ranked.length) {
        // Same traffic refinement the real dispatch ladder uses, via the shared
        // helper rather than a second hand-rolled copy of the matrix call. The
        // cached leg from offerNext() above is almost always reused here, so
        // this costs nothing extra when the flag is on.
        if (MATRIX_REFINE.DISPATCH) {
          ranked = await refineCandidatesWithTraffic(ranked, pickup, bounds)
        }

        const best = ranked[0]
        nearest = byId.get(best.id) ?? null
        nearestKm = best.km
        nearestEtaMin = best.etaMin
      }
    }

    return withCors({
      success: true,
      // C13: riderSafeRide drops the commission from the breakdown.
      ride: riderSafeRide({
        id: ride._id, otp, status: 'pending', fare, tip, totalFare,
        distance: roadDistanceKm, duration: roadDurationMin, routePolyline, fareBreakdown: breakdown,
        couponCode: ride.couponCode || '', couponDiscount,
        // What the rider will pay at the end for this fare (before any extras).
        payableEstimate: Math.max(0, Math.round(totalFare - (service === 'rental' ? 0 : couponDiscount) - (linked ? Math.min(linked.amount, required) : 0))),
        ...(linked ? { prepaidAmount: Math.min(linked.amount, required) } : {}),
        ...(excessRefunded > 0 ? { prepaidExcessRefunded: excessRefunded, refundedTo: 'wallet' } : {}),
        hireTotalHours: service === 'hire_driver' ? hireTotalHours : undefined,
        hirePerHour: service === 'hire_driver' ? hirePerHour : undefined,
        clientRequestId,
      }),
      // Lets the app show "coupon expired" rather than silently charging full price.
      promo: promo && promo.code ? (({ zoneAdminId: _za, ...pub }) => pub)(promo) : null,
      rentalPackage: rentalQuote,
      quoteWarning,
      driverFound: !!nearest,
      offeredDriverId,
      // Preview only: no id, no phone — the driver's contact is shared once a
      // driver actually accepts (GET /rides/:id).
      driver: nearest
        ? { name: nearest.name, distanceKm: nearestKm, etaMin: nearestEtaMin }
        : null,
    })
  } catch (e: any) {
    console.error('[api/rides/book]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
