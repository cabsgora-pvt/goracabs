import mongoose, { Schema } from 'mongoose'

// One row per mid-ride identity re-check (or a standalone re-verify after a
// lock). Kept even on a match, so the admin has a full audit trail, not just
// the failures.
const FaceVerificationSchema = new Schema({
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver', required: true, index: true },
  rideId: { type: Schema.Types.ObjectId, ref: 'Ride' }, // null for a standalone re-verify (clearing a lock)
  // 'pickup': the check before the trip starts (C1). 'midtrip' (or missing on
  // a row with a rideId): the old random check during the trip, now only a flag.
  stage: { type: String, enum: ['pickup', 'midtrip'], default: undefined },
  status: {
    type: String,
    enum: ['pending', 'matched', 'mismatch', 'no_response'],
    default: 'pending',
  },
  photoUrl: String,       // the attempt's captured photo, for the admin to eyeball against faceReferencePhotoUrl
  matchScore: Number,     // cosine similarity vs the stored signature, when a photo was submitted
  triggeredAt: { type: Date, default: Date.now },
  respondedAt: Date,
  deadlineAt: { type: Date, required: true },
  reviewedByAdmin: { type: Boolean, default: false },
}, { timestamps: true })

FaceVerificationSchema.index({ driverId: 1, createdAt: -1 })
// Overdue-check sweep (lib/face-sweep): pending attempts past their deadline.
FaceVerificationSchema.index({ status: 1, deadlineAt: 1 })
// Pickup check lookup (C1): this driver's check for this ride.
FaceVerificationSchema.index({ rideId: 1, driverId: 1, stage: 1 }, { sparse: true })

export default mongoose.models.FaceVerification || mongoose.model('FaceVerification', FaceVerificationSchema)
