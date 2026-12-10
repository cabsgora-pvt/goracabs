export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import Driver from '@/models/Driver'
import PushNotification from '@/models/PushNotification'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { invalidateSettingsCache } from '@/lib/settings'
import { planRules, _clearPlanRulesCache, type PlanRules } from '@/lib/driver-gates'

// GET → { captainPass, commission }   (lib/driver-gates)
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  _clearPlanRulesCache()
  return NextResponse.json(await planRules())
}

/**
 * POST { captainPass, commission } — the Captain Pass / commission modes.
 * At least one stays ON. The drivers a change affects get a notification in
 * the app (and, when commission is switched OFF, drivers without a pass are
 * taken offline — they could not get rides any more):
 *   pass OFF       pass holders: commission will be counted on their rides
 *   pass ON again  pass holders: their pass covers rides again
 *   commission OFF drivers without a pass: a pass is needed to go online
 *   commission ON  drivers without a pass: they can take rides again
 */
export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const b = await req.json().catch(() => ({}))
    if (typeof b?.captainPass !== 'boolean' || typeof b?.commission !== 'boolean') {
      return NextResponse.json({ error: 'Send captainPass and commission as true / false' }, { status: 400 })
    }
    if (!b.captainPass && !b.commission) {
      return NextResponse.json({ error: 'Keep at least one on: Captain Pass or commission' }, { status: 400 })
    }
    await connectDB()
    _clearPlanRulesCache()
    const before: PlanRules = await planRules()
    const next: PlanRules = { captainPass: b.captainPass, commission: b.commission }
    await Settings.updateOne({ key: 'global' }, { $set: { driverPlans: { ...next, changedAt: new Date() } } }, { upsert: true })
    invalidateSettingsCache()
    _clearPlanRulesCache()

    const now = new Date()
    const passHolders = { status: 'approved', subscriptionActive: true, subscriptionExpiresAt: { $gt: now } }
    const noPass = { status: 'approved', $or: [{ subscriptionActive: { $ne: true } }, { subscriptionExpiresAt: { $not: { $gt: now } } }] }
    const tell = async (filter: any, title: string, message: string) => {
      const ids = (await Driver.find(filter).select('_id').limit(20000).lean()).map((d: any) => String(d._id))
      if (!ids.length) return 0
      await PushNotification.create({ title, message, target: 'zone_drivers', targetUserIds: ids, zoneName: '', sentAt: now, deliveredCount: ids.length })
      return ids.length
    }
    let notified = 0
    let wentOffline = 0
    if (before.captainPass && !next.captainPass) {
      notified += await tell(passHolders, 'Captain Pass paused', 'Gora has paused Captain Pass. Until it is back, the normal commission is counted on your rides.')
    } else if (!before.captainPass && next.captainPass) {
      notified += await tell(passHolders, 'Captain Pass is back', 'Your Captain Pass covers your rides again.')
    }
    if (before.commission && !next.commission) {
      notified += await tell(noPass, 'Captain Pass needed', 'Only Captain Pass drivers can take rides now. Get a Captain Pass to go online.')
      const r = await Driver.updateMany({ ...noPass, isOnline: true }, { $set: { isOnline: false } })
      wentOffline = r.modifiedCount || 0
    } else if (!before.commission && next.commission) {
      notified += await tell(noPass, 'You can take rides again', 'You can go online and take rides again. Gora commission applies to your rides.')
    }
    await auditAdmin(req, (await requireAdmin(req)), 'settings.driver_plans', {
      summary: `Captain Pass ${next.captainPass ? 'ON' : 'OFF'}, commission ${next.commission ? 'ON' : 'OFF'}`,
      details: { before, after: next, notified, wentOffline },
    })
    return NextResponse.json({ success: true, ...next, notified, wentOffline })
  } catch (e: any) {
    console.error('[api/settings/driver-plans]', e)
    return NextResponse.json({ error: 'Could not save' }, { status: 500 })
  }
}
