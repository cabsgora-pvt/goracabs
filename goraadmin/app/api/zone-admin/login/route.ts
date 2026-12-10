export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import bcrypt from 'bcryptjs'
import { connectDB } from '@/lib/mongodb'
import ZoneAdmin from '@/models/ZoneAdmin'
import ZoneStaff from '@/models/ZoneStaff'
import { rateLimitAsync, limitHit, limitPeek, limitReset } from '@/lib/rate-limit'
import { DUMMY_PASSWORD_HASH, loginFailKey } from '@/lib/login-guard'

// Lockout per account email (zone admin or staff) + caller IP, Mongo-backed so
// a restart does not reset it: MAX_FAILS wrong passwords in FAIL_WINDOW lock
// that address from that IP for the rest of the window (someone guessing from
// elsewhere cannot lock the owner out).
const MAX_FAILS = 5
const FAIL_WINDOW = 15 * 60_000
import { FRANCHISE_OFF_MESSAGE, isFranchiseMode } from '@/lib/franchise'
import { ACCESS_MESSAGE, ZONE_ADMIN_COOKIE, accessState, logZoneActivity, signZoneAdminToken } from '@/lib/zone-admin'

// One sign-in for zone admins and their staff.
export async function POST(req: NextRequest) {
  try {
    // Password guessing: 10 tries a minute per IP.
    if (!(await rateLimitAsync(req, 'zone-admin-login', 10, 60_000))) {
      return NextResponse.json({ error: 'Too many attempts. Wait a minute and try again.' }, { status: 429 })
    }
    if (!(await isFranchiseMode())) return NextResponse.json({ error: FRANCHISE_OFF_MESSAGE, access: 'franchise_off' }, { status: 403 })
    await connectDB()
    const { email, password } = await req.json()
    if (!email || !password) return NextResponse.json({ error: 'Email and password required' }, { status: 400 })
    const e = String(email).toLowerCase().trim()
    const failKey = loginFailKey('zone-login-fail', e, req)
    if ((await limitPeek(failKey, FAIL_WINDOW)) >= MAX_FAILS) {
      return NextResponse.json({ error: 'Too many failed attempts for this account. Try again in 15 minutes.' }, { status: 429 })
    }

    let admin: any = await ZoneAdmin.findOne({ email: e })
    let staff: any = null
    if (admin) {
      if (!(await bcrypt.compare(String(password), admin.password))) admin = null
    } else {
      staff = await ZoneStaff.findOne({ email: e })
      // Unknown email: compared against a dummy hash, so it takes as long as
      // a wrong password (no timing hint about which emails exist).
      if ((await bcrypt.compare(String(password), staff?.password || DUMMY_PASSWORD_HASH)) && staff) {
        if (staff.status !== 'active') return NextResponse.json({ error: 'Your staff login is blocked. Contact your zone admin.' }, { status: 403 })
        admin = await ZoneAdmin.findById(staff.zoneAdminId)
      } else {
        staff = null
      }
    }
    if (!admin) {
      await limitHit(failKey, MAX_FAILS, FAIL_WINDOW)
      return NextResponse.json({ error: 'Invalid credentials' }, { status: 401 })
    }
    await limitReset(failKey, FAIL_WINDOW)

    // Blocked or expired: say why at the door. The grace period still opens,
    // read-only, so they can see what to renew.
    const state = accessState(admin)
    if (state !== 'active' && state !== 'grace') return NextResponse.json({ error: ACCESS_MESSAGE[state], access: state }, { status: 403 })

    const who = staff || admin
    who.lastLoginAt = new Date()
    await who.save()
    await logZoneActivity(admin._id, staff ? { type: 'staff', id: String(staff._id), name: staff.name } : { type: 'zone_admin', id: String(admin._id), name: admin.name }, 'login')

    // tv = the account's tokenVersion: logout / a password reset bumps it,
    // which ends this session everywhere (lib/zone-admin guardZoneAdmin).
    const token = signZoneAdminToken(String(admin._id), staff ? { staffId: String(staff._id), tv: staff.tokenVersion } : { tv: admin.tokenVersion })
    const res = NextResponse.json({ success: true, zoneAdmin: { id: admin._id, name: who.name, email: who.email, staff: !!staff } })
    res.cookies.set(ZONE_ADMIN_COOKIE, token, {
      httpOnly: true, secure: process.env.NODE_ENV === 'production', sameSite: 'lax', path: '/', maxAge: 7 * 24 * 3600,
    })
    return res
  } catch (e: any) {
    console.error('[zone-admin/login]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
