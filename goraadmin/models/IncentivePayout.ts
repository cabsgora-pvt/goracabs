import mongoose, { Schema } from 'mongoose'

// One row per incentive paid: a driver earns each rule's reward at most once
// per period (the unique index makes a double payout impossible).
const IncentivePayoutSchema = new Schema({
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver', required: true },
  ruleId: { type: Schema.Types.ObjectId, ref: 'IncentiveRule', required: true },
  title: String,
  periodStart: { type: Date, required: true },
  amount: { type: Number, required: true },
  paidAt: { type: Date, default: Date.now },
}, { timestamps: true })

IncentivePayoutSchema.index({ driverId: 1, ruleId: 1, periodStart: 1 }, { unique: true })

export default mongoose.models.IncentivePayout || mongoose.model('IncentivePayout', IncentivePayoutSchema)
