import mongoose, { Schema } from 'mongoose'

// What a fleet owner earned from each of their drivers' rides, and what Gora
// paid them (lib/fleet). `amount` is always positive; `type` says which way.
const FleetLedgerSchema = new Schema({
  fleetOwnerId: { type: Schema.Types.ObjectId, ref: 'FleetOwner', required: true, index: true },
  type: { type: String, enum: ['ride_share', 'payout'], required: true },
  amount: { type: Number, required: true },
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver' },
  rideId: { type: Schema.Types.ObjectId, ref: 'Ride' },
  percent: Number,
  base: Number,
  note: { type: String, default: '' },
  balanceAfter: Number,
  by: { type: String, default: '' },   // admin email for payouts
}, { timestamps: true })

// One share per ride, ever.
FleetLedgerSchema.index({ rideId: 1, type: 1 }, { unique: true, partialFilterExpression: { type: 'ride_share' } })

export default mongoose.models.FleetLedger || mongoose.model('FleetLedger', FleetLedgerSchema)
