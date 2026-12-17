import mongoose, { Schema } from 'mongoose'

// Every auto-share of a ride with the rider's trusted contacts (lib/trip-share):
// who got an SMS / a push and how it went. Phone numbers are masked (country
// code + last 4 digits). One row per ride that matched the rider's choice.
const TripShareLogSchema = new Schema({
  rideId: { type: Schema.Types.ObjectId, ref: 'Ride', index: true },
  riderId: { type: Schema.Types.ObjectId, ref: 'User' },
  mode: String,                       // the rider's choice: 'always' | 'night'
  recipients: [{
    kind: { type: String, enum: ['sms', 'push'] },
    phone: String,                    // masked
    userId: String,                   // push: the contact's Gora rider account
    ok: Boolean,
    result: String,
    _id: false,
  }],
  smsSent: { type: Number, default: 0 },
  pushSent: { type: Number, default: 0 },
  stubbed: { type: Boolean, default: false },
  // Why nothing (or no SMS) went out: 'no_contacts', 'demo',
  // 'no_share_template' (no ride-share SMS template in Settings → SMS),
  // 'not_production' (local run), 'all_failed'.
  skipped: { type: String, default: undefined },
  at: { type: Date, default: Date.now },
}, { versionKey: false })

export default mongoose.models.TripShareLog || mongoose.model('TripShareLog', TripShareLogSchema)
