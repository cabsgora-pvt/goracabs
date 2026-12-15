import Admin from '@/models/Admin'
import { openSecret, matchTotp, looksLikeRecovery, hashRecovery } from '@/lib/totp'

// The second step of an admin login (and of turning 2FA off): a 6-digit code
// from the authenticator app, or one of the recovery codes. Both are spent
// atomically: a code's 30-second step only if it is newer than the last one
// used (so a seen code cannot be replayed), a recovery code by $pull.

export type SecondFactor =
  | { ok: true; via: 'totp' | 'recovery' }
  | { ok: false; reason: 'bad_code' | 'unreadable' }

export async function checkAdminSecondFactor(adminId: string, code: unknown): Promise<SecondFactor> {
  const c = typeof code === 'string' ? code.trim() : ''
  const a: any = await Admin.findById(adminId).select('+totp').lean()
  if (!a?.totp?.enabled || !c) return { ok: false, reason: 'bad_code' }

  if (looksLikeRecovery(c)) {
    const h = hashRecovery(c)
    const r = await Admin.updateOne({ _id: adminId, 'totp.enabled': true, 'totp.recovery': h }, { $pull: { 'totp.recovery': h } })
    return r.modifiedCount ? { ok: true, via: 'recovery' } : { ok: false, reason: 'bad_code' }
  }

  const secret = openSecret(a.totp.secret)
  if (!secret) return { ok: false, reason: 'unreadable' }
  const step = matchTotp(secret, c)
  if (step === null) return { ok: false, reason: 'bad_code' }
  const r = await Admin.updateOne(
    { _id: adminId, 'totp.enabled': true, $or: [{ 'totp.lastStep': null }, { 'totp.lastStep': { $lt: step } }] },
    { $set: { 'totp.lastStep': step } },
  )
  return r.modifiedCount ? { ok: true, via: 'totp' } : { ok: false, reason: 'bad_code' }
}

/** Is two-step login on for this admin? */
export async function adminHas2fa(adminId: string): Promise<boolean> {
  const a: any = await Admin.findById(adminId).select('+totp').lean()
  return a?.totp?.enabled === true
}
