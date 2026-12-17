import mongoose, { Schema } from 'mongoose'
const SettingsSchema = new Schema({
  key: { type: String, unique: true, default: 'global' },
  general: { type: Schema.Types.Mixed, default: {} },
  payment: { type: Schema.Types.Mixed, default: {} },
  maps: { type: Schema.Types.Mixed, default: {} },
  sms: { type: Schema.Types.Mixed, default: {} },
  mail: { type: Schema.Types.Mixed, default: {} },
  firebase: { type: Schema.Types.Mixed, default: {} },
  services: { type: Schema.Types.Mixed, default: {} },
  // Driver-app rules: { walletBlockEnabled, maxNegativeWallet }
  driverApp: { type: Schema.Types.Mixed, default: {} },
  // Franchise mode switch: { enabled, changedAt, changedBy } — lib/franchise.
  franchise: { type: Schema.Types.Mixed, default: {} },
  // Support / safety: { opsPhones: '98xxxxxxxx, 97xxxxxxxx' } — SOS alerts are
  // sent by SMS to these numbers (lib/sos-escalate).
  support: { type: Schema.Types.Mixed, default: {} },
  // Money switches, all OFF until the admin turns them on (lib/fares-policy):
  // { surgeEnabled, cancellationFeeFromWallet }
  fares: { type: Schema.Types.Mixed, default: {} },
  // Captain Pass / commission modes: { captainPass, commission, changedAt }
  // (lib/driver-gates; saved only through /api/settings/driver-plans).
  driverPlans: { type: Schema.Types.Mixed, default: {} },
  // Captain Pass purchase: { gstPercent (0 = no GST), terms[] } (lib/captain-pass;
  // saved only through /api/settings/captain-pass).
  captainPass: { type: Schema.Types.Mixed, default: {} },
  // Airport / station parking: { defaults: { airport: { pickupFee, dropFee }, … } }
  // (lib/parking; saved only through /api/parking-spots/defaults).
  parking: { type: Schema.Types.Mixed, default: {} },
  // Account deletion: { autoDays (1–30, default 7) } — lib/account-deletion.
  accountDeletion: { type: Schema.Types.Mixed, default: {} },
  // Captain Help Center (batch D15): { enabled, radiusKm, fees: { puncture, … } }
  // (lib/driver-help; saved only through /api/driver-help/settings).
  driverHelp: { type: Schema.Types.Mixed, default: undefined },
  // Batch D16: captain training videos [{ id, title, description, url, active }].
  driverTraining: { type: Schema.Types.Mixed, default: undefined },
  // Trip-safety switches (lib/safety-settings, defaults there):
  // faceCheck { minGapMinutes, enforceAtStart }, dispatch { redispatchOnDriverCancel },
  // drivers { blockMockLocation, blockOnExpiredDocs }, fraud { deviceChecks }.
  faceCheck: { type: Schema.Types.Mixed, default: undefined },
  dispatch: { type: Schema.Types.Mixed, default: undefined },
  drivers: { type: Schema.Types.Mixed, default: undefined },
  fraud: { type: Schema.Types.Mixed, default: undefined },
  // RideCheck { enabled (default on), stopMinutes 3–30 (default 8) } — lib/safety-settings.
  rideCheck: { type: Schema.Types.Mixed, default: undefined },
  // Store reviewer demo login: { enabled, expiresAt, riderPhones[], driverPhones[],
  // otpHash, updatedAt, updatedBy } (lib/review-access; saved only through
  // /api/settings/review-access, never returned by /api/settings).
  reviewAccess: { type: Schema.Types.Mixed, default: undefined },
  // Last time the OTP SMS caps refused a send: { at, scope, count, cap } (lib/otp).
  smsCapHit: { type: Schema.Types.Mixed, default: undefined },
  // Secret paths (lib/settings-secrets SECRET_PATHS) the admin cleared on
  // purpose: lib/settings keeps them empty instead of falling back to
  // data/settings.json. Set by POST /api/settings only.
  cleared: { type: [String], default: undefined },
}, { timestamps: true })
export default mongoose.models.Settings || mongoose.model('Settings', SettingsSchema)
