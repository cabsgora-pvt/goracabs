import mongoose, { Schema } from 'mongoose'
import { randomInt } from 'crypto'
const UserSchema = new Schema({
  name: String,
  phone: { type: String, unique: true },
  email: String,
  status: { type: String, enum: ['active', 'blocked', 'deleted'], default: 'active' },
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
  walletBalance: { type: Number, default: 0 },
  // Razorpay payment ids already added by a wallet top-up, checked and pushed in
  // the same update as the credit so one payment is never added twice.
  walletRechargeRefs: { type: [String], default: undefined, select: false },
  totalRides: { type: Number, default: 0 },
  profilePic: String,
  profilePicUrl: String,
  city: String,
  gender: { type: String, enum: ['female', 'male', 'other'] },
  idNumber: String,
  idPhotoUrl: String,
  // "Continue with Google" (lib/google-signin): the Google account linked to
  // this phone's account after an OTP. Unique: one Google account, one account.
  googleSub: { type: String, unique: true, sparse: true },
  googleEmail: String,
  googleLinkedAt: Date,
  fcmToken: String,
  // First seen with a rider app that can answer RideCheck (1.8.3+): an answer,
  // a 1.8.3-only screen, or an x-app-version header (lib/ride-check).
  rideCheckCapableAt: Date,
  fcmPlatform: String,   // 'android' | 'ios', with fcmToken (C10)
  // The rider app's language for push texts (lib/rider-i18n, B25), sent with
  // POST /api/auth/user/fcm-token { language }. Unset = English.
  appLanguage: { type: String, enum: ['en', 'hi', 'gu', 'mr', 'pa', 'bn', 'raj'] },
  // Up to 5 distinct app install ids (x-device-id), the newest last (C11):
  // one referral / one once-per-rider coupon per device.
  deviceIds: { type: [String], default: undefined },
  referralCode: { type: String, unique: true, sparse: true },
  referredCount: { type: Number, default: 0 },
  referralEarnings: { type: Number, default: 0 },
  // Signed up with another rider's code (lib/referral): both are rewarded once,
  // on this rider's first completed ride, while referral is switched on.
  referredBy: { type: Schema.Types.ObjectId, ref: 'User', default: null },
  referralRewardedAt: { type: Date, default: null },
  // Home / Work favourites, synced from the rider app: { address, lat, lng } | null.
  savedPlaces: {
    home: { type: Schema.Types.Mixed, default: null },
    work: { type: Schema.Types.Mixed, default: null },
  },
  // The rider's permanent 4-digit ride PIN (Rapido-style): the start OTP of
  // every ride they book, whatever the service. Made once, from a CSPRNG —
  // here for a new account, by ensureRidePin (lib/ride-otp) for an older one.
  // Not unique. Not selected by default, so no user listing carries it; the
  // rider's own profile and the book route ask for it.
  ridePin: { type: String, select: false, default: () => String(randomInt(1000, 10000)) },
  // Reviewer demo account (settings.reviewAccess, lib/review-access): isolated
  // from real drivers, payments, payouts, SOS SMS, dashboards and finance.
  isDemo: { type: Boolean, default: undefined },
  // "Share my rides automatically" (lib/trip-share): 'always' | 'night'
  // (10 PM–6 AM IST); unset = off. Set through /api/user/auto-share.
  autoShareRides: { type: String, enum: ['off', 'always', 'night'], default: undefined },
  // The Terms / Privacy versions accepted at the last successful OTP sign-in
  // (lib/legal recordConsent).
  consent: { termsVersion: String, privacyVersion: String, at: Date, ip: String },
}, { timestamps: true })
UserSchema.index({ deviceIds: 1 }, { sparse: true })
// Dev hot reload: re-register so a changed schema is used (as Driver / Ride do).
if (process.env.NODE_ENV !== 'production' && mongoose.models.User) mongoose.deleteModel('User')
export default mongoose.models.User || mongoose.model('User', UserSchema)
