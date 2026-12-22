import Driver from '@/models/Driver'
import User from '@/models/User'
import Ride from '@/models/Ride'
import Upload from '@/models/Upload'
import FaceVerification from '@/models/FaceVerification'
import SOSContact from '@/models/SOSContact'
import SOSAlert from '@/models/SOSAlert'
import Withdrawal from '@/models/Withdrawal'
import SupportTicket from '@/models/SupportTicket'
import SupportChat from '@/models/SupportChat'
import AccountRequest from '@/models/AccountRequest'
import Transaction from '@/models/Transaction'
import WalletTransaction from '@/models/WalletTransaction'
import crypto from 'crypto'
import { deleteStoredFiles } from '@/lib/private-files'
import { invalidateAccountCache } from '@/lib/auth'

// ─────────────────────────────────────────────────────────────────────────────
// Soft delete for a rider or driver account. Used by the account-request
// approval (person asked to close their account) and by the admin DELETE
// buttons — there is no hard delete any more, so ride and transaction history
// (needed for accounts, refunds and disputes) always keeps its owner record.
//
// What it does:
//   • status 'deleted', deletedAt now, name -> 'Deleted user/driver', email ''
//   • phone -> 'deleted_<ts>_<hash>_<last4>' so the number can sign up again
//     later; the full number is not kept (sha256 prefix + last 4 for support)
//   • tokenVersion bumped: every open session of the account is revoked
//   • the person's KYC files are removed from disk: document images, face
//     reference photo, face-check photos (drivers), ID photo (riders), and any
//     private upload they own (models/Upload)
//   • PII blanked: documents, bankDetails, bankAccounts, faceSignature +
//     faceReferencePhotoUrl, profilePicUrl, upiId + UPI / payment QR, vehicle
//     plates and vehicle document numbers (+ their images), last location and
//     zone-follow points, gender (drivers); idNumber, idPhotoUrl, saved places,
//     profile picture, gender, city (riders); email, fcmToken (both). The
//     person's own SOS / emergency contacts are deleted.
//   • Records kept for tax / disputes (rides, invoices, withdrawals, support
//     tickets, SOS alerts, account requests) keep their row but the person's
//     phone on them is masked to its last 4 digits (maskedPhone).
//   • Kept: id, ride/rating counters, money history.
//   • drivers go offline.
//
// Refuses (409) while the person has a ride in progress, and — when
// requireZeroBalance is set (admin delete) — while the wallet is not zero, so
// money is never stranded on an account nobody can sign in to.
// forfeitBalance (C5, only after the person ticked "I understand my balance of
// ₹X will be lost"): the wallet must still hold exactly that amount; it is set
// to 0 in the same write and a 'forfeit_on_deletion' ledger row records it.
// ─────────────────────────────────────────────────────────────────────────────

export type DeleteResult = { ok: true } | { ok: false; status: number; error: string }

const DRIVER_BUSY = ['accepted', 'arrived', 'ongoing']
const RIDER_BUSY = ['pending', 'accepted', 'arrived', 'ongoing']

