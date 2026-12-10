import { holdOf, holdMessage } from '@/lib/account-hold'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import { requireRider, refreshAfterOf } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { ensureRidePin } from '@/lib/ride-otp'

export async function OPTIONS() { return corsOptions() }

export async function GET(req: NextRequest) {
  try {
    // Rider tokens only (it used to accept any signed token, admin included).
    const payload = requireRider(req) as any
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    await connectDB()
    const user = await User.findById(payload.id).lean()
    if (!user) return withCors({ error: 'User not found' }, 404)
    // A deleted account is signed out on its next call.
    if ((user as any).status === 'deleted') return withCors({ error: 'Unauthorized', accountDeleted: true, code: 'ACCOUNT_DELETED' }, 401)
    // A revoked session (blocked / logged out everywhere) signs in again.
    const tv = Number((user as any).tokenVersion || 0)
    if ((payload.tv ?? 0) !== tv) return withCors({ error: 'Your session has ended. Please sign in again.', code: 'SESSION_REVOKED' }, 401)
    delete (user as any).walletRechargeRefs
    delete (user as any).tokenVersion
    // The rider's permanent ride PIN — the start OTP of every ride they book —
    // so the app can show "Your ride PIN" before a ride exists. Made now if
    // this account has none yet.
    ;(user as any).ridePin = (await ensureRidePin((user as any)._id).catch(() => null)) || undefined
    const hold = holdOf(user)
    ;(user as any).hold = hold.held ? { kind: hold.kind, reason: hold.reason, message: holdMessage(hold) } : null

    // refreshAfter: when the app should call POST /api/auth/refresh.
    return withCors({ user, refreshAfter: refreshAfterOf(payload) })
  } catch (err) {
    console.error('[api/auth/user/profile]', err)
    return withCors({ error: 'Failed to fetch profile' }, 500)
  }
}
