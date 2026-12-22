export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import User from '@/models/User'
import RidePreference from '@/models/RidePreference'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { waitingSecondsFor, secondsSince } from '@/lib/ride-phase'
import { rideDueAt } from '@/lib/dispatch'

export async function OPTIONS() {
  return corsOptions()
}

// The driver's current in-progress ride (if any) — used to resume the ride
// screen when the app is reopened. With more than one (a trip under way and
// advance bookings accepted for later): the ongoing one first, then one at
// the pickup, then the accepted booking due soonest — never simply the newest.
export async function GET(req: NextRequest) {
  try {
    // A signed-in driver whose session is still the live one (a sign-in on
    // another phone ends this one: SESSION_REVOKED).
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const payload = auth.payload as any
    await connectDB()
    const HIDDEN = '-otp -dropOtp -otpAttempts -dropOtpAttempts -messages'
    let r: any = null
    for (const status of ['ongoing', 'arrived']) {
      r = await Ride.findOne({ driverId: payload.id, status }).sort({ createdAt: -1 }).select(HIDDEN).lean()
      if (r) break
    }
    if (!r) {
      const accepted: any[] = await Ride.find({ driverId: payload.id, status: 'accepted' })
        .sort({ createdAt: -1 }).limit(20).select(HIDDEN).lean()
      r = accepted.sort((a, b) => rideDueAt(a).getTime() - rideDueAt(b).getTime())[0] || null
    }
    if (!r) return withCors({ ride: null })
    // For the trip screen's rider block: the rider's rating and photo (as the
    // request card had them) and what they asked for, by name.
    const [u, prefRows]: [any, any[]] = await Promise.all([
      r.riderId ? User.findById(r.riderId).select('profilePicUrl rating').lean().catch(() => null) : null,
      Array.isArray(r.preferences) && r.preferences.length
        ? RidePreference.find({ key: { $in: r.preferences } }).select('key name icon').lean().catch(() => [])
        : [],
    ])
    const prefByKey = new Map<string, any>(prefRows.map((p: any) => [String(p.key), p]))
    // Format like /pending so the app's RideRequestModel.fromJson works.
    const ride = {
      id: r._id,
      riderName: r.riderName, riderPhone: r.riderPhone,
      // Booked for someone else: the driver greets and calls the passenger.
      bookingFor: r.bookingFor === 'other' ? 'other' : 'self',
      passengerName: r.bookingFor === 'other' ? (r.passengerName || '') : '',
      passengerPhone: r.bookingFor === 'other' ? (r.passengerPhone || '') : '',
      pickupAddress: r.pickupAddress, dropAddress: r.dropAddress,
      pickupLat: r.pickupLat, pickupLng: r.pickupLng, dropLat: r.dropLat, dropLng: r.dropLng,
      fare: r.fare, tip: r.tip, totalFare: r.totalFare, distance: r.distance, duration: r.duration,
      vehicleType: r.vehicleType, paymentMode: r.paymentMode, routePolyline: r.routePolyline,
      // The pickup OTP is the RIDER's to read out — never sent to the driver.
      // otpLocked: 5 wrong codes were tried; support must unlock the ride.
      status: r.status, otpLocked: !!r.otpLocked, dropOtpLocked: !!r.dropOtpLocked, createdAt: r.createdAt, stops: r.stops,
      service: r.service, tripType: r.tripType, cityFrom: r.cityFrom, cityTo: r.cityTo,
      // scheduledAt: a ride / parcel booked for later (outstation, rental and
      // hire use departureAt / hireStartAt). Null when booked for now.
      scheduledAt: r.scheduledAt ?? null,
      departureAt: r.departureAt, returnAt: r.returnAt, numPassengers: r.numPassengers,
      packageHours: r.packageHours, packageKm: r.packageKm,
      hireTotalHours: r.hireTotalHours, transmission: r.transmission, hireStartAt: r.hireStartAt, hireEndAt: r.hireEndAt,
      senderName: r.senderName, senderPhone: r.senderPhone, receiverName: r.receiverName, receiverPhone: r.receiverPhone,
      itemType: r.itemType, weightKg: r.weightKg, packageSize: r.packageSize, isFragile: r.isFragile,
      codAmount: r.codAmount, parcelPhotos: r.parcelPhotos,
      // Server-computed so the driver's resumed waiting timer is not thrown off
      // by the phone's clock. Null unless the driver is waiting at pickup.
      waitingSec: waitingSecondsFor(r),

      // ── Where an in-progress job had got to ──
      // A reopened ride screen used to know none of this and started each job
      // over: a rental's clock read 0:00, a parcel already on its way asked to
      // be collected again, a round trip at its destination asked the driver to
      // swipe "arrived at destination" a second time, and a multi-stop ride
      // went back to stop 1. Read-only: nothing here changes the ride.
      awaitingPayment: !!r.awaitingPayment,
      // Rental
      rentalPhase: r.rentalPhase, isWaiting: !!r.isWaiting,
      actualKm: r.actualKm, actualHours: r.actualHours,
      rentalStops: r.rentalStops || [],
      rentalStartedAt: r.rentalStartedAt,
      rentalElapsedSec: secondsSince(r.rentalStartedAt),
      // Hire
      hirePhase: r.hirePhase, hireActualHours: r.hireActualHours,
      hireStartedAt: r.hireStartedAt,
      hireElapsedSec: secondsSince(r.hireStartedAt),
      // Delivery
      deliveryPhase: r.deliveryPhase,
      // Outstation round trip
      outstationPhase: r.outstationPhase, nightHaltConfirmed: !!r.nightHaltConfirmed,
      // Multi-stop
      currentStopIndex: r.currentStopIndex ?? 0, isWaitingAtStop: !!r.isWaitingAtStop,
      // Outstation tolls entered so far
      tolls: (r.tolls || []).map((t: any) => ({
        id: String(t._id), amount: t.amount, at: t.at, source: t.source,
        place: t.place || '', reported: !!t.reportedAt,
      })),
      tollCharge: r.tollCharge || 0,
      // Toll per km set by the admin (lib/toll): on the rider's bill, all of it the driver's.
      autoToll: r.autoToll || 0,
      // Airport / station parking (lib/parking): on the rider's bill, all of it the driver's.
      parkingCharge: r.parkingCharge || 0,
      parkingLines: Array.isArray(r.parkingLines) ? r.parkingLines : [],
      // Additive (driver app v1.8): the rider block on the trip screen.
      riderRating: u?.rating ?? null,
      riderProfilePicUrl: u?.profilePicUrl || '',
      preferences: (Array.isArray(r.preferences) ? r.preferences : []).map((k: any) => {
        const p = prefByKey.get(String(k))
        return { key: String(k), name: p?.name || String(k), icon: p?.icon || '' }
      }),
      preferFemaleDriver: !!r.preferFemaleDriver,
    }
    return withCors({ ride })
  } catch (error: any) {
    console.error('[api/rides/driver/active]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
