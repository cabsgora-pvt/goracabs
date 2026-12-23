export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import User from '@/models/User'
import { requireActiveDriver } from '@/lib/auth'
import { getEtaFactor, crowKm, predictEtaMin, displayRoadKm } from '@/lib/eta'
import { demoSide } from '@/lib/review-access'
import { driverIsBusy, backToBackTrip, backToBackFits, type B2bTrip, driverEligibleFor, cachedGlobalSettings, kickDispatchSweeps, rideDueAt, rideIsOpenForDispatch, visibilityLeadMs, isAdvanceService, NO_DRIVER, activeServiceAllows } from '@/lib/dispatch'
import { holdOf } from '@/lib/account-hold'
import { warmVehicleTiers, rideTypesFor } from '@/lib/vehicle-tiers'
import { istYmd } from '@/lib/cancel-limit'
import { withCors, corsOptions } from '@/lib/cors'
import { sweepDueNotifications } from '@/lib/notifications'
import { commissionPercentFor } from '@/lib/commission'
import { figuresFor } from '@/lib/settlement'
import { roundTripDays } from '@/lib/round-trip'
import { settleGoHome, goHomeConfigFrom } from '@/lib/go-home'

export async function OPTIONS() { return corsOptions() }

// Hot path (every online driver, every 4 s): bounded scan, projected fields.
const FEED_SCAN_LIMIT = 60
const FEED_MAX = 20
const FEED_FIELDS = [
  'isDemo', 'riderId', 'riderName', 'bookingFor', 'passengerName', 'pickupAddress', 'dropAddress', 'pickupLat', 'pickupLng', 'dropLat', 'dropLng',
  'fare', 'tip', 'totalFare', 'autoToll', 'parkingCharge', 'parkingLines', 'distance', 'duration', 'vehicleType', 'paymentMode',
  'createdAt', 'stops', 'service', 'tripType', 'cityFrom', 'cityTo', 'departureAt', 'returnAt', 'scheduledAt', 'rtDays', 'rtMinKm',
  'numPassengers', 'packageHours', 'packageKm', 'hireTotalHours', 'transmission', 'hireStartAt', 'hireEndAt',
  'senderName', 'receiverName', 'itemType', 'weightKg', 'packageSize', 'isFragile', 'codAmount', 'parcelPhotos',
  'offeredTo', 'offerExpiresAt', 'rejectedBy', 'zoneId', 'preferFemaleDriver', 'preferences', 'status',
  'offerRound', 'dispatchActivatedAt', 'offeredHistory', 'commissionPercent', 'redispatchedAt',
].join(' ')

