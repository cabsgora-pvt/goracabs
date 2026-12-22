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
  // Category 'lost_item' (lib/lost-item): a rider's report about a completed
  // ride, raised by the rider (role 'user') with the ride's driver in driverId.
  // The driver answers once they have looked (answer / note / answeredAt);
  // both sides also land in `messages`.
  lostItem: {
    type: new Schema({
      description: String,
      photo: String,
      reportedAt: Date,
      answer: { type: String, enum: ['found', 'not_found'] },
      note: String,
      answeredAt: Date,
    }, { _id: false }),
    default: undefined,
  },
  // At most one OPEN ticket per key (unique among tickets that carry one):
  // 'lost_item:<rideId>' while a lost-item report is open. Cleared when the
  // ticket is resolved or closed, so a new report can be made; a closed
  // ticket the rider re-opens by replying does not get it back.
  openKey: { type: String, default: undefined },
  // A ticket the system opened for staff (lib/dispatch openReviewTicket:
  // RideCheck, chat reports, refund problems…). It names the ride's rider in
  // userId so the admin can link to them, but the rider never sees it — nor
  // does the driver (lib/support-ticket-view OWN_TICKET). Older staff tickets
  // without the flag are recognised by their category 'ride_review'.
  staffOnly: { type: Boolean, default: undefined },
}, { timestamps: true })
TicketSchema.index({ status: 1 })
TicketSchema.index({ openKey: 1 }, { unique: true, partialFilterExpression: { openKey: { $type: 'string' } } })
// A ride's lost-item ticket (the rider's / driver's view of it).
TicketSchema.index({ rideId: 1, category: 1 }, { partialFilterExpression: { category: 'lost_item' } })
// Mongoose 9: sync pre hook (no `next`).
TicketSchema.pre('save', function () {
  const doc: any = this
  if (doc.openKey && (doc.status === 'resolved' || doc.status === 'closed')) doc.openKey = undefined
})
// Dev only: rebuild on hot reload so field additions apply without a server
// restart (same as models/Ride.ts).
if (process.env.NODE_ENV !== 'production' && mongoose.models.SupportTicket) mongoose.deleteModel('SupportTicket')
export default mongoose.models.SupportTicket || mongoose.model('SupportTicket', TicketSchema)
