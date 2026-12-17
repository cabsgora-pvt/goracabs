export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import Driver from '@/models/Driver'
import VehicleType from '@/models/VehicleType'
import { pointInPolygon, distanceKm } from '@/lib/geo'
import { etaByVehicleType, getEtaFactor, displayRoadKm, DRIVER_ONLY_ETA } from '@/lib/eta'
import { serviceOptInFilter } from '@/lib/dispatch'
import { tierView, parcelMaxKgOf } from '@/lib/vehicle-tiers'
import { withCors, corsOptions } from '@/lib/cors'
import { getSettingsAsync } from '@/lib/settings'
import { signQuote, quoteCell, stopsKey, weightKey, hireHours, parcelWeight } from '@/lib/quote'
import { rateLimitCaller } from '@/lib/rate-limit'
import { surgeFor, SURGE_SERVICES } from '@/lib/fares-policy'
import { isServiceOff, SERVICE_OFF_MESSAGE } from '@/lib/service-switch'
import { hireRates } from '@/lib/ride-extras'
import { tollFor, tollRateOf } from '@/lib/toll'
import { parkingFrom, parkingKey, parkingSpotsNow, parkingAreasFrom } from '@/lib/parking'
import { roundTripDays, chargeableRoundTripKm, includedRoundTripKm } from '@/lib/round-trip'
import { requestDemoSide } from '@/lib/review-access'

// Category / tier / admin tagline per vehicle, for the rider's vehicle list.
function tierBits(vt: any) {
  const t = tierView(vt)
  // models: the admin's allowed models for this tier ("Dzire, Aura or similar").
  return { category: t.category, rank: t.rank, tagline: t.tagline, models: (t.requirements.allowedModels || []).slice(0, 4) }
}

export async function OPTIONS() { return corsOptions() }

// Ask Google for road distance + duration (used by outstation fare)
async function fetchDirections(originLat: number, originLng: number, destLat: number, destLng: number) {
  try {
    const s: any = await getSettingsAsync()
    const key = s?.maps?.googleMapsApiKey || s?.maps?.javascriptApiKey || ''
    if (!key) return null
    const url = `https://maps.googleapis.com/maps/api/directions/json?origin=${originLat},${originLng}&destination=${destLat},${destLng}&mode=driving&key=${key}`
    const r = await fetch(url, { signal: AbortSignal.timeout(4000) }) // never hang: no route → fallback
    const data = await r.json()
    if (data.status !== 'OK' || !data.routes?.length) return null
    const leg = data.routes[0].legs?.[0] || {}
    return {
      distanceKm: +((leg.distance?.value || 0) / 1000).toFixed(1),
      durationMin: Math.round((leg.duration?.value || 0) / 60),
    }
  } catch { return null }
}

