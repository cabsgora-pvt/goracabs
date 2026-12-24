export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { guardZoneAdmin, logZoneActivity } from '@/lib/zone-admin'
import { checkReviewBody, reviewVehicle } from '@/lib/vehicle-review'

// POST { action: 'approve' | 'reject', note? } → a zone admin (plan with
// driver management) decides on a vehicle a captain OF THEIR ZONES added in
// the app — the same review as the super admin's
// (api/drivers/[id]/vehicles/[vid]/review, lib/vehicle-review): a reject needs
// a 3–300 character note; only while pending (atomic, scoped to their zones);
// approving does not make it active. Logged in the zone activity log.
//   200 { success, action, status } · 400 · 404 · 409 NOT_PENDING
export async function POST(req: NextRequest, { params }: { params: { id: string; vid: string } }) {
  const g = await guardZoneAdmin(req, { feature: 'drivers', write: true })
  if ('denied' in g) return g.denied
  try {
    const chk = checkReviewBody(await req.json().catch(() => ({})))
    if ('error' in chk) return NextResponse.json({ error: chk.error, code: chk.code }, { status: 400 })
    await connectDB()
    const who = String(g.admin.email || g.admin.name || g.admin._id)
    const by = `zone:${who}${g.actor.type !== 'zone_admin' ? ` (${g.actor.type} ${g.actor.name})` : ''}`
    const out = await reviewVehicle(params.id, params.vid, chk.action, chk.note, by, { zoneId: { $in: g.zoneIds } })
    if (!out.ok) {
      const error = out.status === 404 && out.error === 'Driver not found' ? 'Driver not found in your zone' : out.error
      return NextResponse.json({ error, code: out.code, ...(out.reviewStatus ? { reviewStatus: out.reviewStatus } : {}) }, { status: out.status })
    }
    await logZoneActivity(g.admin._id, g.actor, `driver.vehicle.${chk.action}`, {
      driver: out.driver.name, phone: out.driver.phone, vehicle: out.vehicle?.registrationNumber, type: out.vehicle?.vehicleTypeName,
      ...(chk.note ? { note: chk.note } : {}),
    })
    return NextResponse.json({ success: true, action: chk.action, status: out.status })
  } catch (e: any) {
    console.error('[api/zone-admin/drivers/[id]/vehicles/[vid]/review]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