export async function softDeleteAccount(
  kind: 'rider' | 'driver',
  id: string,
  opts: { requireZeroBalance?: boolean; forfeitBalance?: number; note?: string } = {},
): Promise<DeleteResult> {
  const Model: any = kind === 'driver' ? Driver : User
  const doc: any = await Model.findById(id).select('phone status walletBalance documents faceReferencePhotoUrl idPhotoUrl profilePic profilePicUrl upiQrUrl paymentQrUrl vehicles').lean()
  if (!doc) return { ok: false, status: 404, error: 'Account no longer exists' }
  if (doc.status === 'deleted') return { ok: false, status: 409, error: 'Account is already deleted' }

  const busy = kind === 'driver'
    ? await Ride.exists({ driverId: doc._id, status: { $in: DRIVER_BUSY } })
    : await Ride.exists({ riderId: doc._id, status: { $in: RIDER_BUSY } })
  if (busy) {
    return { ok: false, status: 409, error: `${kind === 'driver' ? 'Driver' : 'Rider'} has a ride in progress — try after it ends` }
  }

  const bal = Number(doc.walletBalance || 0)
  const forfeit = Number(opts.forfeitBalance || 0)
  if (forfeit > 0) {
    if (Math.abs(bal - forfeit) >= 0.005) return { ok: false, status: 409, error: 'Wallet balance changed — reload and try again' }
  } else if (opts.requireZeroBalance && Math.abs(bal) >= 0.01) {
    return { ok: false, status: 409, error: `Wallet balance is ₹${bal.toFixed(2)} — settle it to ₹0 before deleting this account` }
  }

  const set: Record<string, any> = {
    status: 'deleted',
    deletedAt: new Date(),
    name: kind === 'driver' ? 'Deleted driver' : 'Deleted user',
    phone: deletedPhone(doc.phone),
    email: '',
    fcmToken: '',
  }
  // The linked Google account goes too, so "Continue with Google" cannot reach
  // the deleted account and the same Google account can sign up again.
  const unset: Record<string, ''> = { googleSub: '', googleEmail: '', googleLinkedAt: '' }
  if (kind === 'driver') {
    Object.assign(set, {
      isOnline: false, documents: [], bankAccounts: [], upiId: '', upiQrUrl: '', paymentQrUrl: '',
      // Plates and vehicle document numbers go; the vehicle's type / model stay.
      ...(Array.isArray(doc.vehicles) ? { vehicles: doc.vehicles.map((v: any) => ({ ...v, registrationNumber: '', documents: undefined })) } : {}),
    })
    Object.assign(unset, {
      bankDetails: '', faceSignature: '', faceReferencePhotoUrl: '', profilePicUrl: '', gender: '',
      vehicleNumber: '', vehicleRegistrationNumber: '', vehicleClaimAttempts: '',
      currentLat: '', currentLng: '', currentHeading: '', locationUpdatedAt: '',
      zoneAutoCandidate: '', zoneDwell: '', zoneSwitchAsk: '', zoneSwitchDeclined: '',
      // R2: renewed document copies waiting for an admin (their image files
      // are this account's private uploads, removed below).
      docRenewals: '',
    })
  } else {
    Object.assign(set, { savedPlaces: { home: null, work: null } })
    Object.assign(unset, { idNumber: '', idPhotoUrl: '', profilePic: '', profilePicUrl: '', gender: '', city: '' })
  }
  if (forfeit > 0) set.walletBalance = 0

  // Guard the write on what we checked, so a concurrent wallet credit or a
  // second delete cannot slip between the checks and the update.
  const filter: any = { _id: doc._id, status: { $ne: 'deleted' }, phone: doc.phone }
  if (forfeit > 0) {
    filter.walletBalance = doc.walletBalance
  } else if (opts.requireZeroBalance) {
    filter.$or = [{ walletBalance: { $exists: false } }, { walletBalance: null }, { walletBalance: { $gt: -0.01, $lt: 0.01 } }]
  }
  const r = await Model.updateOne(filter, { $set: set, $unset: unset, $inc: { tokenVersion: 1 } }, { strict: false })
  if (!r.matchedCount) return { ok: false, status: 409, error: 'Account changed while deleting — reload and try again' }
  invalidateAccountCache(kind, String(doc._id))
  if (forfeit > 0) {
    // The ONLY money effect of a deletion, and only with the person's ack.
    const note = (opts.note || 'Wallet balance given up on account deletion (the person agreed)').slice(0, 300)
    const row = kind === 'driver'
      ? Transaction.create({ driverId: doc._id, type: 'forfeit_on_deletion', amount: -forfeit, description: note, paymentMode: 'wallet', balanceAfter: 0, ref: `forfeit:${doc._id}` })
      : WalletTransaction.create({ userId: doc._id, type: 'debit', amount: forfeit, balanceAfter: 0, note, source: 'forfeit_on_deletion', ref: `forfeit:${doc._id}` })
    await row.catch((e: any) => console.error('[account-delete] forfeit ledger row failed', doc._id, e?.message))
  }
  await removeKycFiles(kind, doc).catch(() => {})
  await scrubLinkedRecords(kind, doc).catch((e: any) => console.error('[account-delete] linked scrub failed', e?.message))
  return { ok: true }
}

