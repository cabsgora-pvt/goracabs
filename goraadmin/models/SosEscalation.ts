import mongoose, { Schema } from 'mongoose'

// Every SOS escalation attempt (lib/sos-escalate): who was texted and how it
// went. Lets the ops team prove an alert went out, and tests check it ran.
const SosEscalationSchema = new Schema({
  alertId: { type: Schema.Types.ObjectId, ref: 'SOSAlert', index: true },
  rideId: { type: Schema.Types.ObjectId, ref: 'Ride' },
  recipients: [{ phone: String, email: String, kind: { type: String, enum: ['ops', 'contact', 'ops_email'] }, ok: Boolean, result: String, _id: false }],
  stubbed: { type: Boolean, default: false },
  // Nothing was handed to an outside channel and why: 'demo' (reviewer
  // account), 'no_sos_template' (SMS set up without its own SOS template),
  // 'no_recipients', 'not_production' (local run), 'all_failed'.
  skipped: { type: String, default: undefined },
  escalated: { type: Boolean, default: false },
  at: { type: Date, default: Date.now },
}, { versionKey: false })

export default mongoose.models.SosEscalation || mongoose.model('SosEscalation', SosEscalationSchema)
