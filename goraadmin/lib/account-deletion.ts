import { connectDB } from '@/lib/mongodb'
import AccountRequest from '@/models/AccountRequest'
import Driver from '@/models/Driver'
import User from '@/models/User'
import Ride from '@/models/Ride'
import { softDeleteAccount } from '@/lib/account-delete'
import { deletionDays } from '@/lib/legal'
import { getSettingsAsync } from '@/lib/settings'

// ─────────────────────────────────────────────────────────────────────────────
// Account deletion requests (contract C5) — shared by the rider / driver app
// routes (/api/auth/{user,driver}/account-request), the public web page
// (/delete-account → /api/public/delete-account) and the admin.
//
//   GET info   deletion: { processInDays, walletBalance, needsWalletAck,
//              blockedReason: null | 'ACTIVE_RIDE' | 'DRIVER_DUES', duesAmount?,
//              declineReason }
//   create     walletAck: balance > 0 needs walletAck === true from apps that
//              send the field (400 WALLET_ACK_REQUIRED); an older app sends no
//              walletAck and keeps the old behaviour (recorded, admin decides).
//   process    sweepDueDeletions (cron/dispatch): a request pending ≥ autoDays
//              that carries walletAck (new apps / web; older apps' requests
//              stay with the admin) is approved when there is no active ride,
//              a driver owes nothing, and a positive balance was acknowledged — that balance is then
//              forfeited with a 'forfeit_on_deletion' ledger row (the ONLY
//              money effect) — never more than the balance the person saw
//              when agreeing (walletAckBalance; more → WALLET_CHANGED, the
//              admin settles it). An admin may approve earlier (same rules); a
//              decline needs a reason, which the person sees.
// ─────────────────────────────────────────────────────────────────────────────

export type PersonKind = 'rider' | 'driver'
const DRIVER_BUSY = ['accepted', 'arrived', 'ongoing']
const RIDER_BUSY = ['pending', 'accepted', 'arrived', 'ongoing']
/** A request the sweep could not process yet is looked at again after this. */
export const AUTO_RECHECK_MS = 10 * 60_000

const money = (n: any) => Math.round((Number(n) || 0) * 100) / 100

async function activeRide(kind: PersonKind, id: any): Promise<boolean> {
  return !!(kind === 'driver'
    ? await Ride.exists({ driverId: id, status: { $in: DRIVER_BUSY } })
    : await Ride.exists({ riderId: id, status: { $in: RIDER_BUSY } }))
}

async function account(kind: PersonKind, id: any): Promise<any> {
  const Model: any = kind === 'driver' ? Driver : User
  return Model.findById(id).select('name phone status walletBalance isDemo').lean()
}

export async function deletionInfo(kind: PersonKind, id: any, settings?: any) {
  await connectDB()
  const s = settings ?? await getSettingsAsync().catch(() => ({}))
  const acct: any = await account(kind, id)
  const walletBalance = money(acct?.walletBalance)
  let blockedReason: null | 'ACTIVE_RIDE' | 'DRIVER_DUES' = null
  if (acct && await activeRide(kind, acct._id)) blockedReason = 'ACTIVE_RIDE'
  else if (kind === 'driver' && walletBalance < 0) blockedReason = 'DRIVER_DUES'
  const last: any = await AccountRequest.findOne({ userType: kind, userId: id, kind: 'delete' }).sort({ createdAt: -1 }).select('status adminNote').lean()
  return {
    processInDays: deletionDays(s),
    walletBalance,
    needsWalletAck: walletBalance > 0,
    blockedReason,
    ...(blockedReason === 'DRIVER_DUES' ? { duesAmount: money(-walletBalance) } : {}),
    declineReason: last?.status === 'rejected' ? (last.adminNote || '') : null,
  }
}

export type CreateResult = { status: number; body: any }

/** Records a delete request. walletAck: true / false from apps that know the
 *  field, undefined from older apps. */
export async function createDeletionRequest(kind: PersonKind, id: any, input: { reason: string; note?: string; walletAck?: unknown; source?: 'app' | 'web' }, publicRequest: (r: any) => any): Promise<CreateResult> {
  await connectDB()
  const acct: any = await account(kind, id)
  if (!acct || acct.status === 'deleted') return { status: 404, body: { error: kind === 'driver' ? 'Driver not found' : 'Account not found' } }
  const reason = String(input.reason || '').trim().slice(0, 120)
  if (!reason) return { status: 400, body: { error: 'Please choose a reason' } }
  const existing = await AccountRequest.findOne({ userType: kind, userId: id, kind: 'delete', status: 'pending' }).lean()
  if (existing) return { status: 200, body: { success: true, request: publicRequest(existing), already: true } }
  const bal = money(acct.walletBalance)
  const sent = input.walletAck !== undefined && input.walletAck !== null
  if (sent && bal > 0 && input.walletAck !== true) {
    return { status: 400, body: { error: `Your wallet balance of ₹${bal} will be lost. Tick the box to confirm.`, code: 'WALLET_ACK_REQUIRED', walletBalance: bal } }
  }
  const r = await AccountRequest.create({
    userType: kind, userId: id, name: acct.name || '', phone: acct.phone || '', kind: 'delete',
    reason, note: String(input.note || '').trim().slice(0, 500),
    ...(sent ? { walletAck: input.walletAck === true } : {}),
    // The amount the person saw when agreeing to lose it (C5): the forfeit
    // never goes above it, even if the wallet grows (a refund) meanwhile.
    ...(input.walletAck === true ? { walletAckBalance: Math.max(0, bal) } : {}),
    ...(input.source === 'web' ? { source: 'web' } : {}),
  })
  return { status: 201, body: { success: true, request: publicRequest(r.toObject()) } }
}

