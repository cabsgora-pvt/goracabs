import mongoose, { Schema } from 'mongoose'

// A request from a rider or driver that the admin must decide:
//   delete       — delete my account (with a reason)
//   zone_change  — driver asks to move to another zone
const AccountRequestSchema = new Schema({
  userType: { type: String, enum: ['rider', 'driver'], required: true },
  userId: { type: Schema.Types.ObjectId, required: true, index: true },
  name: String,
  phone: String,
  kind: { type: String, enum: ['delete', 'zone_change'], required: true },
  reason: String,
  note: String,
  toZoneId: String,
  toZoneName: String,
  fromZoneId: String,
  fromZoneName: String,
  // Delete requests from apps that know about it (C5): true = the person
  // agreed to lose their positive wallet balance. Unset = an older app.
  walletAck: { type: Boolean, default: undefined },
  // The balance shown when the person ticked the box: never forfeit more.
  walletAckBalance: { type: Number, default: undefined },
  // Where the request came from: 'app' (default) or 'web' (/delete-account).
  source: { type: String, default: undefined },
  // Auto-approval (lib/account-deletion sweepDueDeletions): last check and
  // why it could not run yet; forfeited = the balance given up on approval.
  autoCheckedAt: Date,
  autoBlockedReason: String,
  forfeited: Number,
  autoApproved: Boolean,
  status: { type: String, enum: ['pending', 'approved', 'rejected', 'cancelled'], default: 'pending', index: true },
  adminNote: String,
  handledAt: Date,
  handledBy: String,
}, { timestamps: true })

export default mongoose.models.AccountRequest || mongoose.model('AccountRequest', AccountRequestSchema)
