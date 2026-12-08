import mongoose, { Schema } from 'mongoose'

// One row per subscription purchase — full history of a driver's memberships.
const DriverSubscriptionSchema = new Schema({
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver', index: true },
  planId: { type: Schema.Types.ObjectId, ref: 'SubscriptionPlan' },
  planName: String,
  price: Number,          // the plan price (Gora's revenue, lib/finance)
  // GST added on top (lib/captain-pass): the driver paid price + gstAmount =
  // total. 0 / missing = no GST (every pass before GST existed).
  gstPercent: { type: Number, default: 0 },
  gstAmount: { type: Number, default: 0 },
  total: Number,
  durationDays: Number,
  commissionPercentWhileActive: { type: Number, default: 0 },
  // The services this pass applied to ([] = all), as the plan had them.
  services: { type: [String], default: [] },
  startedAt: Date,
  expiresAt: Date,
  status: { type: String, enum: ['active', 'expired', 'cancelled'], default: 'active' },
  // Ended before its expiry: when, and why ('city_change': the driver moved to
  // another zone, lib/zone-switch — a pass works only in the zone it was
  // bought in). No refund; the price stays in revenue.
  endedAt: Date,
  endReason: String,
  // The driver's zone when they bought it, and the zone admin's part of the
  // price, fixed at purchase (lib/commission.ts). A subscribed driver pays no
  // ride commission, so in franchise mode this is how the zone admin earns
  // from them. zoneAdminId null / amount 0 = all of it is Gora's.
  zoneId: { type: Schema.Types.ObjectId, ref: 'Zone', default: null },
  paidVia: { type: String, enum: ['wallet', 'razorpay'], default: 'wallet' },
  franchiseShare: {
    type: new Schema({
      zoneAdminId: { type: Schema.Types.ObjectId, ref: 'ZoneAdmin', default: null },
      zoneId: { type: Schema.Types.ObjectId, ref: 'Zone', default: null },
      percent: Number, base: Number, amount: Number, at: Date,
    }, { _id: false }),
    default: undefined,
  },
}, { timestamps: true })

DriverSubscriptionSchema.index({ 'franchiseShare.zoneAdminId': 1, createdAt: 1 }, { sparse: true })

export default mongoose.models.DriverSubscription || mongoose.model('DriverSubscription', DriverSubscriptionSchema)
