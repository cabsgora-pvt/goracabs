export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import SubscriptionPlan from '@/models/SubscriptionPlan'
import DriverSubscription from '@/models/DriverSubscription'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { captainPassSettings, passCharge } from '@/lib/captain-pass'
import { passValidIn } from '@/lib/commission'
import Zone from '@/models/Zone'

export async function OPTIONS() { return corsOptions() }

// GET /api/auth/driver/subscription
// → { current, history, plans, walletBalance, captainPass }  (driver app pass screen)
//   plans[]: each with gstPercent / gstAmount / total — what the driver pays
//   (price + the admin's GST, lib/captain-pass). captainPass: { gstPercent,
//   terms } — terms [] = the app shows its built-in terms.
// zoneName: the driver's zone now — a pass bought now works only there
// (lib/commission passValidIn). current.zoneName / validHere: the zone the
// running pass works in, and whether that is the driver's zone now.
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    await connectDB()
    const driver: any = await Driver.findById(payload.id)
    if (!driver) return withCors({ error: 'Driver not found' }, 404)

    // Auto-expire a lapsed subscription
    const now = Date.now()
    if (driver.subscriptionActive && driver.subscriptionExpiresAt && new Date(driver.subscriptionExpiresAt).getTime() < now) {
      driver.subscriptionActive = false
      await driver.save()
      await DriverSubscription.updateMany(
        { driverId: driver._id, status: 'active' },
        { $set: { status: 'expired' } }
      )
    }

    const passZoneId = String(driver.subscriptionZoneId || '')
    const passZone: any = passZoneId && passZoneId !== String(driver.zoneId || '') && /^[a-f0-9]{24}$/i.test(passZoneId)
      ? await Zone.findById(passZoneId).select('name').lean().catch(() => null) : null
    const current = driver.subscriptionActive ? {
      active: true,
      planName: driver.subscriptionPlanName,
      planId: driver.subscriptionPlanId,
      startedAt: driver.subscriptionStartedAt,
      expiresAt: driver.subscriptionExpiresAt,
      commissionPercent: driver.subscriptionCommissionPercent,
      // The services the pass applies to ([] = all).
      services: driver.subscriptionServices || [],
      // The zone it works in ('' = every zone: bought before the rule).
      zoneName: !passZoneId ? '' : passZoneId === String(driver.zoneId || '') ? (driver.zoneName || '') : (passZone?.name || ''),
      validHere: passValidIn(driver, driver.zoneId),
    } : { active: false }

    const history = await DriverSubscription.find({ driverId: driver._id }).sort({ createdAt: -1 }).limit(20).lean()
    const pass = await captainPassSettings()
    const plans = (await SubscriptionPlan.find({ isActive: true }).sort({ sortOrder: 1, price: 1 }).lean())
      .map((p: any) => {
        const c = passCharge(Number(p.price) || 0, pass.gstPercent)
        return { ...p, gstPercent: c.gstPercent, gstAmount: c.gstAmount, total: c.total }
      })

    return withCors({ current, history, plans, walletBalance: driver.walletBalance || 0, captainPass: pass, zoneName: driver.zoneName || '' })
  } catch (e: any) {
    console.error('[api/auth/driver/subscription]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
