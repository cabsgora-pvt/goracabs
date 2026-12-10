export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { invalidateSettingsCache } from '@/lib/settings'
import { captainPassSettings, cleanCaptainPass, _clearCaptainPassCache } from '@/lib/captain-pass'

// GET → { gstPercent, terms }   (lib/captain-pass)
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  _clearCaptainPassCache()
  return NextResponse.json(await captainPassSettings())
}

/**
 * POST { gstPercent, terms } — GST added on top of every Captain Pass price
 * (0 = none) and the terms drivers read before buying ([] = the app's own).
 * Changes what drivers pay, so it needs the admin's password and is audited
 * with the before / after values. Passes already bought are not touched.
 */
export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const c = cleanCaptainPass(await req.json().catch(() => null))
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    await connectDB()
    _clearCaptainPassCache()
    const before = await captainPassSettings()
    await Settings.updateOne({ key: 'global' }, { $set: { captainPass: { ...c.value, changedAt: new Date() } } }, { upsert: true })
    invalidateSettingsCache()
    _clearCaptainPassCache()
    await auditAdmin(req, (await requireAdmin(req)), 'captain_pass.terms_gst.save', {
      target: 'captainPass',
      summary: `Captain Pass GST ${before.gstPercent}% → ${c.value.gstPercent}%, ${c.value.terms.length ? `${c.value.terms.length} own terms` : 'built-in terms'}`,
      details: { before, after: c.value },
    })
    return NextResponse.json(c.value)
  } catch (err) {
    console.error('[api/settings/captain-pass]', err)
    return NextResponse.json({ error: 'Could not save Captain Pass settings' }, { status: 500 })
  }
}
