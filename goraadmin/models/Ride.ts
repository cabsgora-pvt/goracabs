import mongoose, { Schema } from 'mongoose'
const RideSchema = new Schema({
  riderId: { type: Schema.Types.ObjectId, ref: 'User' },
  riderName: String,
  riderPhone: String,
  // Booked by a reviewer demo account (lib/review-access): only demo drivers
  // see / take it, and it is left out of dashboards and finance totals.
  isDemo: { type: Boolean, default: undefined },
  // Booked for someone else: the person who will travel. The rider (account
  // holder) still pays and tracks; the driver calls / greets the passenger.
  bookingFor: { type: String, enum: ['self', 'other'], default: 'self' },
  passengerName: String,
  passengerPhone: String,
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver' },
  driverName: String,
  driverPhone: String,
  pickupAddress: String,
  dropAddress: String,
  pickupLat: Number,
  pickupLng: Number,
  dropLat: Number,
  dropLng: Number,
  service: { type: String, enum: ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'], default: 'taxi' },
  vehicleType: String,
  status: { type: String, enum: ['pending', 'accepted', 'arrived', 'ongoing', 'completed', 'cancelled'], default: 'pending' },
  // ── Multi-stop (in-city A→B→C) ──
  // reachedNoFix: marked reached without the driver's location (an older driver
  // app) — its waiting is not billed. reachedDistanceM: how far from the stop
  // the driver was when they marked it (POST /rides/:id/stop).
  // B9: nearTracked — reached with a location, so location pings keep
  // lastNearAt (the last time the driver was within 250 m of it, lib/stop-wait);
  // leftStopEarly / waitEndedAt / resumeDistanceM — resumed from far away, the
  // wait was billed only up to waitEndedAt.
  stops: { type: [{ address: String, lat: Number, lng: Number, reachedAt: Date, waitStartedAt: Date, waitMinutes: { type: Number, default: 0 }, done: { type: Boolean, default: false }, reachedNoFix: Boolean, reachedDistanceM: Number, billedWaitMinutes: Number, waitCapped: Boolean, nearTracked: Boolean, lastNearAt: Date, waitEndedAt: Date, leftStopEarly: Boolean, resumeDistanceM: Number }], default: undefined },
  currentStopIndex: { type: Number, default: 0 },     // which stop the driver is heading to / waiting at
  isWaitingAtStop: { type: Boolean, default: false },
  waitingChargeTotal: { type: Number, default: 0 },   // accumulated wait charge across stops
  // ── Outstation-only fields (ignored by taxi/rental/delivery) ──
  tripType: { type: String, enum: ['one_way', 'round_trip'], default: 'one_way' },
  cityFrom: String,
  cityTo: String,
  departureAt: Date,
  returnAt: Date,
  // Outstation round trip (lib/round-trip): the days it was priced for, and
  // the minimum km charged (days × the zone's km per day) when one applies.
  rtDays: Number,
  rtMinKm: Number,
  // Round trip extra km (batch C3, like Ola / Rapido): the km the booked fare
  // covers (max of the chargeable km and days × the zone's km per day) and the
  // rate for each km above it — both from the signed quote, so a later price
  // change never alters this ride. rtGpsKm is counted by the server from the
  // driver's stored location fixes while the trip is ongoing (lib/round-trip
  // trackRoundTripKm); the extra is billed at the end (rtExtraKm × rate).
  rtIncludedKm: Number,
  rtExtraKmRate: Number,
  rtGpsKm: { type: Number, default: undefined },
  rtGpsAt: Date,
  rtExtraKm: Number,
  rtExtraKmCharge: Number,
  // The km record behind rtGpsKm (lib/trip-km TripKmState: raw / accepted /
  // dropped km and why, fixes, big gaps, back near the pickup) — admin only.
  rtKm: { type: Schema.Types.Mixed, default: undefined },
  // Fixes the location route refused during the trip: { jump, mock } counts.
  rtKmRefused: { type: Schema.Types.Mixed, default: undefined },
  // Part of rtExtraKmCharge an admin gave back (POST /rides/{id}/admin
  // waive_extra_km, a refund to the rider's wallet — lib/ride-admin-refund).
  rtExtraKmWaived: { type: Number, default: undefined },
  numPassengers: { type: Number, default: 1 },
  multiStops: [{ address: String, lat: Number, lng: Number }],
  nightHaltCharge: Number,     // computed at booking
  emptyReturnCharge: Number,   // computed at booking
  // Extended status for outstation: 'at_destination' + 'returning' beyond the standard set
  // Outstation ended this far (km) from where the trip should finish; unset
  // when it ended within 10 km. Set by /rides/{id}/complete.
  endedAwayKm: Number,
  outstationPhase: { type: String, enum: ['pickup_pending', 'driver_arriving', 'picked_up', 'enroute', 'at_destination', 'returning', 'completed'], default: 'pickup_pending' },
  // Actual km driven (updated by driver location pushes during ride) — used for billing reconciliation
  actualDistance: { type: Number, default: 0 },
  // Tolls the driver paid during an outstation trip, one entry per toll, added
  // only through /rides/{id}/toll. The rider pays them to the driver directly at
  // the end of the trip, so they sit OUTSIDE the fare: no commission, no wallet
  // movement, and not part of totalFare (every revenue total sums that field).
  tolls: {
    type: [{
      amount: { type: Number, required: true },   // whole rupees
      at: { type: Date, default: Date.now },
      source: { type: String, enum: ['prompt', 'manual'], default: 'manual' },
      lat: Number,
      lng: Number,
      // Readable address where it was paid, for the bill. '' if unknown.
      place: String,
      // Set by the app per entry, so a retry after a dropped connection cannot
      // add the same toll twice.
      clientRef: String,
      // The rider's complaint about this toll, once, and the ticket it opened.
      reportedAt: Date,
      reportReason: { type: String, enum: ['no_toll', 'wrong_amount', 'other'] },
      reportNote: String,
      ticketId: { type: Schema.Types.ObjectId, ref: 'SupportTicket' },
    }],
    default: undefined,
  },
  // Sum of `tolls`, maintained with it in the same atomic update.
  tollCharge: { type: Number, default: 0 },
  // Toll per km set by the admin (lib/toll): fixed at booking from the signed
  // quote, NOT part of `fare` (no commission / coupon on it), added to what the
  // rider pays and all of it to the driver (lib/settlement).
  autoToll: { type: Number, default: 0 },
  // Airport / station parking (lib/parking): fixed at booking from the signed
  // quote, on the rider's bill apart from the fare, all of it to the driver.
  parkingCharge: { type: Number, default: 0 },
  parkingLines: [{ name: String, side: { type: String, enum: ['pickup', 'drop'] }, fee: Number, _id: false }],
  // Night halt confirmed by both parties (one boolean stamps once user/driver confirms)
  nightHaltConfirmed: { type: Boolean, default: false },
  nightHaltConfirmedAt: Date,
  // ── Rental-only fields (ignored by taxi/outstation/delivery) ──
  packageHours: { type: Number, default: 0 },   // included hours in package
  packageKm: { type: Number, default: 0 },       // included km in package
  extraHourRate: { type: Number, default: 0 },
  extraKmRate: { type: Number, default: 0 },
  nightChargeRental: { type: Number, default: 0 },
  actualHours: { type: Number, default: 0 },     // live + final
  actualKm: { type: Number, default: 0 },        // live (accumulated from pings) + final
  rentalStartedAt: Date,
  rentalEndedAt: Date,
  rentalLastLat: Number,                          // for distance accumulation
  rentalLastLng: Number,
  // pending → ongoing → (extra_time | paused) → completed
  // ('started' was in this enum but nothing ever wrote it.)
  rentalPhase: { type: String, enum: ['pending', 'ongoing', 'extra_time', 'paused', 'completed'], default: 'pending' },
  isWaiting: { type: Boolean, default: false },   // driver halt/wait toggle
  extraHoursCharge: { type: Number, default: 0 },
  extraKmCharge: { type: Number, default: 0 },
  finalFare: { type: Number, default: 0 },        // base + extras, computed at end
  rentalStops: [{ address: String, lat: Number, lng: Number, at: Date }],
  // ── Hire-a-driver fields ──
  hireStartAt: Date,
  hireEndAt: Date,
  hireTotalHours: { type: Number, default: 0 },
  hirePerHour: { type: Number, default: 0 },
  transmission: { type: String, enum: ['manual', 'automatic', ''], default: '' },
  hireStartedAt: Date,            // when driver actually started
  hireActualHours: { type: Number, default: 0 },
  hireExtraHours: { type: Number, default: 0 },
  hireExtraCharge: { type: Number, default: 0 },
  hireFinalFare: { type: Number, default: 0 },
  // The zone's hire extras when booked (lib/ride-extras), and what they came to
  // at the end. hireExtraCharge stays the overtime (extra hours) part.
  hireRates: {
    type: new Schema({ nightCharge: Number, overtimePerHour: Number, foodPerDay: Number, overnightCharge: Number }, { _id: false }),
    default: undefined,
  },
  // Fleet owner's cut of the driver's earning (lib/fleet), when the driver
  // drives for one: taken from the driver's wallet at completion.
  fleetShare: {
    type: new Schema({ fleetOwnerId: { type: Schema.Types.ObjectId, ref: 'FleetOwner' }, percent: Number, base: Number, amount: Number }, { _id: false }),
    default: undefined,
  },
  // When the receipt email went to the rider (lib/receipt-email), once.
  receiptEmailedAt: { type: Date, default: null },
  hireNightCharge: { type: Number, default: 0 },
  hireFoodCharge: { type: Number, default: 0 },
  hireOvernightCharge: { type: Number, default: 0 },
  hirePhase: { type: String, enum: ['pending', 'ongoing', 'overtime', 'completed'], default: 'pending' },
  // ── Parcel / Delivery fields ──
  senderName: String,
  senderPhone: String,
  receiverName: String,
  receiverPhone: String,
  itemType: String,
  weightKg: { type: Number, default: 0 },
  parcelPhotos: [String],
  dropOtp: String,                // receiver shows this to driver to confirm handover
  // collected (sender OTP done) → in_transit → delivered
  deliveryPhase: { type: String, enum: ['pending', 'collected', 'in_transit', 'delivered', 'failed', 'returned'], default: 'pending' },
  deliveryDistance: { type: Number, default: 0 },   // km driven during delivery
  deliveryLastLat: Number, deliveryLastLng: Number,
  failReason: String,
  // The size the rider picked, by name ("Small"); old apps sent S / M / L.
  packageSize: { type: String, default: '', maxlength: 30 },
  isFragile: { type: Boolean, default: false },
  itemValue: { type: Number, default: 0 },     // declared value (for insurance reference)
  codAmount: { type: Number, default: 0 },     // cash-on-delivery the receiver owes the SENDER
  // COD actually taken from the receiver. Zero on a return-to-sender, since the
  // receiver never accepted the parcel. Held separately from codAmount so the
  // amount owed and the amount collected can never be confused at settlement.
  codCollected: { type: Number, default: 0 },
  // Set once the collected COD has been moved from the driver to the sender, so
  // a repeated /complete (retry, double-tap) can never pay the sender twice.
  codSettledAt: Date,
  // COD credited to the sender's wallet at settlement — capped at what the
  // driver's wallet can cover (down to −maxNegativeWallet). Any remainder is
  // codPendingRemittance: still owed by the driver, for an admin to follow up.
  codSenderCredited: Number,
  codPendingRemittance: Number,
  // An admin collected the pending COD from the driver and paid the sender
  // outside the app, and recorded it (POST /api/review 'cod_settled'). Only a
  // record: no wallet moves. Stamped once.
  codRemittedAt: Date,
  codRemittedBy: String,
  codRemittedNote: String,
  // Final delivery fare at handover. Mirrors finalFare / hireFinalFare so the
  // settlement path can bill delivery the same way it bills the other services.
  deliveryFinalFare: Number,
  deliveryProofPhoto: String,                  // driver's proof-of-delivery photo URL
  deliverySignature: String,                   // receiver's signature image URL
  deliveredAt: Date,
  // scheduledAt already defined below (shared with other scheduled bookings)
  deliveryStops: { type: [{ address: String, lat: Number, lng: Number, receiverName: String, receiverPhone: String }], default: undefined },
  fare: Number,
  tip: { type: Number, default: 0 },
  totalFare: Number,          // fare + tip
  // Split fare: co-riders each pay a share of `fare` (not tip) from their own
  // wallet. `phone` is stored as the last 10 digits so it matches regardless
  // of how the rider typed it (+91, spaces, dashes).
  splitRequests: {
    type: [{
      phone: String, name: String, share: Number,
      status: { type: String, enum: ['pending', 'paid'], default: 'pending' },
      paidBy: { type: Schema.Types.ObjectId, ref: 'User' },
      paidAt: Date,
      // What split/pay credited the driver for this share (share − commission),
      // and which driver — so a cancel can take exactly that back (lib/refunds).
      driverCredit: Number,
      creditedDriverId: { type: Schema.Types.ObjectId, ref: 'Driver' },
      reversedAt: Date,              // the driver credit was reversed on cancel
    }],
    default: undefined,
  },
  splitCollected: { type: Number, default: 0 }, // sum of paid split shares, credited to the driver already
  splitCommission: { type: Number, default: 0 }, // admin's cut already taken out of splitCollected, kept so /complete's totals stay accurate
  // Rider asked to be matched with a female driver. Best-effort: dispatch tries
  // the female-only pool first and falls back to everyone if nobody is nearby,
  // so this never strands a ride waiting for a driver who isn't there.
  preferFemaleDriver: { type: Boolean, default: false },
  // Admin-defined preference keys the rider asked for (best-effort match).
  preferences: { type: [String], default: undefined },
  commissionAmount: Number,   // admin profit
  driverEarning: Number,
  // The zone admin's part of commissionAmount, fixed at completion
  // (lib/commission.ts). zoneAdminId null / amount 0 = all of it is Gora's.
  // Absent on rides completed before this existed.
  franchiseShare: {
    type: new Schema({
      zoneAdminId: { type: Schema.Types.ObjectId, ref: 'ZoneAdmin', default: null },
      zoneId: { type: Schema.Types.ObjectId, ref: 'Zone', default: null },
      percent: Number, base: Number, amount: Number, at: Date,
      // A zone admin's own promo code on this ride: its discount comes out of
      // their share (amount = share − this; can go below 0 = they owe Gora).
      promoDeduction: Number,
    }, { _id: false }),
    default: undefined,
  },
  commissionPercent: Number,
  distance: Number,            // road distance (km)
  duration: Number,            // road duration (min)
  routePolyline: String,       // encoded polyline (pickup→drop) for map render + replay
  // Fare breakdown (added for fare-breakdown popup)
  fareBreakdown: {
    base: Number,
    perKm: Number,
    perMin: Number,
    minFare: Number,
    distanceKm: Number,
    durationMin: Number,
    distanceCharge: Number,
    timeCharge: Number,
    subtotal: Number,
    surge: Number,
    tax: Number,
    commission: Number,
  },
  paymentMode: { type: String, enum: ['cash', 'wallet', 'online'], default: 'cash' },
  // When the rider last switched the payment method (/rides/{id}/payment-mode).
  paymentModeChangedAt: Date,
  paymentStatus: { type: String, enum: ['pending', 'paid'], default: 'pending' },
  scheduledAt: Date,
  acceptedAt: Date,
  arrivedAt: Date,
  startedAt: Date,
  completedAt: Date,
  cancelledBy: String,
  cancellationReason: String,
  // When the ride became cancelled (lib/refunds cancelRide, lib/dispatch
  // expireIfNoDriver / expirePrepaidUnlinked). Rides cancelled before this
  // field existed have none: readers fall back to updatedAt (lib/finance
  // cancelledInWindow).
  cancelledAt: Date,
  // ── Mid-ride face re-check (random, once per ride) ──
  faceVerifyDueAt: Date,                 // when the next poll should demand a check; set lazily on first poll
  faceVerifyTriggered: { type: Boolean, default: false }, // already asked for one this ride — don't ask twice
  cancellationFee: { type: Number, default: 0 },
  // Configured fee a rider owed for cancelling but which nothing collected
  // (non-prepaid ride). Reporting only; see lib/refunds.ts.
  cancellationFeeUncollected: { type: Number, default: 0 },
  // Part of the cancellation fee taken from the rider's wallet (switch:
  // settings.fares.cancellationFeeFromWallet), and what the driver was paid
  // for the cancelled ride (fee − commission). cancellationFee stays the part
  // kept from a prepayment (lib/refunds settles refunds from it).
  cancellationFeeWallet: { type: Number, default: 0 },
  cancellationDriverCredit: { type: Number, default: 0 },
  // ── Money captured BEFORE a driver was found (outstation pays at booking) ──
  // Recorded at booking from a server-verified source — the rider's own wallet
  // debit row, or a signature-checked Razorpay order — never from a client
  // amount. Exists so a ride the system closes for "No driver found" can give
  // that money back (lib/dispatch.ts → settleNoDriverRefunds).
  prepaidAmount: { type: Number, default: 0 },
  prepaidVia: String,            // 'wallet' | 'online'
  prepaidRef: String,            // WalletTransaction _id, or Razorpay payment id
  // The rider was charged upfront but the payment could not be tied to this
  // ride (old app build, gateway lookup failed). Such a ride is never closed
  // automatically, because the system could not give the money back.
  prepaidUnlinked: { type: Boolean, default: false },
  // What the verified prepayment actually captured, when it was more than the
  // booking needed (prepaidAmount keeps only what was needed; the excess was
  // refunded to the wallet at booking).
  prepaidCaptured: Number,
  prepaidExcessRefunded: Number,
  // A prepaid ride whose prepayment did not cover what was due at completion
  // (extras, legacy prepay without tip): amountDue is the shortfall, and the
  // ride stays paymentStatus 'pending' until it is paid (lib/settlement).
  prepaidShortfall: { type: Boolean, default: false },
  // The coupon on this ride was given back (cancel / no driver), once.
  couponReleasedAt: Date,
  // Refund bookkeeping for any cancellation (lib/refunds.ts). refundPending is
  // set in the same atomic update that cancels the ride, so a crash before the
  // wallet credit is retried by the next sweep instead of being lost.
  refundPending: { type: Boolean, default: false },
  refundLeaseAt: Date,
  refundedAmount: { type: Number, default: 0 },
  // The status the ride was cancelled FROM (pending / accepted / arrived /
  // ongoing). Decides what lib/refunds.ts gives back.
  cancelledFromStatus: String,
  // Set when a cancelled ride's upfront payment must be refunded by an admin
  // rather than automatically: 'prepay_unlinked' | 'cancelled_mid_trip'.
  refundReview: String,
  // An admin handled the refundReview by hand and marked it done (POST
  // /api/review 'refund_handled'). Only a record: no wallet moves.
  refundReviewResolvedAt: Date,
  refundReviewResolvedBy: String,
  refundReviewNote: String,
  driverRating: Number,
  riderRating: Number,
  riderReview: String,
  driverReview: String,
  // Quick tags picked with the stars (/rides/{id}/rate): about the driver
  // (from the rider) and about the rider (from the driver).
  driverRatingTags: { type: [String], default: undefined },
  riderRatingTags: { type: [String], default: undefined },
  rejectedBy: [String],
  // ── Offer-based dispatch (Rapido-style) ──
  // Instead of listing a pending ride to every matching driver at once, it is
  // OFFERED to the best-ranked candidate for a short window. On expiry or
  // rejection it escalates to the next. offeredTo=null with offerRound>0 means
  // the ladder is exhausted and the ride falls back to the open pool.
  offeredTo: { type: Schema.Types.ObjectId, ref: 'Driver', default: null },
  offeredAt: Date,
  offerExpiresAt: Date,
  offerRound: { type: Number, default: 0 },   // how many candidates have been tried
  offerEtaMin: Number,                        // ETA quoted to the offered driver
  otp: String,
  // ── Ride-OTP guessing guard (lib/ride-otp.ts) ──
  // Every OTP check reserves one attempt atomically; after RIDE_OTP.MAX_ATTEMPTS
  // wrong ones the code is locked (423) until an admin unlocks it
  // (POST /api/rides/{id}/otp-unlock). The rider sees otpLocked on GET /rides/:id.
  otpAttempts: { type: Number, default: 0 },
  otpLocked: { type: Boolean, default: false },
  dropOtpAttempts: { type: Number, default: 0 },
  dropOtpLocked: { type: Boolean, default: false },
  // /arrived: distance (km) from pickup when the driver was more than 1 km
  // away by their last known fix, and whether that fix was too old to check.
  arrivedFarKm: Number,
  arrivedUnverified: Boolean,
  // Scheduled rides: the offer ladder starts DISPATCH.SCHEDULE_LEAD_MIN before
  // the due time (lib/dispatch activateScheduledRides), stamped here once.
  dispatchActivatedAt: Date,
  // Rental / hire extension asked for by the driver, waiting for the rider to
  // confirm (action 'confirm_extend') — priced server-side, never by a client.
  pendingExtension: {
    type: new Schema({
      kind: { type: String, enum: ['rental', 'hire'] },
      hours: Number,
      amount: Number,
      addKm: Number,          // rental: included km the extension adds
      requestedAt: Date,
      expiresAt: Date,
    }, { _id: false }),
    default: undefined,
  },
  extensions: {
    type: [{ kind: String, hours: Number, amount: Number, addKm: Number, requestedAt: Date, confirmedAt: Date, _id: false }],
    default: undefined,
  },
  rentalLastPingAt: Date,
  // Delivery state machine timestamps / failure proof.
  collectedAt: Date,
  failedAt: Date,
  deliveryFailPhoto: String,
  // Last 10 digits of receiverPhone, maintained by the pre-save hook below so
  // the receiver's "incoming parcels" lookup is an indexed equality match.
  receiverPhoneNorm: String,
  zoneId: { type: Schema.Types.ObjectId, ref: 'Zone' },
  // Online payment gating: driver ended an online ride → rider must pay before it completes
  awaitingPayment: { type: Boolean, default: false },
  // ── ETA telemetry (prediction vs reality) ──
  // Stamped at accept, measured at arrived. This is the feedback loop the ETA
  // engine learns from — without it ETA accuracy is unmeasurable.
  predictedEtaMin: Number,        // minutes we promised the rider at accept time
  pickupCrowKm: Number,           // straight-line driver→pickup km at accept (MEASURED)
  etaMinPerKm: Number,            // the learned factor used for that prediction
  etaFactorSource: String,        // which profile tier supplied it, or 'default'
  etaPredictedAt: Date,
  actualPickupMin: Number,        // measured acceptedAt → arrivedAt
  etaErrorMin: Number,            // actual − predicted (positive = we under-promised)
  // The learning signal: real elapsed travel minutes ÷ real crow km. Both terms
  // are observed, so unlike the old observedSpeedKmph this cannot launder a
  // wrong circuity assumption back into the model.
  observedMinPerKm: Number,
  // ── Booking-time money, all server-derived (rides/book) ──
  // Coupon validated on the server (PromoCode or the admin AppConfig coupons
  // list). For every service but rental `fare` stays the FULL quoted fare and
  // couponDiscount comes off what the rider owes at completion; a rental's fare
  // already has it taken off (legacy rule), so there it is informational only.
  couponCode: String,
  couponDiscount: { type: Number, default: 0 },
  couponSource: String,            // 'promo' | 'app'
  // The zone admin whose own promo code this is (fixed at booking): the
  // settlement takes the discount out of their franchise share (lib/settlement).
  couponZoneAdminId: { type: Schema.Types.ObjectId, ref: 'ZoneAdmin' },
  // Optional idempotency key from the rider app (one ride per rider + key).
  clientRequestId: String,
  // ── Settlement (lib/settlement.ts) ──
  amountDue: Number,               // what the rider owes at completion (after split/coupon/prepay)
  pendingCommission: Number,       // commission on the not-yet-settled portion
  pendingDriverEarning: Number,    // what the driver is credited once an online ride is paid
  pendingCoupon: Number,           // coupon taken off amountDue (Gora reimburses the driver on cash)
  riderWalletDebit: Number,        // wallet ride: amount /complete debited from the rider
  // ── Resumable settlement (lib/settlement) ──
  // The figures the completion claim fixed (never changed afterwards), so a
  // resumed settlement moves exactly what the first run would have.
  settleFig: { type: Schema.Types.Mixed, default: undefined },
  // Money steps may still be outstanding: set atomically with the claim (or a
  // payment flip), cleared once every step ran. The dispatch cron resumes
  // rides left with it set (sweepUnfinishedSettlements).
  settlePending: Boolean,
  settleQueuedAt: Date,
  settleToken: String,
  settleLeaseAt: Date,
  settleAttempts: Number,
  // Steps done once per ride: 'rides' (driver ride count), 'done' (every
  // completion step ran), 'payouts' (referral / incentives / fleet once paid).
  settleSteps: {
    type: new Schema({ rides: Date, done: Date, payouts: Date }, { _id: false }),
    default: undefined,
  },
  // A payment after completion made a driver step due: 'p' (credit the
  // pending earning: online payment / wallet shortfall) or 'cash' (collect-cash).
  settlePayStep: String,
  // Part of an online payment above what was due, given back to the wallet.
  onlineExcessRefunded: Number,
  paymentSwitchedToCash: { type: Boolean, default: false },
  couponReimbursed: Number,        // cash ride: coupon Gora credited back to the driver
  paidAt: Date,
  cashCollectedAt: Date,           // online ride converted to cash by the driver (collect-cash)
  // A verified Razorpay payment for this ride (payment/razorpay/verify).
  // `settled` once it paid the ride; a payment that could not be used is
  // removed again and refunded to the rider's wallet.
  onlinePayment: {
    type: new Schema({
      paymentId: String, orderId: String, amount: Number, at: Date,
      settled: { type: Boolean, default: false },
    }, { _id: false }),
    default: undefined,
  },
  // ── Agent R (dispatch / ride integrity) — additive ──
  // Rental km plausibility at 'end': the quoted/planned route km, and set when
  // the tracked km exceed 1.5x of it (flag only — the bill is not changed).
  kmExpected: Number,
  kmAnomaly: Boolean,
  // How many extensions the driver asked for on this ride (cap: lib/ride-extension).
  extensionRequests: { type: Number, default: 0 },
  // Public live-tracking link token (GET /rides/track/{shareToken}); random
  // 128-bit+, made at accept or on the rider's first share request.
  shareToken: String,
  // ── RideCheck (lib/ride-check, rules in lib/ride-safety-rules) ──
  // A long stop / route deviation during an ongoing ride: the rider is asked
  // "Is everything OK?", the driver "Are you OK?". One entry per check, with
  // each side's answer ('ok' | 'help'); reviewAt = the rider did not answer in
  // time and the ride went to admin review. Hidden from both apps — each sees
  // only its own pending question (GET /rides/{id} → rideCheck).
  rideChecks: {
    type: [{
      kind: { type: String, enum: ['long_stop', 'deviation'] },
      at: Date,
      lat: Number, lng: Number,
      distM: Number,          // from where the car was heading (next stop / drop)
      stoppedMin: Number,     // long_stop: minutes within 150 m
      extraKm: Number,        // deviation: km farther than the closest seen
      riderAnswer: String, riderAnsweredAt: Date,
      driverAnswer: String, driverAnsweredAt: Date,
      reviewAt: Date,
      // Not escalated: the rider's app cannot answer a check (lib/ride-check).
      reviewSkipped: String,
    }],
    default: undefined,
  },
  // The dispatch cron's per-ride state (closest distance to the target, where
  // and since when the car stood …) — lib/ride-safety-rules RideCheckTrack.
  rideCheckTrack: { type: Schema.Types.Mixed, default: undefined },
  // Set while a check waits for the rider's answer (the escalation sweep's index).
  rideCheckOpenAt: Date,
  // The rider app's version (x-app-version header on GET /rides/{id}),
  // when the app sends one — RideCheck needs rider app 1.8.3+.
  riderAppVersion: String,
  // ── Auto-share with trusted contacts (lib/trip-share) ──
  // Done once when the ride started: the rider's mode, how many contacts, SMS
  // and pushes handed over, and manual = no SMS went out (the rider app then
  // offers a one-tap share). skipped: why nothing was sent ('no_contacts', 'demo').
  autoShare: {
    type: new Schema({ at: Date, mode: String, contacts: Number, sms: Number, push: Number, manual: Boolean, skipped: String }, { _id: false }),
    default: undefined,
  },
  // Drivers this ride has been offered to (offer ladder), so a driver who let
  // an offer time out is not offered it again and not counted as "available".
  offeredHistory: { type: [String], default: undefined },
  // Needs an admin: stuck active ride (no driver location / overdue), a rider
  // issue report, a driver cancelling mid-trip, a prepaid scheduled ride
  // nobody took. Resolved through POST /rides/{id}/report-issue (admin).
  needsReview: Boolean,
  needsReviewAt: Date,
  reviewReason: String,
  stuckSince: Date,
  reviewResolvedAt: Date,
  reviewResolvedBy: String,
  reviewNote: String,
  issueReports: {
    // messageId: the chat message a 'chat_report' is about (optional).
    type: [{ kind: String, note: String, messageId: String, by: String, at: Date, _id: false }],
    default: undefined,
  },
  // Chat reports made on this ride per side (C3: at most 5 each; counted here
  // because issueReports keeps only the last 20 of all kinds).
  chatReports: { rider: Number, driver: Number },
  // report-issue 'driver_unreachable' claims the ride with this before
  // cancelling it, so a /start racing the cancel cannot land.
  unreachableCancelAt: Date,
  // A scheduled prepaid ride nobody took by its grace: flagged, not cancelled.
  noDriverFlaggedAt: Date,
  // Driver cancels counted on the driver once (sweep backstop).
  driverCancelNoted: Boolean,
  // ── Fix round s2 (CONTRACTS.md) ──
  // C1: a face check the driver did not answer (or a mid-trip mismatch). A
  // flag for the admin only: the trip is never cancelled for it.
  faceCheckFlag: {
    type: new Schema({ reason: String, at: Date, attemptId: String }, { _id: false }),
    default: undefined,
  },
  // C3: the taxi trip ended more than 1 km from the drop (fare unchanged).
  endedAwayFromDrop: {
    type: new Schema({ distanceM: Number, lat: Number, lng: Number }, { _id: false }),
    default: undefined,
  },
  // C9: the driver reported the cash was not paid (a support ticket; no money moves).
  cashDispute: {
    type: new Schema({ at: Date, status: String, ticketId: String }, { _id: false }),
    default: undefined,
  },
  // C5: a driver cancel in accepted/arrived (or a pickup face mismatch) sends
  // the ride back to dispatch. One entry per such cancel; `by` 'driver' entries
  // count as a driver cancel exactly like a cancelled ride did ('system' =
  // face mismatch, never counted). `noted`: counted on the driver already.
  driverCancels: {
    type: [{
      driverId: String, at: Date, reason: String, by: String, fromStatus: String, noted: Boolean,
      _id: false,
    }],
    default: undefined,
  },
  reassignCount: { type: Number, default: undefined },
  // Batch D11: accepted as the captain's next ride while this trip was still
  // under way (back-to-back) — the id of that trip. The rider is told their
  // captain is finishing a nearby trip first.
  afterRideId: { type: String, default: undefined },
  // When the ride went back to dispatch (the feed and the no-driver timer
  // count from here instead of createdAt).
  redispatchedAt: Date,
  // Booked-for-later reminders (lib/ride-reminders): when the "your ride is
  // at 7:30 PM" push went to the rider, and the "pickup at 7:30 PM" push to the
  // assigned captain (and which captain). Each is claimed atomically, so it is
  // sent at most once per ride per party.
  reminderRiderAt: Date,
  reminderDriverAt: Date,
  reminderDriverId: String,
  // Refund retry fairness (lib/dispatch expireUnmatchedRides).
  refundAttempts: { type: Number, default: 0 },
  refundNextAt: Date,
  // Admin verbal confirmation of a parcel handover (no OTP), audited.
  deliveryVerbalConfirm: {
    type: new Schema({ by: String, adminId: String, note: String, at: Date }, { _id: false }),
    default: undefined,
  },
  // Admin "Refund this ride" (lib/ride-admin-refund.ts): a short lease so two
  // refunds of one ride never run at once, and the running total credited.
  adminRefundLeaseAt: Date,
  adminRefundTotal: { type: Number, default: undefined },
  // In-ride chat between rider and driver
  messages: [{
    sender: { type: String, enum: ['user', 'driver'] },
    // A voice message also has a text ('🎤 Voice message'), so an app that
    // predates voice shows that line instead of an empty bubble.
    text: String,
    kind: { type: String, enum: ['text', 'voice', 'location'] },   // missing = text
    audio: String,       // voice: private file URL /api/files/<name>.m4a
    durationMs: Number,  // voice: length read from the file
    // location: the rider's live location for the pickup (lib/ride-chat.ts).
    // Its text is a Google Maps link, for apps that predate it.
    lat: Number,
    lng: Number,
    accuracy: Number,    // metres, as the phone reported it
    locAt: Date,         // when the phone last sent it (the bubble's "Updated")
    liveUntil: Date,     // it stops updating then at the latest
    ended: Boolean,      // stopped by the rider, or replaced by a new share
    createdAt: { type: Date, default: Date.now },
  }],
}, { timestamps: true })

// The driver-pending feed runs every few seconds per online driver and was a
// full collection scan. These cover its filter, plus the busy-driver lookup
// that the ETA engine issues on every fare estimate.
RideSchema.index({ status: 1, service: 1, vehicleType: 1, createdAt: -1 })
RideSchema.index({ status: 1, driverId: 1 })
// Monthly franchise settlement (lib/zone-admin computeSettlement).
RideSchema.index({ 'franchiseShare.zoneAdminId': 1, completedAt: 1 }, { sparse: true })
RideSchema.index({ riderId: 1, createdAt: -1 })
// Speed-profile aggregation scans completed rides with usable ETA telemetry.
RideSchema.index({ observedMinPerKm: 1, arrivedAt: -1 })
// Receiver's incoming-parcel list (rides/delivery/incoming).
RideSchema.index({ receiverPhoneNorm: 1, createdAt: -1 }, { sparse: true })

/** Last 10 digits of a phone number ('' when it has fewer than 10). */
export function phoneLast10(p: any): string {
  const d = String(p || '').replace(/\D/g, '')
  return d.length >= 10 ? d.slice(-10) : ''
}
// Mongoose 9: sync pre hook (no `next`).
RideSchema.pre('save', function () {
  const doc: any = this
  if (doc.isNew || doc.isModified('receiverPhone')) {
    const n = phoneLast10(doc.receiverPhone)
    doc.receiverPhoneNorm = n || undefined
  }
})
// Booking idempotency: one ride per rider + clientRequestId (rides/book).
RideSchema.index({ riderId: 1, clientRequestId: 1 }, { unique: true, partialFilterExpression: { clientRequestId: { $type: 'string' } } })
RideSchema.index({ 'onlinePayment.paymentId': 1 }, { sparse: true })
RideSchema.index({ riderId: 1, couponCode: 1 }, { sparse: true })

// Driver history, zone reports, finance/completion reports, offer-expiry sweep,
// pending-refund queue and scheduled-ride sweep (additive).
RideSchema.index({ driverId: 1, createdAt: -1 })
RideSchema.index({ zoneId: 1, createdAt: -1 })
RideSchema.index({ status: 1, completedAt: -1 })
RideSchema.index({ status: 1, offerExpiresAt: 1 })
RideSchema.index({ refundPending: 1 }, { partialFilterExpression: { refundPending: true } })
RideSchema.index({ scheduledAt: 1 })
// Agent R: share links, review queue, refund retry queue.
RideSchema.index({ shareToken: 1 }, { unique: true, partialFilterExpression: { shareToken: { $type: 'string' } } })
RideSchema.index({ needsReview: 1, needsReviewAt: -1 }, { partialFilterExpression: { needsReview: true } })
RideSchema.index({ status: 1, refundPending: 1, refundLeaseAt: 1 }, { partialFilterExpression: { refundPending: true } })
// Unfinished settlements to resume (lib/settlement sweepUnfinishedSettlements).
RideSchema.index({ settlePending: 1, settleQueuedAt: 1 }, { partialFilterExpression: { settlePending: true } })
// Cron sweeps every 15 s (lib/dispatch sweepDriverCancels, lib/redispatch
// sweepRedispatchCancels) — without these each run scanned every cancelled
// ride / every ride. Checked with explain() on a scratch DB: a partial index
// is NOT used by the $elemMatch query, so that one is a plain index.
RideSchema.index({ cancelledBy: 1, updatedAt: -1 }, { partialFilterExpression: { cancelledBy: 'driver' } })
RideSchema.index({ 'driverCancels.by': 1, updatedAt: -1 })
// /api/files/[name]: a private delivery photo is matched to its ride by URL ($or
// of the three fields; each branch needs its own index or the whole $or scans).
RideSchema.index({ deliveryProofPhoto: 1 }, { sparse: true })
RideSchema.index({ deliveryFailPhoto: 1 }, { sparse: true })
RideSchema.index({ deliverySignature: 1 }, { sparse: true })
// RideCheck: checks still waiting for the rider (lib/ride-check escalation sweep).
RideSchema.index({ rideCheckOpenAt: 1 }, { partialFilterExpression: { rideCheckOpenAt: { $type: 'date' } } })

// Dev only: mongoose.models survives hot reloads (mongoose is an external
// package), so a field added here would be silently stripped by the stale
// schema until a server restart. Rebuild the model whenever this file reloads.
if (process.env.NODE_ENV !== 'production' && mongoose.models.Ride) mongoose.deleteModel('Ride')

export default mongoose.models.Ride || mongoose.model('Ride', RideSchema)
