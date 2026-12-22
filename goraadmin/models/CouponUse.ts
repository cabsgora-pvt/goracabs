import mongoose, { Schema } from 'mongoose'

// Uses of a coupon by one rider, for a code that may be used more than once
// per rider (PromoCode.perRiderLimit > 1; lib/promo redeemPromo). _id is
// "<riderId>:<CODE>", so there is exactly one counter per rider and code and
// the reservation ($inc while n < limit) is atomic. A once-per-rider code
// uses the "coupon:<CODE>" claim on the User instead.
const CouponUseSchema = new Schema({
  _id: { type: String },
  riderId: { type: Schema.Types.ObjectId, ref: 'User', index: true },
  code: String,
  n: { type: Number, default: 0 },
}, { timestamps: true })

export default mongoose.models.CouponUse || mongoose.model('CouponUse', CouponUseSchema)
