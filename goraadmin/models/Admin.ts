import mongoose, { Schema } from 'mongoose'
const AdminSchema = new Schema({
  name: { type: String, required: true },
  email: { type: String, required: true, unique: true },
  password: { type: String, required: true },
  role: { type: String, default: 'admin' },
  // Bumped on logout / log out everywhere: tokens carry it as `tv`.
  tokenVersion: { type: Number, default: 0 },
  // Re-auth ("sudo") window opened by a correct X-Admin-Password, bound to the
  // session token that sent it (sha256 of the token). lib/admin-password.
  sudoUntil: Date,
  sudoTokenHash: String,
  // Two-step login (lib/totp, lib/admin-2fa). Never selected unless asked for
  // with '+totp', so no admin listing can send it out. secret / pending are
  // AES-GCM sealed; recovery holds sha256 hashes of one-time codes; lastStep is
  // the newest code step used (a code works once).
  totp: {
    type: new Schema({
      enabled: Boolean, secret: String, pending: String, pendingAt: Date,
      lastStep: Number, recovery: [String], enabledAt: Date,
    }, { _id: false }),
    select: false,
    default: undefined,
  },
}, { timestamps: true })
export default mongoose.models.Admin || mongoose.model('Admin', AdminSchema)