export type ApproveResult = { ok: true; forfeited: number } | { ok: false; status: number; error: string; code?: string }

/** Approves one pending delete request (admin, or the sweep with auto). */
export async function approveDeletionRequest(r: any, by: string, opts: { auto?: boolean; note?: string } = {}): Promise<ApproveResult> {
  const kind: PersonKind = r.userType === 'driver' ? 'driver' : 'rider'
  const acct: any = await account(kind, r.userId)
  if (!acct) return { ok: false, status: 404, error: 'Account no longer exists' }
  if (await activeRide(kind, acct._id)) return { ok: false, status: 409, error: `${kind === 'driver' ? 'Driver' : 'Rider'} has a ride in progress — try after it ends`, code: 'ACTIVE_RIDE' }
  const bal = money(acct.walletBalance)
  if (kind === 'driver' && bal < 0) return { ok: false, status: 409, error: `Driver owes ₹${money(-bal)} — the dues must be cleared first`, code: 'DRIVER_DUES' }
  let forfeit = 0
  if (bal > 0) {
    if (r.walletAck !== true) return { ok: false, status: 409, error: `Wallet balance is ₹${bal.toFixed(2)} and the person did not agree to give it up — settle it to ₹0 first`, code: 'WALLET_NOT_ACKED' }
    const agreed = money(r.walletAckBalance)
    if (bal > agreed + 0.005) return { ok: false, status: 409, error: `Wallet balance is now ₹${bal.toFixed(2)}, more than the ₹${agreed.toFixed(2)} the person agreed to give up — settle the difference or ask them to confirm again`, code: 'WALLET_CHANGED' }
    forfeit = bal
  }
  const del = await softDeleteAccount(kind, String(r.userId), forfeit > 0
    ? { forfeitBalance: forfeit, note: `Wallet balance ₹${forfeit} given up on account deletion (request ${r._id}; the person agreed in the ${r.source === 'web' ? 'web form' : 'app'})` }
    : { requireZeroBalance: true })
  if (!del.ok) return { ok: false, status: del.status, error: del.error }
  await AccountRequest.updateOne({ _id: r._id, status: 'pending' }, {
    $set: {
      status: 'approved', handledAt: new Date(), handledBy: by, adminNote: String(opts.note || '').slice(0, 500),
      ...(forfeit > 0 ? { forfeited: forfeit } : {}), ...(opts.auto ? { autoApproved: true } : {}),
    },
  })
  return { ok: true, forfeited: forfeit }
}

/** Cron step: approves delete requests pending ≥ autoDays that pass the rules.
 *  A request that cannot run yet is noted (autoBlockedReason) and looked at
 *  again after AUTO_RECHECK_MS. Returns how many were approved. */
export async function sweepDueDeletions(limit = 20, now = new Date(), opts: { ids?: string[] } = {}): Promise<number> {
  await connectDB()
  const s = await getSettingsAsync().catch(() => ({}))
  const due = new Date(now.getTime() - deletionDays(s) * 864e5)
  // opts.ids: only these requests (an admin running the step by hand).
  const only = (opts.ids || []).filter(id => /^[a-f0-9]{24}$/i.test(id))
  const rows: any[] = await AccountRequest.find({
    ...(opts.ids ? { _id: { $in: only } } : {}),
    kind: 'delete', status: 'pending', createdAt: { $lte: due },
    // Only requests from apps / the web page that know the C5 flow (they
    // send walletAck). Requests from older apps — and every request made
    // before this release — stay with the admin, as before (C5 "old apps").
    walletAck: { $in: [true, false] },
    $or: [{ autoCheckedAt: null }, { autoCheckedAt: { $lte: new Date(now.getTime() - AUTO_RECHECK_MS) } }],
  }).sort({ autoCheckedAt: 1, createdAt: 1 }).limit(limit).lean()
  let approved = 0
  for (const r of rows) {
    // Claim it so two sweeps never process the same request at once.
    const claim = await AccountRequest.updateOne({ _id: r._id, status: 'pending', autoCheckedAt: r.autoCheckedAt ?? null }, { $set: { autoCheckedAt: now } })
    if (!claim.modifiedCount) continue
    const out = await approveDeletionRequest(r, 'auto', { auto: true }).catch((e: any) => ({ ok: false, status: 500, error: e?.message || 'failed' } as ApproveResult))
    if (out.ok) approved++
    else await AccountRequest.updateOne({ _id: r._id, status: 'pending' }, { $set: { autoBlockedReason: ('code' in out && out.code) || out.error } })
  }
  return approved
}
