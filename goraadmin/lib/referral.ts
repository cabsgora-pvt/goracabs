// ─────────────────────────────────────────────────────────────────────────────
// Rider Refer & Earn (Admin → User App → Referral: enabled + rewardAmount).
//
//   • A new rider may give a friend's code when completing their profile
//     (POST /auth/user/register referralCode). It links only before their
//     first completed ride, never to themselves, and only once.
//   • When that rider completes their FIRST ride (lib/settlement), both get
//     rewardAmount in their Gora wallet — once, and only while the switch is
//     on and the amount is above 0. Switched off = nothing is paid and the
//     rider app hides Refer & Earn.
// ─────────────────────────────────────────────────────────────────────────────
import User from '@/models/User'
import Ride from '@/models/Ride'
import AppConfig from '@/models/AppConfig'
import WalletTransaction from '@/models/WalletTransaction'

export async function referralConfig(): Promise<{ enabled: boolean; rewardAmount: number }> {
  const cfg: any = await AppConfig.findOne({ app: 'user' }).select('referral').lean().catch(() => null)
  const r = cfg?.referral || {}
  const amount = Math.max(0, Math.round(Number(r.rewardAmount) || 0))
  return { enabled: r.enabled === true && amount > 0, rewardAmount: amount }
}

/** Links `userId` to the owner of `code`. True when linked now. */
/** Would linkReferral link this code (same checks, nothing written)? */
export async function referralWouldLink(userId: any, code: unknown): Promise<boolean> {
  const c = String(code ?? '').trim().toUpperCase()
  if (!/^[A-Z0-9]{4,16}$/.test(c)) return false
  const owner: any = await User.findOne({ referralCode: c }).select('_id').lean()
  if (!owner || String(owner._id) === String(userId)) return false
  const me: any = await User.findById(userId).select('referredBy').lean()
  if (!me || me.referredBy) return false
  return (await Ride.countDocuments({ riderId: userId, status: 'completed' })) === 0
}

export async function linkReferral(userId: any, code: unknown): Promise<boolean> {
  const c = String(code ?? '').trim().toUpperCase()
  if (!/^[A-Z0-9]{4,16}$/.test(c)) return false
  const owner: any = await User.findOne({ referralCode: c }).select('_id').lean()
  if (!owner || String(owner._id) === String(userId)) return false
  if ((await Ride.countDocuments({ riderId: userId, status: 'completed' })) > 0) return false
  const r = await User.updateOne(
    { _id: userId, $or: [{ referredBy: null }, { referredBy: { $exists: false } }] },
    { $set: { referredBy: owner._id } },
  )
  return r.modifiedCount === 1
}

async function credit(userId: any, amount: number, note: string, ref: string): Promise<void> {
  if (await WalletTransaction.findOne({ ref }).lean()) return
  const u: any = await User.findByIdAndUpdate(userId, { $inc: { walletBalance: amount } }, { returnDocument: 'after' }).lean()
  if (!u) return
  await WalletTransaction.create({ userId, type: 'credit', amount, balanceAfter: u.walletBalance, note, source: 'referral', ref })
}

/**
 * Called after a rider's ride completes. Pays both sides once — the claim on
 * referralRewardedAt is atomic, so two completions racing pay only once.
 */
export async function rewardReferralAfterRide(riderId: any): Promise<boolean> {
  if (!riderId) return false
  const cfg = await referralConfig()
  if (!cfg.enabled) return false
  // C8: no referral payouts to or from reviewer demo accounts.
  const u: any = await User.findOneAndUpdate(
    { _id: riderId, referredBy: { $ne: null }, referralRewardedAt: null, isDemo: { $ne: true } },
    { $set: { referralRewardedAt: new Date() } },
    { returnDocument: 'after' },
  ).lean()
  if (!u) return false
  const amount = cfg.rewardAmount
  if (await User.exists({ _id: u.referredBy, isDemo: true })) return false
  await credit(u._id, amount, 'Referral reward: welcome to Gora', `referral:new:${u._id}`)
  await credit(u.referredBy, amount, `Referral reward: ${u.name || 'your friend'} took their first ride`, `referral:by:${u._id}`)
  await User.updateOne({ _id: u.referredBy }, { $inc: { referredCount: 1, referralEarnings: amount } })
  return true
}
