export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Admin from '@/models/Admin'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdmin } from '@/lib/auth'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { checkAdminSecondFactor } from '@/lib/admin-2fa'
import { newTotpSecret, sealSecret, openSecret, matchTotp, otpauthUri, newRecoveryCodes } from '@/lib/totp'

// The signed-in admin's own two-step login (lib/totp, lib/admin-2fa).
//   GET                              → { enabled, recoveryLeft, pending }
//   POST { action: 'begin' }         → { secret, uri } — a new secret to add to
//                                      an authenticator app (password needed)
//   POST { action: 'confirm', code } → { enabled: true, recoveryCodes } — the
//                                      app's code proves it was added; the 10
//                                      recovery codes are shown ONCE
//   POST { action: 'disable', code } → { enabled: false } — needs the password
//                                      AND a current code / recovery code
// A pending secret is good for 15 minutes. Codes are never logged.
const PENDING_MS = 15 * 60_000

export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  const me: any = await requireAdmin(req)
  await connectDB()
  const a: any = await Admin.findById(me.id).select('+totp').lean()
  if (!a) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
  const t = a.totp || {}
  const pending = !!t.pending && !!t.pendingAt && Date.now() - new Date(t.pendingAt).getTime() < PENDING_MS
  return NextResponse.json({ enabled: t.enabled === true, recoveryLeft: t.enabled ? (t.recovery || []).length : 0, pending: !t.enabled && pending })
}

export async function POST(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  // Every change here needs the admin's password (5-minute sudo window).
  const pwdDenied = await requireAdminPassword(req); if (pwdDenied) return pwdDenied
  const me: any = await requireAdmin(req)
  await connectDB()
  const b = await req.json().catch(() => ({}))
  const action = String(b?.action || '')
  const a: any = await Admin.findById(me.id).select('email +totp').lean()
  if (!a) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
  const t = a.totp || {}

  if (action === 'begin') {
    if (t.enabled) return NextResponse.json({ error: 'Two-step login is already on' }, { status: 409 })
    const secret = newTotpSecret()
    await Admin.updateOne({ _id: a._id }, { $set: { totp: { enabled: false, pending: sealSecret(secret), pendingAt: new Date() } } })
    return NextResponse.json({ secret, uri: otpauthUri(secret, a.email) })
  }

  if (action === 'confirm') {
    if (t.enabled) return NextResponse.json({ error: 'Two-step login is already on' }, { status: 409 })
    const fresh = t.pending && t.pendingAt && Date.now() - new Date(t.pendingAt).getTime() < PENDING_MS
    const secret = fresh ? openSecret(t.pending) : null
    if (!secret) return NextResponse.json({ error: 'Start again: the setup key expired', code: 'PENDING_EXPIRED' }, { status: 409 })
    const step = matchTotp(secret, String(b?.code || ''))
    if (step === null) return NextResponse.json({ error: 'That code is not right. Check the phone\'s time and try the newest code.', code: 'BAD_CODE' }, { status: 400 })
    const { codes, hashes } = newRecoveryCodes()
    // Only the pending secret this admin just proved: a second confirm (or a
    // begin in between) does not match and changes nothing.
    const r = await Admin.updateOne(
      { _id: a._id, 'totp.enabled': { $ne: true }, 'totp.pending': t.pending },
      { $set: { totp: { enabled: true, secret: sealSecret(secret), lastStep: step, recovery: hashes, enabledAt: new Date() } } },
    )
    if (!r.modifiedCount) return NextResponse.json({ error: 'Start again: the setup changed', code: 'PENDING_EXPIRED' }, { status: 409 })
    await auditAdmin(req, me, 'admin.2fa.enable', { target: String(a._id) })
    return NextResponse.json({ enabled: true, recoveryCodes: codes })
  }

  if (action === 'disable') {
    if (!t.enabled) return NextResponse.json({ enabled: false })
    const second = await checkAdminSecondFactor(String(a._id), b?.code)
    if (!second.ok) return NextResponse.json({ error: 'Enter a current code from the app (or a recovery code)', code: 'BAD_CODE' }, { status: 400 })
    await Admin.updateOne({ _id: a._id }, { $unset: { totp: 1 } })
    await auditAdmin(req, me, 'admin.2fa.disable', { target: String(a._id), summary: `via ${second.via}` })
    return NextResponse.json({ enabled: false })
  }

  return NextResponse.json({ error: 'Unknown action' }, { status: 400 })
}
