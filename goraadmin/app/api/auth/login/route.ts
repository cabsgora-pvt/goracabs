export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Admin from '@/models/Admin'
import bcrypt from 'bcryptjs'
import { signAdminToken, ADMIN_TOKEN_TTL_SECONDS } from '@/lib/auth'
import { rateLimitAsync, limitHit, limitPeek, limitReset } from '@/lib/rate-limit'
import { auditAdmin } from '@/lib/admin-audit'
import { DUMMY_PASSWORD_HASH, loginFailKey } from '@/lib/login-guard'
import { checkAdminSecondFactor } from '@/lib/admin-2fa'

// Lockout per email + caller IP: after MAX_FAILS wrong passwords inside the
// 15-minute window that address is locked for the rest of it from that IP
// (someone guessing elsewhere cannot lock the owner out; every IP is also held
// to 10 tries a minute). Counted in Mongo (lib/rate-limit), so a restart does
// not reset it.
const MAX_FAILS = 5
const FAIL_WINDOW = 15 * 60_000

export async function POST(req: NextRequest) {
  try {
    // Password guessing: 10 tries a minute per IP.
    if (!(await rateLimitAsync(req, 'admin-login', 10, 60_000))) {
      return NextResponse.json({ error: 'Too many attempts. Wait a minute and try again.' }, { status: 429 })
    }
    let body: any
    try { body = await req.json() } catch { return NextResponse.json({ error: 'Invalid request' }, { status: 400 }) }
    const { email, password, code } = body || {}
    if (!email || !password || typeof email !== 'string' || typeof password !== 'string') {
      return NextResponse.json({ error: 'Email and password required' }, { status: 400 })
    }
    const e = email.toLowerCase().trim()
    const failKey = loginFailKey('admin-login-fail', e, req)
    if ((await limitPeek(failKey, FAIL_WINDOW)) >= MAX_FAILS) {
      return NextResponse.json({ error: 'Too many failed attempts for this account. Try again in 15 minutes.' }, { status: 429 })
    }
    await connectDB()
    const admin = await Admin.findOne({ email: e }).select('+totp')
    // An unknown email is checked against a dummy hash: same time as a wrong
    // password, so the response time does not tell which emails exist.
    const valid = await bcrypt.compare(password, admin?.password || DUMMY_PASSWORD_HASH)
    if (!admin || !valid) {
      await limitHit(failKey, MAX_FAILS, FAIL_WINDOW)
      return NextResponse.json({ error: 'Invalid credentials' }, { status: 401 })
    }
    // Two-step login (lib/admin-2fa), when this admin turned it on: the right
    // password alone answers 401 needsTotp; a wrong code counts as a failed
    // attempt like a wrong password (same lockout).
    // One audit row per request (lib/admin-audit): how the second step was
    // passed goes into the admin.login row's summary.
    let twoStep = ''
    if ((admin as any).totp?.enabled) {
      if (!code) {
        return NextResponse.json({ error: 'Enter the 6-digit code from your authenticator app', needsTotp: true }, { status: 401 })
      }
      const second = await checkAdminSecondFactor(String(admin._id), code)
      if (!second.ok) {
        await limitHit(failKey, MAX_FAILS, FAIL_WINDOW)
        if (second.reason === 'unreadable') console.error('[auth/login] 2FA secret unreadable for an admin — server key changed? Reset with scripts/admin-2fa-reset.js')
        return NextResponse.json({ error: 'Wrong or already used code', needsTotp: true }, { status: 401 })
      }
      twoStep = second.via === 'recovery' ? 'two-step: recovery code used' : 'two-step: app code'
    }
    await limitReset(failKey, FAIL_WINDOW)

    // Typed 'admin' + tv (tokenVersion): logout bumps the version, which
    // revokes this token everywhere. The token travels only in the HttpOnly
    // cookie — never in the JSON body, where page script could read it.
    const token = signAdminToken(admin)
    const res = NextResponse.json({
      success: true,
      admin: { id: admin._id, name: admin.name, email: admin.email, role: admin.role },
    })
    res.cookies.set('admin_token', token, {
      httpOnly: true,
      secure: process.env.NODE_ENV === 'production',
      sameSite: 'strict',
      path: '/',
      maxAge: ADMIN_TOKEN_TTL_SECONDS,
    })
    await auditAdmin(req, { id: String(admin._id), email: admin.email }, 'admin.login', twoStep ? { summary: twoStep } : {})
    return res
  } catch (error: any) {
    console.error('[auth/login]', error)
    return NextResponse.json({ error: 'Server error' }, { status: 500 })
  }
}
