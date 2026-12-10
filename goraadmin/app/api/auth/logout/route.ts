export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { requireActiveAdmin, requireRiderSession, bumpTokenVersion } from '@/lib/auth'
import { auditAdmin } from '@/lib/admin-audit'

// Logout revokes, not just forgets: bumping the admin's tokenVersion makes
// every token issued to them so far invalid (this browser, any other browser,
// and a copied token). `?scope=` is accepted for clarity but every logout is a
// "log out everywhere" — admin tokens carry one shared version.
//
// The rider app calls this too (Bearer rider token): the rider's tokenVersion
// is bumped the same way, so that token — and any other session of the rider —
// is refused from then on (lib/auth requireRiderSession / requireActiveRider).
export async function POST(req: NextRequest) {
  const admin: any = await requireActiveAdmin(req).catch(() => null)
  let revoked = false
  if (admin?.id) {
    await bumpTokenVersion('admin', String(admin.id)).catch(() => {})
    await auditAdmin(req, admin, 'admin.logout', { summary: 'All sessions revoked' })
    revoked = true
  } else {
    const rider: any = await requireRiderSession(req).catch(() => null)
    if (rider?.id) {
      try { await bumpTokenVersion('rider', String(rider.id)); revoked = true } catch (e) { console.error('[api/auth/logout] rider', e) }
    }
  }
  const res = NextResponse.json({ success: true, revoked })
  res.cookies.set('admin_token', '', {
    httpOnly: true,
    secure: process.env.NODE_ENV === 'production',
    sameSite: 'strict',
    path: '/',
    maxAge: 0,
  })
  return res
}
