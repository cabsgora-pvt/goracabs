export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { invalidateSettingsCache } from '@/lib/settings'
import { helpSettings, cleanHelpSettings, HELP_TYPES, HELP_FEE_MAX, HELP_RADIUS_MAX } from '@/lib/driver-help'

// GET → { enabled, radiusKm, fees, types, feeMax, radiusMax }   (batch D15)
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  return NextResponse.json({ ...(await helpSettings()), types: HELP_TYPES, feeMax: HELP_FEE_MAX, radiusMax: HELP_RADIUS_MAX })
}

/**
 * POST { enabled, radiusKm, fees: { puncture, battery, … } } — the Captain
 * Help Center. A fee moves money between captains' wallets, so saving needs
 * the admin password and is audited with before / after. Requests already
 * made keep the fee they were made with.
 */
export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const c = cleanHelpSettings(await req.json().catch(() => null))
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    await connectDB()
    const before = await helpSettings()
    await Settings.updateOne({ key: 'global' }, { $set: { driverHelp: { ...c.value, changedAt: new Date() } } }, { upsert: true })
    invalidateSettingsCache()
    const fees = Object.entries(c.value.fees).filter(([, v]) => v > 0).map(([k, v]) => `${k} ₹${v}`).join(', ') || 'all free'
    await auditAdmin(req, (await requireAdmin(req)), 'driver_help.settings', {
      target: 'driverHelp',
      summary: `Help Center ${c.value.enabled ? 'on' : 'off'}, ${c.value.radiusKm} km, fees: ${fees}`,
      details: { before, after: c.value },
    })
    return NextResponse.json(c.value)
  } catch (e) {
    console.error('[api/driver-help/settings]', e)
    return NextResponse.json({ error: 'Could not save Help Center settings' }, { status: 500 })
  }
}
