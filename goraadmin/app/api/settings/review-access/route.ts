export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { invalidateSettingsCache } from '@/lib/settings'
import { loadReviewAccess, cleanReviewAccess, publicReviewAccess } from '@/lib/review-access'

// Store reviewer demo login (contract C8), Settings → General card.
// GET  → { enabled, expiresAt, expired, active, riderPhones, driverPhones, otpSet, … }
//        (never the OTP or its hash)
// POST { enabled, expiresAt, riderPhones, driverPhones, otp? } — admin password;
//        otp '' keeps the stored one. Audited without the OTP.
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  return NextResponse.json(publicReviewAccess(await loadReviewAccess()))
}

export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const body = await req.json().catch(() => null)
    if (!body || typeof body !== 'object' || Array.isArray(body)) return NextResponse.json({ error: 'Invalid request' }, { status: 400 })
    await connectDB()
    const current = await loadReviewAccess()
    const c = await cleanReviewAccess(body, current)
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    const admin: any = await requireAdmin(req)
    const value = { ...c.value, updatedAt: new Date(), updatedBy: String(admin?.email || admin?.id || '') }
    await Settings.updateOne({ key: 'global' }, { $set: { reviewAccess: value } }, { upsert: true })
    invalidateSettingsCache()
    const before = publicReviewAccess(current)
    const after = publicReviewAccess(value)
    await auditAdmin(req, admin, 'settings.review_access.save', {
      target: 'reviewAccess',
      summary: `Reviewer login ${after.enabled ? 'ON' : 'OFF'} until ${after.expiresAt ? new Date(after.expiresAt).toISOString().slice(0, 10) : '—'}, ${after.riderPhones.length} rider / ${after.driverPhones.length} driver numbers${typeof body.otp === 'string' && body.otp.trim() ? ', OTP changed' : ''}`,
      details: { before: { ...before, updatedAt: undefined }, after: { ...after, updatedAt: undefined } },
    })
    return NextResponse.json({ success: true, reviewAccess: after })
  } catch (err) {
    console.error('[api/settings/review-access]', err)
    return NextResponse.json({ error: 'Could not save reviewer access' }, { status: 500 })
  }
}