// POST { pickupLat, pickupLng, dropLat, dropLng, service, tripType? }
// → returns zone + list of vehicles with calculated fare + real ETA (nearest driver) per vehicle type
export async function POST(req: NextRequest) {
  try {
    // Public, pre-auth endpoint that can trigger paid Google Directions calls
    // (outstation) — capped per-IP so it can't be scripted into a billing spike.
    if (!rateLimitCaller(req, 'fare-estimate', 20, 60_000)) {
      return withCors({ error: 'Too many requests, please slow down' }, 429)
    }
    const { pickupLat, pickupLng, dropLat, dropLng, service = 'taxi', tripType = 'one_way', totalHours = 0, weightKg = 0, stops = [], departureAt, returnAt } = await req.json()
    if (pickupLat == null || pickupLng == null) return withCors({ error: 'pickup required' }, 400)
    // C8: a reviewer demo rider is quoted from demo drivers only (and a real
    // rider never from one).
    const demo = await requestDemoSide(req)
    // A parcel's weight (lib/quote parcelWeight): 0 / missing = none given (old
    // apps); negative, not a number or above the cap → 400 with a code.
    let parcelKg = 0
    if (service === 'delivery') {
      const pw = parcelWeight(weightKg)
      if ('status' in pw) return withCors({ error: pw.error, code: pw.code, maxKg: pw.maxKg }, pw.status)
      parcelKg = pw.kg
    }

    await connectDB()

    // Admin → Services: a service switched off is not offered anywhere.
    if (await isServiceOff(service)) return withCors({ available: false, code: 'SERVICE_OFF', message: SERVICE_OFF_MESSAGE })

    // ── Hire a Driver: customer's own car, priced by hours × perHour per vehicle type ──
    if (service === 'hire_driver') {
      const zonesH = await Zone.find({ isActive: true }).lean() as any[]
      let zoneH: any = null
      for (const z of zonesH) {
        if (z.polygonPath?.length >= 3 && pointInPolygon({ lat: pickupLat, lng: pickupLng }, z.polygonPath)) { zoneH = z; break }
      }
      if (!zoneH) {
        let nd = Infinity
        for (const z of zonesH) {
          const d = distanceKm({ lat: pickupLat, lng: pickupLng }, { lat: z.centerLat || 0, lng: z.centerLng || 0 })
          if (d < nd) { nd = d; zoneH = z }
        }
        if (!zoneH || nd > 25) return withCors({ available: false, message: 'Hire a Driver not available here' })
      }
      const hours = hireHours(totalHours)
      const hirePricing = (zoneH.pricing || []).filter((p: any) => p.service === 'hire_driver' && p.isActive !== false)
      const nearH = await etaByVehicleType(
        Driver,
        { lat: pickupLat, lng: pickupLng },
        { acceptsHireDriver: true, allowHireDriver: { $ne: false }, zoneId: String(zoneH._id), isDemo: demo },
      )
      // Vehicle images + capacity by type name
      const vtsH: any[] = await VehicleType.find({ isActive: true }).select('name imageUrl capacity').lean()
      const vtMapH = new Map<string, any>(vtsH.map(v => [v.name, v]))
      const isHireRT = tripType === 'round_trip'
      const vehicles = hirePricing.map((p: any) => {
        // Round trip has its own rates when the admin set them (0 = the one-way rate).
        const { perHour, base } = hireRates(p, isHireRT)
        const hourCharge = Math.round(hours * perHour)
        // One-way → add driver's return charge; round trip → driver returns with customer (no extra)
        const returnCharge = isHireRT ? 0 : (p.hireReturnCharge || 0)
        let fare = base + hourCharge + returnCharge
        fare = Math.max(p.minFare || 0, Math.round(fare))
        // Driver-only captains (Hire a Driver, no vehicle of their own: they
        // drive the rider's car) have their own bucket — they count for every
        // car type here, as dispatch offers them every hire ride.
        const eta = mergeEta(nearH.get(p.vehicleTypeName), nearH.get(DRIVER_ONLY_ETA))
        const vt = vtMapH.get(p.vehicleTypeName)
        return {
          vehicleTypeId: p.vehicleTypeId, name: p.vehicleTypeName,
          imageUrl: vt?.imageUrl || '', capacity: vt?.capacity || 4,
          fare, perHour, baseFare: base, returnCharge, commissionPercent: p.commissionPercent ?? 20,
          breakdown: { base, perHour, hours, hourCharge, returnCharge, tripType, total: fare },
          // Added to the bill at the end when they apply (lib/ride-extras); 0 = never.
          extras: {
            nightCharge: p.hireNightCharge || 0,
            overtimePerHour: p.hireOvertimePerHour || perHour,
            foodPerDay: p.hireFoodPerDay || 0,
            overnightCharge: p.hireOvernightCharge || 0,
          },
          // Signed so /rides/book can only accept a fare the server produced.
          quoteToken: signQuote({
            service: 'hire_driver', vehicleType: p.vehicleTypeName, fare,
            cell: quoteCell(pickupLat, pickupLng, null, null),
            // Hours, rate and trip type all change the price: signed with it.
            x: { tripType: isHireRT ? 'round_trip' : 'one_way', hours, perHour },
          }),
          etaMin: eta?.min ?? null,
          driverDistanceKm: eta?.km ?? null,
          driversAvailable: eta?.available ?? 0,
        }
      })
      return withCors({ available: true, zone: { id: zoneH._id, name: zoneH.name }, service: 'hire_driver', totalHours: hours, tripType, vehicles })
    }

    // ── Outstation: city-to-city, no zone restriction, use Directions API + outstation pricing ──
    if (service === 'outstation') {
      if (dropLat == null || dropLng == null) return withCors({ error: 'drop required for outstation' }, 400)

      // Road distance + duration via Google Directions. If multi-city stops are
      // provided, sum the legs (pickup → stop1 → … → drop) like Ola does.
      let oneWayKm = 0, oneWayMin = 0
      const stopPts: any[] = Array.isArray(stops) ? stops.filter((s: any) => s && s.lat != null && s.lng != null) : []
      const legPoints = [{ lat: pickupLat, lng: pickupLng }, ...stopPts.map((s: any) => ({ lat: +s.lat, lng: +s.lng })), { lat: dropLat, lng: dropLng }]
      for (let i = 0; i < legPoints.length - 1; i++) {
        const a = legPoints[i], b = legPoints[i + 1]
        const dir = await fetchDirections(a.lat, a.lng, b.lat, b.lng)
        if (dir) { oneWayKm += dir.distanceKm; oneWayMin += dir.durationMin }
        else { const hk = +(distanceKm(a, b) * 1.3).toFixed(1); oneWayKm += hk; oneWayMin += Math.round(hk) }
      }
      oneWayKm = +oneWayKm.toFixed(1)
      oneWayMin = Math.round(oneWayMin)
      const totalKm = tripType === 'round_trip' ? +(oneWayKm * 2).toFixed(1) : oneWayKm
      const totalMin = tripType === 'round_trip' ? oneWayMin * 2 : oneWayMin

      // Look up outstation pricing per vehicle type from the pickup zone (else default to global ServiceConfig pricing)
      let pickupZone: any = null
      const zonesAll: any[] = await Zone.find({ isActive: true }).lean() as any[]
      for (const z of zonesAll) {
        if (z.polygonPath?.length >= 3 && pointInPolygon({ lat: pickupLat, lng: pickupLng }, z.polygonPath)) {
          pickupZone = z; break
        }
      }
      // Trips start only from a city we operate in — same 25 km grace as the
      // other services — otherwise vehicle-default prices were quoted anywhere.
      if (!pickupZone) {
        let nd = Infinity
        for (const z of zonesAll) {
          const d = distanceKm({ lat: pickupLat, lng: pickupLng }, { lat: z.centerLat || 0, lng: z.centerLng || 0 })
          if (d < nd) { nd = d; pickupZone = z }
        }
        if (!pickupZone || nd > 25) return withCors({ available: false, message: 'Outstation not available from here' })
      }
      // An inactive row is kept only for its rates (pricing page): ignored here.
      const outstationPricing = (pickupZone?.pricing || []).filter((p: any) => p.service === 'outstation' && p.isActive !== false)

      // Outstation-accepting drivers, ETA-ranked by vehicle type. Outstation
      // supply is sparse, so allow a wider pickup radius than in-city — but a
      // bound all the same, instead of the old country-wide scan.
      const nearestByType = await etaByVehicleType(
        Driver,
        { lat: pickupLat, lng: pickupLng },
        { acceptsOutstation: true, allowOutstation: { $ne: false }, isDemo: demo },
        { maxRadiusKm: 40, maxEtaMin: 90 },
      )

      // Pull every active vehicle type that admin has marked as supporting outstation.
      // For each: prefer the zone's outstation override pricing; fall back to the vehicle's own
      // baseFare/perKm (configured on the VehicleType doc itself).
      const vts: any[] = await VehicleType.find({
        services: 'outstation',
        isActive: true,
      }).sort({ sortOrder: 1, name: 1 }).lean()

      const pricingByName = new Map<string, any>()
      for (const p of outstationPricing) pricingByName.set(p.vehicleTypeName, p)

      const isRT = tripType === 'round_trip'
      const totalHrs = +(totalMin / 60).toFixed(1)
      // A round trip's days from the rider's dates (lib/round-trip), when sent.
      const datedDays = isRT ? roundTripDays(departureAt, returnAt) : null
      const spots = await parkingSpotsNow()

      const vehicles = vts.map(v => {
        const p = pricingByName.get(v.name)
        const owBase = p?.baseFare ?? v.baseFare ?? 0
        const owPerKm = p?.perKm ?? v.perKm ?? 0
        const owPerHour = p?.outPerHour ?? 0
        // Round-trip rates fall back to one-way rates if admin left them 0
        const base   = isRT ? (p?.rtBaseFare || owBase) : owBase
        const perKm  = isRT ? (p?.rtPerKm   || owPerKm) : owPerKm
        const perHour= isRT ? (p?.rtPerHour || owPerHour) : owPerHour
        const minFare  = p?.minFare ?? v.minFare ?? 0
        const commission = p?.commissionPercent ?? 20
        const nightHaltCharge    = p?.nightHaltCharge    ?? 0
        const emptyReturnPercent = p?.emptyReturnPercent ?? 0
        // Ola-style inclusions
        const kmLimitPerDay   = p?.kmLimitPerDay   ?? 0
        const extraKmRate     = p?.extraKmRate     ?? 0
        const driverAllowance = p?.driverAllowance ?? 0
        const gstPercent      = p?.gstPercent      ?? 0
        // Days: from the rider's dates when sent; else estimated (a round trip
        // of more than 8 h driving each way → 2 days, …), one-way 1.
        const days = isRT ? (datedDays ?? Math.max(1, Math.ceil((oneWayMin / 60) / 8))) : 1
        // Round trip minimum km per day (like Rapido): charged for at least
        // days × rtMinKmPerDay km.
        const rtMinKmPerDay = isRT ? Math.max(0, Math.round(Number(p?.rtMinKmPerDay) || 0)) : 0
        const chargeKm = rtMinKmPerDay > 0 ? chargeableRoundTripKm(totalKm, days, rtMinKmPerDay) : totalKm
        // Round trip extra km (batch C3): the km this fare covers, signed with
        // the extra km rate so the end of the trip bills each km above it.
        // Only where the zone sets both a km limit per day and an extra km rate.
        const includedKm = isRT && kmLimitPerDay > 0 && extraKmRate > 0 ? includedRoundTripKm(chargeKm, kmLimitPerDay, days) : 0

        const kmCharge = Math.round(chargeKm * perKm)
        const hourCharge = Math.round(totalHrs * perHour)
        let subtotal = base + kmCharge + hourCharge
        let extras = 0
        // Itemised breakdown shown in the app vehicle card
        const breakdown: any = {
          totalKm, totalHrs, base, perKm, perHour, kmCharge, hourCharge, tripType,
          kmLimit: kmLimitPerDay * days, extraKmRate, days,
        }
        if (includedKm > 0) breakdown.includedKm = includedKm
        if (rtMinKmPerDay > 0) {
          breakdown.minKmPerDay = rtMinKmPerDay
          breakdown.chargeableKm = chargeKm
          breakdown.minKmApplied = chargeKm > totalKm
        }
        if (!isRT && emptyReturnPercent > 0) {
          const er = Math.round((subtotal * emptyReturnPercent) / 100)
          extras += er; breakdown.emptyReturn = er
        }
        if (isRT && nightHaltCharge > 0) {
          const nights = (oneWayMin / 60) >= 6 ? 1 : 0
          if (nights > 0) { const nh = nightHaltCharge * nights; extras += nh; breakdown.nightHalt = nh; breakdown.nights = nights }
        }
        if (driverAllowance > 0) { const da = driverAllowance * days; extras += da; breakdown.driverAllowance = da }

        let preGst = Math.round(subtotal + extras)
        preGst = Math.max(preGst, minFare)
        let gst = 0
        if (gstPercent > 0) { gst = Math.round((preGst * gstPercent) / 100); breakdown.gst = gst; breakdown.gstPercent = gstPercent }
        // Toll per km on the whole trip, after GST (no GST on tolls).
        const toll = tollFor(p, 'outstation', totalKm)
        if (toll > 0) { breakdown.toll = toll; breakdown.tollPerKm = tollRateOf(p, 'outstation') }
        // Airport / station parking (lib/parking), after GST too (no GST on it).
        const pk = parkingFrom(spots, 'outstation', v.name, { lat: pickupLat, lng: pickupLng }, { lat: dropLat, lng: dropLng })
        if (pk.amount > 0) breakdown.parking = pk.amount
        const fare = preGst + gst + toll + pk.amount
        breakdown.total = fare
        const eta = nearestByType.get(v.name)
        return {
          vehicleTypeId: v._id,
          name: v.name,
          imageUrl: v.imageUrl || '',
          capacity: v.capacity,
          ...tierBits(v),
          fare,
          baseFare: base, perKm, perHour,
          commissionPercent: commission,
          nightHaltCharge, emptyReturnPercent,
          kmLimitPerDay: kmLimitPerDay * days, extraKmRate, driverAllowance: driverAllowance * days, gstPercent,
          extras, breakdown, toll,
          parking: pk.amount, parkingLines: pk.lines,
          quoteToken: signQuote({
            service: 'outstation', vehicleType: v.name, fare,
            cell: quoteCell(pickupLat, pickupLng, dropLat, dropLng),
            x: {
              tripType: isRT ? 'round_trip' : 'one_way', stops: stopsKey(stopPts), days,
              ...(datedDays != null ? { dd: datedDays } : {}),
              ...(rtMinKmPerDay > 0 ? { ck: chargeKm, mk: rtMinKmPerDay * days } : {}),
              ...(includedKm > 0 ? { ik: includedKm, xr: extraKmRate } : {}),
              nh: breakdown.nightHalt || 0, er: breakdown.emptyReturn || 0,
              ...(toll > 0 ? { toll } : {}),
              ...(pk.amount > 0 ? { parking: pk.amount, pk: parkingKey(pk.lines) } : {}),
            },
          }),
          etaMin: eta?.min ?? null,
          driverDistanceKm: eta?.km ?? null,
          driversAvailable: eta?.available ?? 0,
          source: p ? 'zone' : 'vehicle',
        }
      })

      return withCors({
        available: true,
        zone: pickupZone ? { id: pickupZone._id, name: pickupZone.name } : null,
        distance: totalKm,
        duration: totalMin,
        oneWayKm,
        oneWayMin,
        service: 'outstation',
        tripType,
        vehicles,
        // The airport / station areas this trip starts or ends in, with their
        // border, for the rider's map (lib/parking parkingAreasFrom).
        parkingAreas: parkingAreasFrom(spots, 'outstation', { lat: pickupLat, lng: pickupLng }, { lat: dropLat, lng: dropLng }),
      })
    }

    // ── Existing in-city flow (taxi / rental / delivery / hire_driver) ──
    const zones = await Zone.find({ isActive: true }).lean() as any[]

    // Find zone for pickup
    let zone: any = null
    for (const z of zones) {
      if (z.polygonPath?.length >= 3 && pointInPolygon({ lat: pickupLat, lng: pickupLng }, z.polygonPath)) {
        zone = z; break
      }
    }
    if (!zone) {
      let nd = Infinity
      for (const z of zones) {
        const d = distanceKm({ lat: pickupLat, lng: pickupLng }, { lat: z.centerLat || 0, lng: z.centerLng || 0 })
        if (d < nd) { nd = d; zone = z }
      }
      if (!zone || nd > 25) return withCors({ available: false, message: 'Service not available here' })
    }

    // ── Out-of-zone check for taxi/rental/delivery: if drop is OUTSIDE the pickup zone,
    //    tell the user to switch to Outstation (intercity). We only flag this when
    //    pickup actually fell inside a polygon (not a 25 km nearest-zone fallback).
    let outOfZone = false
    if (service === 'taxi' && dropLat != null && dropLng != null && zone?.polygonPath?.length >= 3) {
      const pickupInside = pointInPolygon({ lat: pickupLat, lng: pickupLng }, zone.polygonPath)
      const dropInside   = pointInPolygon({ lat: dropLat,    lng: dropLng    }, zone.polygonPath)
      if (pickupInside && !dropInside) outOfZone = true
    }
    if (outOfZone) {
      return withCors({
        available: true,
        outOfZone: true,
        zone: { id: zone._id, name: zone.name },
        message: `Your destination is outside ${zone.name} zone. Please switch to Outstation (Intercity) ride.`,
      })
    }

    // ── Fare inputs: DELIBERATELY UNCHANGED ──
    // distance/duration below feed the fare formula, so they stay bit-identical
    // to the original (Haversine, 20 km/h) — no ETA work is allowed to move a
    // price. Improved road-corrected figures are computed separately and
    // returned as display-only fields.
    let distance = 5, duration = 15
    if (dropLat != null && dropLng != null) {
      const pts: Array<{ lat: number; lng: number }> = [{ lat: pickupLat, lng: pickupLng }]
      for (const s of (Array.isArray(stops) ? stops : [])) {
        if (s?.lat != null && s?.lng != null) pts.push({ lat: s.lat, lng: s.lng })
      }
      pts.push({ lat: dropLat, lng: dropLng })
      let total = 0
      for (let i = 0; i < pts.length - 1; i++) total += distanceKm(pts[i], pts[i + 1])
      distance = +total.toFixed(1)
      duration = Math.round(distance * 3)
    }

    // Display-only trip estimate, from the learned pickup-area factor.
    // NEVER referenced by the fare formula above — `distance` and `duration`
    // keep their original semantics so no ETA work can move a price.
    const tripFactor = await getEtaFactor({ lat: pickupLat, lng: pickupLng })
    const roadDistEst = displayRoadKm(distance, tripFactor)
    // The trip leg carries no pickup overhead — the driver is already moving —
    // so predict from the factor directly rather than via predictEtaMin.
    const tripEtaMin = Math.max(1, Math.round(distance * tripFactor.minPerKm))

    // Fresh, non-busy, in-zone drivers → ETA per vehicle type, using the
    // learned speed profile for this cell + hour instead of a flat 30 km/h.
    const nearestByType = await etaByVehicleType(
      Driver,
      { lat: pickupLat, lng: pickupLng },
      // Taxi: only drivers who take taxi rides (Ride preferences — a driver
      // may turn Taxi off and keep other services), as dispatch offers them.
      { zoneId: String(zone._id), ...(service === 'taxi' ? serviceOptInFilter('taxi') : {}), isDemo: demo },
    )

    // Vehicle images by type name (for delivery/taxi vehicle cards)
    const vtsAll: any[] = await VehicleType.find({ isActive: true }).select('name imageUrl capacity category rank tagline requirements parcelMaxKg').lean()
    const vtImg = new Map<string, any>(vtsAll.map(v => [v.name, v]))

    // Surge (Zones → Surge, only while settings.fares.surgeEnabled): taxi and
    // parcel fares × the rule's multiplier. It is inside the signed quote's
    // fare, so booking charges exactly what was shown.
    const surge = SURGE_SERVICES.includes(service) ? await surgeFor(zone._id) : null
    const spots = await parkingSpotsNow()

    // Calculate fare + attach ETA per active vehicle for this service
    const vehicles = (zone.pricing || [])
      // An inactive row is kept only for its rates (pricing page): not offered.
      .filter((p: any) => p.service === service && p.isActive !== false)
      .map((p: any) => {
        const baseDist = 2 // free km in base
        const chargeableKm = Math.max(0, distance - baseDist)
        // Delivery adds a weight charge (perKg × kg); other services ignore it
        const weightCharge = service === 'delivery' ? parcelKg * (p.perKg || 0) : 0
        let fare = (p.baseFare || 0) + chargeableKm * (p.perKm || 0) + duration * (p.perMin || 0) + weightCharge
        fare = Math.max(fare, p.minFare || 0)
        fare = Math.round(fare)
        if (surge) fare = Math.round(fare * surge.multiplier)
        // Toll per km (never surged), inside the price the rider sees.
        const toll = tollFor(p, service, distance)
        fare += toll
        // Airport / station parking at the pickup or drop (lib/parking), never surged.
        const pk = parkingFrom(spots, service, p.vehicleTypeName, { lat: pickupLat, lng: pickupLng },
          dropLat != null && dropLng != null ? { lat: dropLat, lng: dropLng } : null)
        fare += pk.amount
        const eta = nearestByType.get(p.vehicleTypeName)
        const vt = vtImg.get(p.vehicleTypeName)
        return {
          vehicleTypeId: p.vehicleTypeId,
          name: p.vehicleTypeName,
          imageUrl: vt?.imageUrl || '', capacity: vt?.capacity || 4,
          ...tierBits(vt || { name: p.vehicleTypeName }),
          // Parcel: the heaviest parcel this type carries (0 = no own limit)
          // and whether this parcel is over it — the app greys the card out
          // and /rides/book refuses it (code VEHICLE_WEIGHT_LIMIT).
          ...(service === 'delivery' ? {
            parcelMaxKg: parcelMaxKgOf(vt?.parcelMaxKg),
            overWeight: parcelMaxKgOf(vt?.parcelMaxKg) > 0 && parcelKg > parcelMaxKgOf(vt?.parcelMaxKg),
          } : {}),
          fare,
          baseFare: p.baseFare,
          perKm: p.perKm,
          perMin: p.perMin,
          commissionPercent: p.commissionPercent ?? 20,
          surgeMultiplier: surge?.multiplier ?? 1,
          // ₹ of `fare` that is toll (0 = none) and its ₹/km rate.
          toll, ...(toll > 0 ? { tollPerKm: tollRateOf(p, service) } : {}),
          // ₹ of `fare` that is airport / station parking, and where (lib/parking).
          parking: pk.amount, parkingLines: pk.lines,
          quoteToken: signQuote({
            service, vehicleType: p.vehicleTypeName, fare,
            cell: quoteCell(pickupLat, pickupLng, dropLat, dropLng),
            x: {
              stops: stopsKey(stops), weight: service === 'delivery' ? weightKey(parcelKg) : 0, ...(toll > 0 ? { toll } : {}),
              ...(pk.amount > 0 ? { parking: pk.amount, pk: parkingKey(pk.lines) } : {}),
            },
          }),
          // null = no driver currently available of this type
          etaMin: eta?.min ?? null,
          driverDistanceKm: eta?.km ?? null,
          driversAvailable: eta?.available ?? 0,
        }
      })

    return withCors({
      available: true,
      zone: { id: zone._id, name: zone.name },
      surge,
      // distance/duration drive the fare — unchanged semantics.
      distance, duration, service,
      // Display-only, more realistic trip figures. Not used in any pricing.
      roadDistanceKmEst: roadDistEst,
      tripEtaMin,
      vehicles,
      // The airport / station areas this trip starts or ends in, with their
      // border, for the rider's map (lib/parking parkingAreasFrom).
      parkingAreas: parkingAreasFrom(spots, service, { lat: pickupLat, lng: pickupLng },
        dropLat != null && dropLng != null ? { lat: dropLat, lng: dropLng } : null),
    })
  } catch (e: any) {
    console.error('[api/fare/estimate]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

/** Two ETA buckets as one: the nearer driver, both counts. */
function mergeEta(a?: { km: number; min: number; available: number }, b?: { km: number; min: number; available: number }) {
  if (!a) return b
  if (!b) return a
  const near = a.min <= b.min ? a : b
  return { km: near.km, min: near.min, available: (a.available || 0) + (b.available || 0) }
}
