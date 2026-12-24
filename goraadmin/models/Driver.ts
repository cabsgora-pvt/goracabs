import mongoose, { Schema } from 'mongoose'
const DocumentSchema = new Schema({
  name: String,
  type: String,          // 'aadhaar' | 'pan' | 'rc' | 'insurance' | 'dl'
  number: String,        // document number entered by the driver
  fileUrl: String,       // front image (kept for backward compatibility)
  frontUrl: String,      // front image
  backUrl: String,       // back image (aadhaar / insurance)
  status: { type: String, enum: ['pending', 'verified', 'rejected'], default: 'pending' },
  expiryDate: String,    // insurance expiry (yyyy-MM-dd)
  uploadedAt: Date,
  // When an admin approved a renewed copy (lib/doc-renewal approveRenewal).
  verifiedAt: Date,
})
// One of the driver's vehicles (My vehicles in the driver app, lib/driver-vehicles).
// Dispatch never reads this list: the ACTIVE vehicle is copied into the flat
// fields below (selectedVehicleTypeId/Name, vehicleType, vehicleNumber,
// vehicleRegistrationNumber, vehicleModel, vehicleYear) whenever it changes.
// Admin approval (2026-12-23): a vehicle the captain adds in the app is stored
// with reviewStatus 'pending' and cannot be made active (so dispatch never
// sees its type) until an admin approves its documents (POST
// /api/drivers/[id]/vehicles/[vid]/review, lib/vehicle-review). A missing
// reviewStatus means approved: every vehicle from before this step and the
// registration vehicle (checked with the driver's own approval). A shared
// copy (source 'shared') stores none: the owner's vehicle decides.
const DriverVehicleSchema = new Schema({
  vehicleTypeId: String,
  vehicleTypeName: String,
  model: String,
  year: { type: Number, default: null },
  // Normalised (lib/driver-vehicles normalisePlate): upper-case A-Z / 0-9 only.
  registrationNumber: String,
  addedAt: { type: Date, default: Date.now },
  // 'registration' = the vehicle from sign-up (moved here lazily), 'app' = added
  // later, 'shared' = another driver's vehicle they shared with this one.
  source: { type: String, enum: ['registration', 'app', 'shared'], default: 'app' },
  // Shift taxis (lib/driver-vehicles): on the OWNER's vehicle, the co-drivers
  // it is shared with (driver ids, max 3); on a co-driver's copy, the owner.
  sharedWith: { type: [String], default: undefined },
  sharedFrom: { type: String, default: null },
  // The vehicle's documents, given when it was added in the app
  // (lib/vehicle-docs): [{ type, name, frontUrl, backUrl?, number?, expiry? }].
  documents: { type: Schema.Types.Mixed, default: undefined },
  // Admin review of a vehicle added in the app (see above). reviewNote is the
  // reject reason (cleared when the captain sends the documents again);
  // reviewedBy the admin's e-mail ('zone:<e-mail>' for a zone admin);
  // reviewSubmittedAt when it was last sent for review (add / re-submit).
  reviewStatus: { type: String, enum: ['pending', 'approved', 'rejected'], default: undefined },
  reviewNote: { type: String, default: undefined },
  reviewedAt: { type: Date, default: undefined },
  reviewedBy: { type: String, default: undefined },
  reviewSubmittedAt: { type: Date, default: undefined },
})
const DriverSchema = new Schema({
  name: String,
  phone: { type: String, unique: true },
  email: String,
  profilePicUrl: String,
  // ── Face verification (identity re-check mid-ride) ──
  // Embedding captured once at registration (MobileFaceNet-style vector from
  // the driver app's on-device model). Later verification attempts compare
  // their own embedding against this one server-side — never trusting the
  // device's own "matched" claim.
  faceSignature: { type: [Number], default: undefined },
  faceReferencePhotoUrl: String,       // the frontal shot the signature was derived from
  faceSignatureSavedAt: Date,
  // When the driver ticked the face-capture consent (face enrolment sends
  // faceConsent: true). null = enrolled by an app without the consent step.
  faceConsentAt: { type: Date, default: undefined },
  // Reviewer demo account (lib/review-access) and the Terms / Privacy versions
  // accepted at the last OTP sign-in (lib/legal recordConsent).
  isDemo: { type: Boolean, default: undefined },
  consent: { termsVersion: String, privacyVersion: String, at: Date, ip: String },
  // Set when a mid-ride check comes back mismatched or unanswered. Blocks the
  // driver from going online again until they pass a fresh check.
  faceVerificationRequired: { type: Boolean, default: false },
  faceVerificationReason: String,      // 'mismatch' | 'no_response'
  // Set by an admin (POST /api/drivers/{id}/face-reset) to let an already
  // submitted/approved driver capture a new reference face once. Cleared by
  // auth/driver/face-signature when it is used.
  faceResetAllowed: { type: Boolean, default: false },
  // Short per-driver lease held by POST /rides/{id}/accept (lib/dispatch).
  acceptLeaseUntil: { type: Date, default: null },
  // Self-declared at registration, optional. Undeclared (undefined) drivers are
  // simply not matched when a rider asks for a female driver — never blocked
  // from other rides.
  gender: { type: String, enum: ['female', 'male', 'other'] },
  status: { type: String, enum: ['pending', 'approved', 'blocked', 'rejected', 'deleted'], default: 'pending' },
  // The status the driver had when they were blocked; an unblock puts it back
  // (approved only if they still pass the approval checks — lib/driver-block).
  statusBeforeBlock: { type: String, default: undefined },
  // Account hold: the person can still sign in and see their account, but a
  // held driver cannot go online or take rides, and a held rider cannot book.
  // kind 'face' (wrong face scan), 'wallet' (wallet mis-transaction), 'manual'.
  accountHold: {
    active: { type: Boolean, default: false },
    kind: { type: String, enum: ['face', 'wallet', 'manual', 'other'], default: 'manual' },
    reason: String,
    at: Date,
    by: String,
  },
  deletedAt: Date,
  // Bumped to revoke every token already issued (soft delete, block, "log out
  // everywhere"). Tokens carry it as `tv`; see lib/auth requireActive*.
  tokenVersion: { type: Number, default: 0 },
  // Zone: set by the admin (manual), or followed from the driver's location
  // when zoneAuto is on. Every change is kept in zoneHistory.
  zoneAuto: { type: Boolean, default: false },
  zoneHistory: [{ from: String, fromName: String, to: String, toName: String, by: String, at: Date, _id: false }],
  // Automatic zone follow (lib/zone-auto): the zone the driver's fixes have
  // been inside since `firstAt`. Switched only after a second fix ≥ 60 s later.
  // Agent R: also the latest fix inside it (lastAt/lastLat/lastLng) and how many
  // plausible fixes; a switch needs fixes spanning >= ZONE_AUTO_CONFIRM_MS.
  zoneAutoCandidate: { zoneId: String, firstAt: Date, lastAt: Date, lastLat: Number, lastLng: Number, fixes: Number },
  // "You are now in X zone. Switch?" (lib/zone-switch), for drivers WITHOUT
  // zoneAuto: the other zone their fixes have been inside since firstAt
  // (zoneDwell); once that stay is long enough (admin: driverApp.zoneSwitchAskMin)
  // the app asks (zoneSwitchAsk). "No" is kept in zoneSwitchDeclined until the
  // driver leaves that zone.
  zoneDwell: { zoneId: String, zoneName: String, firstAt: Date, lastAt: Date, lastLat: Number, lastLng: Number, fixes: Number },
  zoneSwitchAsk: { zoneId: String, zoneName: String, at: Date },
  zoneSwitchDeclined: { zoneId: String, at: Date },
  // ── Dispatch fairness (lib/dispatch recordDriverEvent) — additive ──
  // Rolling 24 h counters, the last few rejects, and an offer cool-down after
  // too many rejects (the open pool stays visible; only offers stop).
  dispatchStats: {
    windowStart: Date,
    offers: { type: Number, default: 0 },
    accepts: { type: Number, default: 0 },
    rejects: { type: Number, default: 0 },
    cancels: { type: Number, default: 0 },
  },
  recentRejectsAt: { type: [Date], default: undefined },
  offerCooldownUntil: Date,
  // Ride preference types (admin-defined, e.g. 'pet_friendly') this driver offers.
  ridePreferences: { type: [String], default: [] },
  isOnline: { type: Boolean, default: false },
  // Driver opts in to receive intercity outstation requests (off by default — taxi only)
  acceptsOutstation: { type: Boolean, default: false },
  // Driver opts in to receive hourly rental package requests
  acceptsRental: { type: Boolean, default: false },
  // Driver opts in to receive hire-a-driver requests (drive customer's own car)
  acceptsHireDriver: { type: Boolean, default: false },
  // A "Hire a Driver" account: the driver has no vehicle of their own and
  // drives the customer's car. Takes hire_driver rides only (any vehicle
  // type); asked no vehicle documents (register/vehicle {driverOnly:true}).
  driverOnly: { type: Boolean, default: false },
  // Driver opts in to receive parcel/delivery requests
  acceptsDelivery: { type: Boolean, default: false },
  // Taxi is on unless the driver turned it off (driver app 1.6.5: several
  // services, at least one). false = no taxi rides; absent / true = taxi on
  // (when the admin allows it), as for every older account.
  acceptsTaxi: { type: Boolean, default: undefined },
  // The ONE service the driver takes right now (driver app 1.5.3+, Trip
  // preferences is single-choice): only rides of this service are offered
  // and accepted (lib/dispatch serviceOptInFilter / driverEligibleFor, the
  // pending feed). Unset = the older rule: taxi (when allowed) plus every
  // accepts* service — what apps before 1.5.3 still get; a save from such an
  // app (accepts* without activeService) unsets it again.
  activeService: { type: String, enum: ['taxi', 'rental', 'outstation', 'hire_driver', 'delivery'], default: undefined },
  // Admin gates which services a driver is ALLOWED to enable. If false, the
  // option is hidden in the driver's Preferences and forced off.
  allowTaxi: { type: Boolean, default: true },
  allowRental: { type: Boolean, default: true },
  allowOutstation: { type: Boolean, default: true },
  allowHireDriver: { type: Boolean, default: true },
  allowDelivery: { type: Boolean, default: true },
  vehicleNumber: String,
  vehicleModel: String,
  // Model year of the vehicle (tier rules: "2019 or newer").
  vehicleYear: { type: Number, default: null },
  // A higher-tier driver (Prime SUV) who also takes lower-tier rides of the
  // same category (Cab). Off by default; see lib/vehicle-tiers.
  acceptLowerTiers: { type: Boolean, default: false },
  // Batch D13: which lower tiers (names) the driver takes when acceptLowerTiers
  // is on. Unset = all of them (apps before 1.7.2 had one switch).
  lowerTiersAccepted: { type: [String], default: undefined },
  vehicleType: String,
  rating: { type: Number, default: 0 },
  totalRides: { type: Number, default: 0 },
  totalEarnings: { type: Number, default: 0 },
  walletBalance: { type: Number, default: 0 },
  // Razorpay payment ids already credited by a wallet recharge. Checked and
  // pushed in the same update as the credit, so one payment is never added twice.
  walletRechargeRefs: { type: [String], default: undefined, select: false },
  // Ride settlement steps already applied to this wallet ('<rideId>:<step>',
  // lib/settlement driverMove): claimed in the same update that moves the
  // money, so a resumed or retried settlement never pays a step twice. Only
  // the latest SETTLE_REFS_KEEP are kept (a resume looks back hours, not years).
  settleRefs: { type: [String], default: undefined, select: false },
  // ── Referral ──
  referralCode: { type: String, index: true },
  referredBy: { type: String, default: '' },      // code the driver signed up with
  referredCount: { type: Number, default: 0 },     // how many drivers used this driver's code
  referralEarnings: { type: Number, default: 0 },  // total ₹ earned from referrals
  // Referral rewards are paid once, when an admin approves the referred driver
  // (drivers/{id}/approve), claimed atomically on this flag.
  referralRewardPaid: { type: Boolean, default: false },
  // Driver's own payment/UPI QR image (shown to riders for direct payment)
  paymentQrUrl: { type: String, default: '' },
  // The driver's UPI ID (name@bank) for the cash-ride "Scan to pay" QR. Set
  // by the driver (PUT /api/auth/driver/banks {upiId}); '' until then.
  upiId: { type: String, default: '' },
  // A UPI QR image the driver can be paid out to instead of a bank account
  // (their own private upload; PUT /api/auth/driver/banks {upiQrUrl}).
  upiQrUrl: { type: String, default: '' },
  upiQrChangedAt: Date,
  // Sequential serial for the Gora Captain ID card (assigned lazily)
  serialNo: { type: Number },
  // ── Subscription (Rapido-style pass; overrides ride commission while active) ──
  subscriptionActive: { type: Boolean, default: false },
  subscriptionPlanId: { type: Schema.Types.ObjectId, ref: 'SubscriptionPlan' },
  subscriptionPlanName: { type: String, default: '' },
  subscriptionStartedAt: Date,
  subscriptionExpiresAt: Date,
  // Last pass bought from the wallet: a second wallet purchase of the same plan
  // within 30 s is a double tap (lib/payment-credit applyDriverSubscription).
  subscriptionWalletBoughtAt: Date,
  subscriptionWalletPlanId: String,
  subscriptionCommissionPercent: { type: Number, default: 0 }, // commission while subscribed (usually 0)
  // The services the pass applies to, copied from the plan at purchase
  // (lib/commission passCoversService). Empty / missing = every service.
  subscriptionServices: { type: [String], default: undefined },
  // The zone the pass was bought in: it works only there (lib/commission
  // passValidIn). Empty = a pass from before this rule, valid everywhere.
  subscriptionZoneId: { type: String, default: '' },
  documents: [DocumentSchema],
  // "Continue with Google" (lib/google-signin): the Google account linked to
  // this phone's account after an OTP. Unique: one Google account, one account.
  googleSub: { type: String, unique: true, sparse: true },
  googleEmail: String,
  googleLinkedAt: Date,
  fcmToken: String,
  // The captain app's language (POST /auth/driver/fcm-token { language }):
  // pushes to this driver are written in it (lib/driver-i18n). Unset = English.
  appLanguage: { type: String, enum: ['en', 'hi', 'gu', 'mr', 'pa', 'bn', 'raj'] },
  currentLat: Number,
  currentLng: Number,
  currentHeading: { type: Number, default: 0 },   // 0-360, used to rotate driver marker on map
  locationUpdatedAt: Date,                          // last time location was pushed
  // Set when the dispatch sweep took an online driver offline because their
  // location went silent (lib/dispatch sweepStaleOnline). Their next location
  // ping or heartbeat puts them back online and clears it.
  autoOfflineAt: Date,
  // C7: the phone reported a fake (mock) GPS fix — the last time and how often.
  mockLocationAt: Date,
  mockLocationCount: { type: Number, default: undefined },
  // C8: required documents past their expiry (lib/doc-expiry, hourly), and the
  // expiry reminders already sent (keys 'type:yyyy-MM-dd:days').
  docsExpired: {
    type: [{ type: { type: String }, name: String, expiry: String, _id: false }],
    default: undefined,
  },
  docReminders: { type: [String], default: undefined },
  // R2 (red fix 2026-12-22): a renewed copy of an expired / expiring document
  // the captain sent from the app (POST /api/auth/driver/documents/renewals,
  // lib/doc-renewal), one per document type, waiting for an admin. Kept apart
  // from documents[] so nothing that reads the verified documents (approval,
  // expiry, the ID card) ever sees an unchecked copy. Approve moves it into
  // documents[] (and the active vehicle's copy) and removes it; reject keeps it
  // with status 'rejected' and the reason until the captain sends another.
  // The images are the captain's private KYC uploads (/api/files/…).
  docRenewals: {
    type: [{
      type: { type: String }, name: String, number: String,
      frontUrl: String, backUrl: String,
      expiryDate: String,          // the new expiry day, yyyy-MM-dd (IST)
      status: { type: String, enum: ['pending', 'rejected'], default: 'pending' },
      reason: String,              // why an admin did not accept it
      uploadedAt: Date, reviewedAt: Date,
      _id: false,
    }],
    default: undefined,
  },
  // D8 (batch 2026-12-16): the IST day ('YYYY-MM-DD') on which this driver
  // reached the admin's daily cancel limit (lib/cancel-limit) — offline and out
  // of dispatch until the next IST day.
  cancelBlockedDay: String,
  // ── Go Home / destination mode (lib/go-home) ──
  // While active, dispatch offers this driver only instant taxi / parcel rides
  // whose drop brings them meaningfully closer to (lat, lng). Ends by itself at
  // expiresAt, within GO_HOME.ARRIVE_KM of the place, or after a ride completed
  // near it (endReason). Uses are counted per IST day in goHomeUses.
  goHome: {
    type: new Schema({
      active: { type: Boolean, default: false },
      lat: Number, lng: Number, address: String,
      startedAt: Date, expiresAt: Date,
      startLat: Number, startLng: Number,
      endedAt: Date,
      // 'driver' | 'arrived' | 'completed_near' | 'expired' | 'disabled' | 'service'
      endReason: String,
    }, { _id: false }),
    default: undefined,
  },
  goHomeUses: { type: new Schema({ day: String, count: Number }, { _id: false }), default: undefined },
  // The driver's saved Home for Go Home (PUT /api/auth/driver/go-home).
  goHomePlace: { type: new Schema({ lat: Number, lng: Number, address: String }, { _id: false }), default: undefined },
  fleetOwnerId:{ type: Schema.Types.ObjectId, ref: 'FleetOwner' },
  // Registration fields
  state: String,
  zoneId: String,
  zoneName: String,
  registrationStep: { type: String, default: 'otp' },
  rejectionReason: String,
  selectedVehicleTypeId: String,
  selectedVehicleTypeName: String,
  vehicleRegistrationNumber: String,
  // ── My vehicles (lib/driver-vehicles) ──
  // Unset on drivers from before this list existed: their single vehicle is
  // moved into vehicles[0] the first time the list is read.
  vehicles: { type: [DriverVehicleSchema], default: undefined },
  activeVehicleId: { type: String, default: null },
  // Another account tried to add one of this driver's plates (last 10), and
  // when the driver last dismissed those alerts in the app.
  vehicleClaimAttempts: { type: [{ registrationNumber: String, at: Date, _id: false }], default: undefined },
  vehicleAlertsSeenAt: Date,
  bankDetails: {
    accountHolderName: String,
    bankName: String,
    branch: String,
    accountNumber: String,
    ifscCode: String,
    accountType: { type: String, enum: ['savings', 'current'], default: 'savings' },
  },
  // When bankDetails was last set (register/bank). Saved bankAccounts carry it in
  // their own _id. Used to flag withdrawals right after a bank change.
  bankUpdatedAt: Date,
  // Multiple saved bank accounts for withdrawals (driver adds/selects via radio)
  bankAccounts: {
    type: [{
      accountHolderName: String,
      bankName: String,
      accountNumber: String,
      ifscCode: String,
    }],
    default: [],
  },
}, { timestamps: true })
// Dev only: rebuild the model on hot reload so newly added fields are not
// stripped by the stale cached schema (same as models/Ride.ts).
// Dispatch / admin-list indexes (additive). Nearby-driver lookup filters on
// status + isOnline + vehicle type and orders by freshest location.
DriverSchema.index({ status: 1, isOnline: 1, selectedVehicleTypeName: 1, locationUpdatedAt: -1 })
DriverSchema.index({ zoneId: 1 })
DriverSchema.index({ status: 1, createdAt: -1 })
// Nearby-driver map (rides/nearby-drivers): online + approved + fresh fix.
DriverSchema.index({ isOnline: 1, status: 1, locationUpdatedAt: -1 })
// "Is this plate on another account?" (lib/driver-vehicles findPlateOwner).
DriverSchema.index({ 'vehicles.registrationNumber': 1 })
// Pending document renewals (admin alerts poll + Needs review page).
DriverSchema.index({ 'docRenewals.status': 1 }, { sparse: true })
// Vehicles waiting for an admin (alerts poll, Vehicles to review, lib/vehicle-review).
DriverSchema.index({ 'vehicles.reviewStatus': 1 }, { sparse: true })
if (process.env.NODE_ENV !== 'production' && mongoose.models.Driver) mongoose.deleteModel('Driver')
export default mongoose.models.Driver || mongoose.model('Driver', DriverSchema)
