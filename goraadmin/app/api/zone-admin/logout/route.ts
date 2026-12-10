export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { ZONE_ADMIN_COOKIE, bumpZoneTokenVersion, readZoneToken } from '@/lib/zone-admin'
import { connectDB } from '@/lib/mongodb'
import ZoneAdmin from '@/models/ZoneAdmin'
import ZoneStaff from '@/models/ZoneStaff'

// Signing out ends this account's sessions everywhere (tokenVersion bump), not
// just this browser's cookie. Not for a super admin's "view as" session: that
// must not sign the zone admin out of their own devices.
export async function POST(req: NextRequest) {
  try {
    const p = readZoneToken(req)
    if (p && !p.impersonatedBy) {
      // Only a token that is still current may bump (an old one is already dead).
      await connectDB()
      const tv = Number(p.tv) || 0
      const M: any = p.staffId ? ZoneStaff : ZoneAdmin
      const id = p.staffId || p.id
      const current = await M.exists({ _id: id, tokenVersion: tv === 0 ? { $in: [0, null] } : tv })
      if (current) await bumpZoneTokenVersion(p.staffId ? 'staff' : 'admin', id)
    }
  } catch (e) {
    console.error('[zone-admin/logout]', e)
  }
  const res = NextResponse.json({ success: true })
  res.cookies.set(ZONE_ADMIN_COOKIE, '', {
    httpOnly: true, secure: process.env.NODE_ENV === 'production', sameSite: 'lax', path: '/', maxAge: 0,
  })
  return res
}
