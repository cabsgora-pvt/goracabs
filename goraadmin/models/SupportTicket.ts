import mongoose, { Schema } from 'mongoose'
const MessageSchema = new Schema({
  sender: String,
  message: String,
  sentAt: { type: Date, default: Date.now },
})
const TicketSchema = new Schema({
  userId: { type: Schema.Types.ObjectId, ref: 'User' },
  driverId: { type: Schema.Types.ObjectId, ref: 'Driver' },
  role: { type: String, enum: ['user', 'driver'], default: 'user' },
  userName: String,        // requester display name (driver or user)
  driverPhone: String,
  zoneName: String,
  subject: String,
  category: String,
  // The ride a complaint is about, when there is one (a reported toll).
  rideId: { type: Schema.Types.ObjectId, ref: 'Ride' },
  priority: { type: String, enum: ['low', 'medium', 'high'], default: 'medium' },
  status: { type: String, enum: ['open', 'in_progress', 'resolved', 'closed'], default: 'open' },
  messages: [MessageSchema],
  // Screenshots the requester attached (their own uploads, usually private
  // /api/files/… links; lib/support-attachments).
  attachments: { type: [String], default: undefined },
}, { timestamps: true })
TicketSchema.index({ status: 1 })
export default mongoose.models.SupportTicket || mongoose.model('SupportTicket', TicketSchema)