/** '******1234': a phone kept on a tax / dispute record after its owner left. */
export function maskedPhone(phone: any): string {
  const d = String(phone || '').replace(/\D/g, '')
  return d ? `******${d.slice(-4)}` : ''
}

/** The deleted person's phone on the records that must stay (rides and their
 *  invoices, withdrawals, tickets, SOS alerts, requests) is masked; their own
 *  SOS / emergency contacts are deleted. Historical rides are never removed. */
async function scrubLinkedRecords(kind: 'rider' | 'driver', doc: any) {
  const phone = String(doc.phone || '')
  const m = maskedPhone(phone)
  const id = doc._id
  await SOSContact.deleteMany({ ownerId: String(id) })
  if (kind === 'driver') {
    await Ride.updateMany({ driverId: id }, { $set: { driverPhone: m } })
    await Withdrawal.updateMany({ driverId: id }, { $set: { driverPhone: m } })
    await SupportTicket.updateMany({ driverId: id }, { $set: { driverPhone: m } })
    await SupportChat.updateMany({ driverId: id }, { $set: { driverPhone: m } }).catch(() => {})
  } else {
    await Ride.updateMany({ riderId: id }, { $set: { riderPhone: m } })
    if (phone) await Ride.updateMany({ riderId: id, senderPhone: phone }, { $set: { senderPhone: m } })
  }
  if (phone) await SOSAlert.updateMany({ phone, triggeredBy: kind === 'driver' ? 'driver' : 'user' }, { $set: { phone: m } })
  await AccountRequest.updateMany({ userId: id }, { $set: { phone: m, name: kind === 'driver' ? 'Deleted driver' : 'Deleted user' } })
}

/** deleted_<ts>_<sha256(phone) 10 hex>_<last 4>: unique, frees the number, keeps
 *  no full phone. */
export function deletedPhone(phone: any): string {
  const p = String(phone || '')
  const h = crypto.createHash('sha256').update(p).digest('hex').slice(0, 10)
  return `deleted_${Date.now()}_${h}_${p.replace(/\D/g, '').slice(-4)}`
}

/** Best effort: the stored KYC images of a deleted account. Ride history files
 *  (delivery proofs) are kept — they belong to the ride record. */
async function removeKycFiles(kind: 'rider' | 'driver', doc: any) {
  const urls: string[] = []
  if (kind === 'driver') {
    for (const d of doc.documents || []) urls.push(d?.fileUrl, d?.frontUrl, d?.backUrl)
    urls.push(doc.faceReferencePhotoUrl)
    const fv: any[] = await FaceVerification.find({ driverId: doc._id }).select('photoUrl').lean().catch(() => [])
    for (const f of fv) urls.push(f?.photoUrl)
    urls.push(doc.profilePicUrl, doc.upiQrUrl, doc.paymentQrUrl)
    // Vehicle document images — unless a co-driver's shared copy still uses them.
    for (const v of doc.vehicles || []) {
      for (const d of Array.isArray(v?.documents) ? v.documents : []) {
        for (const u of [d?.frontUrl, d?.backUrl]) {
          if (u && !(await Driver.exists({ _id: { $ne: doc._id }, 'vehicles.documents.frontUrl': u }))
            && !(await Driver.exists({ _id: { $ne: doc._id }, 'vehicles.documents.backUrl': u }))) urls.push(u)
        }
      }
    }
  } else {
    urls.push(doc.idPhotoUrl, doc.profilePic, doc.profilePicUrl)
  }
  const priv: any[] = await Upload.find({ ownerType: kind, ownerId: String(doc._id), private: true, purpose: { $ne: 'delivery_proof' } }).select('name').lean()
  for (const u of priv) urls.push('/api/files/' + u.name)
  await deleteStoredFiles(urls.filter(Boolean))
  if (priv.length) await Upload.deleteMany({ _id: { $in: priv.map(u => u._id) } })
}
