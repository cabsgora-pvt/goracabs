import mongoose, { Schema } from 'mongoose'

// Batch D15: Captain Help Center. A captain stuck on the road (puncture, flat
// battery, no fuel, breakdown …) asks the captains near them; one accepts and
// comes over. When the asker confirms they were helped, the admin's fee for
// that kind of problem (0 = free, the default) moves from the asker's wallet
// to the helper's (lib/driver-help).
const HelpRequestSchema = new Schema({
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver', required: true },   // who asked
  askerName: String,
  askerPhone: String,
  type: { type: String, required: true },   // HELP_TYPES key
  note: String,
  lat: Number,
  lng: Number,
  zoneId: String,
  isDemo: { type: Boolean, default: undefined },
  // open → accepted → done; open / accepted → cancelled; open → expired.
  status: { type: String, enum: ['open', 'accepted', 'done', 'cancelled', 'expired'], default: 'open' },
  expiresAt: Date,
  helperId: { type: Schema.Types.ObjectId, ref: 'Driver' },
  helperName: String,
  helperPhone: String,
  acceptedAt: Date,
  doneAt: Date,
  cancelledAt: Date,
  cancelledBy: String,       // 'asker' | 'admin' | 'system'
  declinedBy: { type: [String], default: undefined },
  // The fee when the request was made (rupees; 0 = free) and whether it moved.
  fee: { type: Number, default: 0 },
  feePaid: { type: Boolean, default: undefined },
  // Captains told about it (push), for the admin.
  notified: { type: Number, default: 0 },
}, { timestamps: true })

HelpRequestSchema.index({ status: 1, createdAt: -1 })
HelpRequestSchema.index({ driverId: 1, createdAt: -1 })
HelpRequestSchema.index({ helperId: 1, createdAt: -1 })

if (process.env.NODE_ENV !== 'production' && mongoose.models.HelpRequest) mongoose.deleteModel('HelpRequest')
export default mongoose.models.HelpRequest || mongoose.model('HelpRequest', HelpRequestSchema)