// GET → pending ride requests this driver may accept (same zone + vehicle type, recent, not rejected)
// Also returns rider's profile photo so the driver app can show their face on incoming request.
export async function GET(req: NextRequest) {
  try {
    // A signed-in driver whose session is still the live one (a sign-in on
    // another phone ends this one: SESSION_REVOKED).
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const payload = auth.payload as any

    await connectDB()
    sweepDueNotifications()   // scheduled admin notifications that are due
    const driver: any = await Driver.findById(payload.id)
      .select('isDemo status isOnline accountHold faceVerificationRequired faceVerificationReason walletBalance selectedVehicleTypeName acceptLowerTiers lowerTiersAccepted zoneId gender currentLat currentLng allowTaxi allowRental allowOutstation allowHireDriver allowDelivery acceptsTaxi acceptsRental acceptsOutstation acceptsHireDriver acceptsDelivery activeService offerCooldownUntil subscriptionActive subscriptionExpiresAt subscriptionStartedAt subscriptionCommissionPercent subscriptionServices subscriptionZoneId driverOnly autoOfflineAt locationUpdatedAt docsExpired cancelBlockedDay goHome')
      .lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)

    // Not approved / offline / on hold: no requests at all. (The feed used to
    // list rides to any driver who asked, approved or not.)
    if (driver.status !== 'approved') return withCors({ rides: [], notApproved: true })
    if (holdOf(driver).held) return withCors({ rides: [], hold: true })
    // autoOffline: set offline for sending no location (lib/dispatch STALE_ONLINE);
    // the next location ping brings them back.
    // cancelLimit: taken offline for reaching today's cancel limit (lib/cancel-limit).
    if (!driver.isOnline) return withCors({ rides: [], offline: true, ...(driver.autoOfflineAt ? { autoOffline: true } : {}), ...(driver.cancelBlockedDay && driver.cancelBlockedDay === istYmd() ? { cancelLimit: true } : {}) })

    // Ola-style block: if the driver's wallet is too far negative (unpaid cash
    // commission), stop sending ride requests until they recharge.
    const settings: any = await cachedGlobalSettings()
    const da = settings?.driverApp || {}
    const blockEnabled = da.walletBlockEnabled !== false
    const maxNeg = Math.abs(Number(da.maxNegativeWallet ?? 500))
    if (blockEnabled && (driver.walletBalance || 0) < -maxNeg) {
      return withCors({
        rides: [],
        walletBlocked: true,
        reason: `Low wallet balance (₹${Math.round(driver.walletBalance || 0)}). Please recharge to receive ride requests.`,
        // Numbers for newer captain apps (the sentence above stays as old apps show it).
        walletBalance: Math.round(driver.walletBalance || 0),
        maxNegativeWallet: maxNeg,
      })
    }

    const driverId = String(driver._id)

    // Go Home (lib/go-home): end the driver's mode here once it is over (time
    // up, arrived, a ride dropped them near it) — before the busy check, so it
    // also ends while they finish that ride. driverEligibleFor applies it.
    if (driver.goHome?.active) await settleGoHome(driver, goHomeConfigFrom(settings), new Date()).catch(() => null)

    // Move on lapsed offers / start scheduled rides due soon — throttled per
    // process, so 1 000 drivers polling every 4 s do not run it 250×/s.
    // Fire-and-forget: the sweep never delays this answer.
    kickDispatchSweeps()

    // A busy driver (on a trip, or with an accepted ride due within the hour —
    // see BUSY in lib/dispatch.ts) is shown no new requests, offered or open-pool.
    // Batch D11: near the end of a taxi trip, with back-to-back on, the next
    // instant taxi request near the drop is shown (marked afterCurrentTrip).
    let b2b: B2bTrip | null = null
    if (await driverIsBusy(driverId)) {
      b2b = await backToBackTrip(driver)
      if (!b2b) return withCors({ rides: [], busy: true })
    }

    // Candidate query (cheap, indexed): this vehicle type, the services this
    // driver may take, this zone (or zone-less). driverEligibleFor below is the
    // exact rule accept applies.
    // Its own type, plus lower tiers of its category when the driver opted in
    // (a Prime SUV driver may also see Cab rides — lib/vehicle-tiers).
    await warmVehicleTiers()
    const types = rideTypesFor(driver)
    const baseFilter: any = { vehicleType: types.length > 1 ? { $in: types } : driver.selectedVehicleTypeName }
    const zoneOr = driver.zoneId ? { zoneId: { $in: [driver.zoneId, null] } } : {}
    const branches: any[] = []
    // A single-choice driver (activeService, app 1.5.3+) is shown only that
    // service; without it, taxi plus every opted-in service (older apps).
    const one = (k: string) => activeServiceAllows(driver, k)
    if (driver.allowTaxi !== false && driver.acceptsTaxi !== false && one('taxi')) branches.push({ ...baseFilter, ...zoneOr, service: { $nin: ['outstation', 'rental', 'hire_driver', 'delivery'] } })
    if (driver.acceptsOutstation && driver.allowOutstation !== false && one('outstation')) branches.push({ ...baseFilter, ...zoneOr, service: 'outstation' })
    if (driver.acceptsRental && driver.allowRental !== false && one('rental')) branches.push({ ...baseFilter, ...zoneOr, service: 'rental' })
    if (driver.acceptsHireDriver && driver.allowHireDriver !== false && one('hire_driver')) branches.push({ ...baseFilter, ...zoneOr, service: 'hire_driver' })
    if (driver.acceptsDelivery && driver.allowDelivery !== false && one('delivery')) branches.push({ ...baseFilter, ...zoneOr, service: 'delivery' })
    // A driver-only account (no vehicle of their own) sees every hire-a-driver
    // request, whatever the rider's car, and nothing else.
    if (driver.driverOnly) {
      branches.length = 0
      if (driver.allowHireDriver !== false) branches.push({ ...zoneOr, service: 'hire_driver' })
    }
    if (branches.length === 0) return withCors({ rides: [] })

    // Fresh instant rides (created in the last 15 min), or scheduled ones whose
    // due time is recent or ahead (filtered to SCHEDULE_LEAD_MIN below).
    const now = new Date()
    const since = new Date(now.getTime() - 15 * 60 * 1000)
    // B14: a booking not open yet (due beyond its service's visibilityLeadMs:
    // 30 min, outstation / rental / hire 48 h) is left out by the query
    // itself, so far-off bookings cannot fill the FEED_SCAN_LIMIT newest rows
    // and push open requests out. rideIsOpenForDispatch below is the same rule.
    const openBranches = branches.map(br => {
      const notAfter = { $not: { $gt: new Date(now.getTime() + visibilityLeadMs({ service: typeof br.service === 'string' ? br.service : 'taxi' })) } }
      return { ...br, scheduledAt: notAfter, departureAt: notAfter, hireStartAt: notAfter }
    })
    const query: any = {
      status: 'pending',
      rejectedBy: { $ne: driverId },
      // C8: demo drivers see only demo rides, real drivers never see one.
      isDemo: demoSide(driver.isDemo),
      $and: [
        { $or: openBranches },
        // redispatchedAt: back in dispatch after its driver cancelled (lib/redispatch).
        { $or: [{ createdAt: { $gte: since } }, { scheduledAt: { $gte: since } }, { departureAt: { $gte: since } }, { hireStartAt: { $gte: since } }, { redispatchedAt: { $gte: since } }] },
      ],
    }

    let rides = await Ride.find(query).sort({ createdAt: -1 }).limit(FEED_SCAN_LIMIT).select(FEED_FIELDS).lean() as any[]

    // Freshness by DUE time: a plain taxi request is listed for as long as it
    // can still find a driver (NO_DRIVER.TIMEOUT_SEC, 3 min — it used to drop
    // off after 2), other services for 15; scheduled ones only from
    // SCHEDULE_LEAD_MIN before they are due.
    rides = rides.filter((r: any) => {
      // A ride sent back to dispatch is fresh again from then (lib/redispatch).
      const back = r.redispatchedAt ? new Date(r.redispatchedAt).getTime() : 0
      const due = Math.max(rideDueAt(r).getTime(), Number.isFinite(back) ? back : 0)
      // Advance services stay listed for their whole no-driver grace.
      const fresh = isAdvanceService(r.service) ? Math.max(15, NO_DRIVER.ADVANCE_GRACE_MIN) : r.service === 'delivery' ? 15 : Math.max(2, NO_DRIVER.TIMEOUT_SEC / 60)
      return due >= now.getTime() - fresh * 60_000 && rideIsOpenForDispatch(r, now)
    })
    if (b2b) rides = rides.filter((r: any) => backToBackFits(b2b, r))

    // The ONE eligibility rule (same as accept): offered-to-someone-else,
    // zone, opt-in, cash on a negative wallet, female preference, ...
    const femalePool = new Map<string, boolean>()
    const keep: any[] = []
    for (const r of rides) {
      if (keep.length >= FEED_MAX) break
      if (!(await driverEligibleFor(driver, r, { settings, femalePool, now }))) keep.push(r)
    }
    rides = keep

    // ── Order the feed by ETA, not recency ──
    // Requests this driver can reach soonest come first, so the pings that
    // propagate first are the ones that minimise empty kilometres. Falls back
    // to recency when the driver has no location fix.
    const pickupEta = new Map<string, number>()
    const pickupKm = new Map<string, number>()
    if (driver.currentLat != null && driver.currentLng != null && rides.length > 0) {
      const from = { lat: driver.currentLat, lng: driver.currentLng }
      const factor = await getEtaFactor(from)
      for (const r of rides) {
        if (r.pickupLat == null || r.pickupLng == null) continue
        const crow = crowKm(from, { lat: r.pickupLat, lng: r.pickupLng })
        pickupKm.set(String(r._id), displayRoadKm(crow, factor))
        // Generous ceiling here on purpose: this only orders the driver's own
        // feed, so a far-away request should sort last rather than vanish.
        const min = predictEtaMin(crow, factor, { maxMin: 240 })
        if (min != null) pickupEta.set(String(r._id), min)
      }
      rides.sort((a: any, b: any) => {
        const ea = pickupEta.get(String(a._id))
        const eb = pickupEta.get(String(b._id))
        if (ea == null && eb == null) return new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime()
        if (ea == null) return 1
        if (eb == null) return -1
        return ea - eb
      })
    }

    // Batch-load rider profile pics
    const riderIds = Array.from(new Set(rides.map((r: any) => String(r.riderId)).filter(Boolean)))
    const users = riderIds.length
      ? await User.find({ _id: { $in: riderIds } }).select('profilePicUrl rating').lean()
      : []
    const userMap = new Map<string, any>(users.map((u: any) => [String(u._id), u]))

    // What the driver would keep if they accepted now — an ESTIMATE on the
    // booked fare (+ tip): settlement (lib/settlement) applies the same
    // commission rule (lib/commission commissionPercentFor) at /complete, to
    // the final bill. Accepting now means a subscription active now covers it
    // (subscriptionCoversRide with acceptedAt = now). The franchise share is
    // a split of Gora's commission, so it never changes the driver's part.
    // One zone lookup per zone / vehicle / service, not per ride.
    const pctMemo = new Map<string, Promise<number>>()
    const estEarning = new Map<string, number>()
    for (const r of rides) {
      try {
        const probe = { ...r, acceptedAt: now }
        const key = r.commissionPercent != null ? `fixed:${r.commissionPercent}` : `${r.zoneId || ''}|${r.vehicleType || ''}|${r.service || ''}`
        if (!pctMemo.has(key)) pctMemo.set(key, commissionPercentFor(driver, probe))
        const pct = await pctMemo.get(key)!
        estEarning.set(String(r._id), Math.max(0, Math.round(figuresFor(probe, pct).driverEarning)))
      } catch { /* no estimate for this one: the app shows none */ }
    }

    const result = rides.map((r: any) => {
      const u = r.riderId ? userMap.get(String(r.riderId)) : null
      return {
        id: r._id,
        // Names only before accept — no phone numbers (riderPhone /
        // senderPhone / receiverPhone come with /active once accepted).
        riderName: r.riderName,
        // Booked for someone else: who the driver picks up (name only here).
        bookingFor: r.bookingFor === 'other' ? 'other' : 'self',
        passengerName: r.bookingFor === 'other' ? (r.passengerName || '') : '',
        riderProfilePicUrl: u?.profilePicUrl || '',
        riderRating: u?.rating ?? null,
        pickupAddress: r.pickupAddress,
        dropAddress: r.dropAddress,
        pickupLat: r.pickupLat, pickupLng: r.pickupLng,
        dropLat: r.dropLat, dropLng: r.dropLng,
        fare: r.fare,
        tip: r.tip,
        totalFare: r.totalFare,
        // Toll per km (lib/toll): inside the estimate below, shown apart.
        autoToll: Math.max(0, Math.round(Number(r.autoToll) || 0)),
        // Airport / station parking (lib/parking): inside the estimate, shown apart.
        parkingCharge: Math.max(0, Math.round(Number(r.parkingCharge) || 0)),
        parkingLines: Array.isArray(r.parkingLines) ? r.parkingLines : [],
        distance: r.distance,
        duration: r.duration,          // trip time pickup→drop (NOT arrival ETA)
        pickupEtaMin: pickupEta.get(String(r._id)) ?? null,  // this driver → pickup
        // Set when this ride was offered directly to this driver (countdown UI)
        offeredToMe: r.offeredTo ? String(r.offeredTo) === driverId : false,
        offerExpiresAt: r.offerExpiresAt ?? null,
        // Road-corrected driver→pickup km. The driver card previously fell back
        // to a client-side straight-line Geolocator.distanceBetween because the
        // server never sent this.
        pickupDistance: pickupKm.get(String(r._id)) ?? null,
        // Batch D11: taken now, it is driven after the trip under way.
        ...(b2b ? { afterCurrentTrip: true, afterRideId: b2b.rideId } : {}),
        vehicleType: r.vehicleType,
        paymentMode: r.paymentMode,
        createdAt: r.createdAt,
        stops: r.stops,
        // Outstation extras (null for taxi rides — driver UI hides outstation chip)
        service: r.service,
        tripType: r.tripType,
        cityFrom: r.cityFrom,
        cityTo: r.cityTo,
        departureAt: r.departureAt,
        scheduledAt: r.scheduledAt,
        returnAt: r.returnAt,
        // Round trip: days (as priced, else from the dates) and minimum km.
        rtDays: r.tripType === 'round_trip' ? (Number(r.rtDays) > 0 ? r.rtDays : roundTripDays(r.departureAt, r.returnAt)) : null,
        rtMinKm: r.tripType === 'round_trip' && Number(r.rtMinKm) > 0 ? r.rtMinKm : null,
        numPassengers: r.numPassengers,
        // Rental extras
        packageHours: r.packageHours,
        packageKm: r.packageKm,
        // Hire extras
        hireTotalHours: r.hireTotalHours,
        transmission: r.transmission,
        hireStartAt: r.hireStartAt,
        hireEndAt: r.hireEndAt,
        // Delivery extras
        senderName: r.senderName,
        receiverName: r.receiverName,
        itemType: r.itemType, weightKg: r.weightKg,
        packageSize: r.packageSize, isFragile: r.isFragile,
        codAmount: r.codAmount, parcelPhotos: r.parcelPhotos,
        // Additive (driver app 1.5.1): fare + tip − commission, an estimate.
        estDriverEarning: estEarning.get(String(r._id)) ?? null,
      }
    })

    // Offers are paused after too many rejects (lib/dispatch REJECT_COOLDOWN); the open pool is still listed.
    const cooldown = driver.offerCooldownUntil && new Date(driver.offerCooldownUntil).getTime() > now.getTime() ? driver.offerCooldownUntil : null
    // b2b: still on a trip (busy — the app keeps its trip-rate location pings).
    return withCors({ rides: result, ...(b2b ? { busy: true, backToBack: true } : {}), ...(cooldown ? { offerCooldownUntil: cooldown } : {}) })
  } catch (e: any) {
    console.error('[api/rides/driver/pending]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
