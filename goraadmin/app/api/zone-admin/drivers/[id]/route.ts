export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import Driver from '@/models/Driver'
import { guardZoneAdmin, logZoneActivity } from '@/lib/zone-admin'
import { approvalBlocker } from '@/lib/driver-approval'
import { bumpTokenVersion } from '@/lib/auth'
import { onLiveRide, liveRideRefusal, unblockTarget } from '@/lib/driver-block'
import { ensureVehicles, vehiclesView } from '@/lib/driver-vehicles'

async function ownDriver(id: string, zoneIds: string[]) {
  if (!mongoose.isValidObjectId(id)) return null
  const d: any = await Driver.findById(id).select('-password -faceSignature -bankDetails -bankAccounts').lean()
  // A soft-deleted driver is gone for the zone admin: not listed, not openable,
  // and its stored deleted_<ts>_… phone is never shown.
  return d && d.status !== 'deleted' && zoneIds.includes(String(d.zoneId)) ? d : null
}

// GET — one driver of their zone, with documents, for review — and their
// vehicles (documents + admin review, lib/vehicle-review; a pending one is
// approved / rejected at drivers/[id]/vehicles/[vid]/review).
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  const g = await guardZoneAdmin(req, { feature: 'drivers' })
  if ('denied' in g) return g.denied
  const d = await ownDriver(params.id, g.zoneIds)
  if (!d) return NextResponse.json({ error: 'Driver not found in your zone' }, { status: 404 })
  const { vehicles } = await vehiclesView(await ensureVehicles(d), { admin: true })
  return NextResponse.json({
    driver: {
      _id: d._id, name: d.name, phone: d.phone, email: d.email, status: d.status, isOnline: d.isOnline,
      selectedVehicleTypeName: d.selectedVehicleTypeName, vehicleNumber: d.vehicleNumber, vehicleModel: d.vehicleModel,
      profilePicUrl: d.profilePicUrl, rating: d.rating, totalRides: d.totalRides, rejectionReason: d.rejectionReason,
      documents: (d.documents || []).map((x: any) => ({ type: x.type, status: x.status, frontUrl: x.frontUrl || x.fileUrl, backUrl: x.backUrl })),
      createdAt: d.createdAt,
      vehicles: vehicles.map(v => ({
        id: v.id, registrationNumber: v.registrationNumber, vehicleTypeName: v.vehicleTypeName, model: v.model, year: v.year,
        source: v.source, active: v.active, owned: v.owned, addedAt: v.addedAt, documents: v.documents,
        reviewStatus: v.reviewStatus, reviewNote: v.reviewNote, reviewedAt: v.reviewedAt, reviewSubmittedAt: (v as any).reviewSubmittedAt ?? null,
      })),
    },
  })
}

// POST { action: 'approve' | 'reject' | 'block' | 'unblock', reason? }
// The same status changes the super admin makes, limited to their own zone.
// Wallet, documents and deletion stay with the super admin.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  const g = await guardZoneAdmin(req, { feature: 'drivers', write: true })
  if ('denied' in g) return g.denied
  try {
    const d = await ownDriver(params.id, g.zoneIds)
    if (!d) return NextResponse.json({ error: 'Driver not found in your zone' }, { status: 404 })
    const { action, reason } = await req.json()
    let set: any
    let notice = ''
    switch (action) {
      case 'approve': {
        const chk = await approvalBlocker(d)
        if (!chk.ok) return NextResponse.json({ error: chk.error, code: chk.code, missing: chk.missing }, { status: chk.status })
        set = { status: 'approved', rejectionReason: '' }; break
      }
      case 'reject': set = { status: 'rejected', rejectionReason: String(reason || '').slice(0, 300) }; break
      // A blocked driver is also taken offline so dispatch stops offering them.
      // Never during a live ride; the status they had is kept for the unblock.
      case 'block':
        if (d.status === 'blocked') return NextResponse.json({ success: true, status: 'blocked' })
        if (await onLiveRide('driver', d._id)) return NextResponse.json(liveRideRefusal('driver'), { status: 409 })
        set = { status: 'blocked', isOnline: false, statusBeforeBlock: d.status }; break
      // Back to the status before the block — approved only if they still pass
      // the approval checks, else pending (lib/driver-block).
      case 'unblock': {
        if (d.status !== 'blocked') return NextResponse.json({ error: 'Driver is not blocked' }, { status: 400 })
        const t = await unblockTarget(d)
        set = { status: t.status }; notice = t.notice || ''; break
      }
      default: return NextResponse.json({ error: 'Unknown action' }, { status: 400 })
    }
    // Conditional on the status we checked, so a driver deleted (or changed)
    // meanwhile is not overwritten — e.g. 'approved' on a deleted account.
    const filter: any = { _id: d._id, status: d.status }
    if (action === 'approve') filter.registrationStep = 'submitted'
    const r = await Driver.updateOne(filter, action === 'unblock' ? { $set: set, $unset: { statusBeforeBlock: 1 } } : { $set: set })
    if (!r.matchedCount) return NextResponse.json({ error: 'Driver changed meanwhile — reload and try again', code: 'CONFLICT' }, { status: 409 })
    // Blocking ends the driver's open sessions too (tokenVersion).
    if (action === 'block') await bumpTokenVersion('driver', String(d._id))
    await logZoneActivity(g.admin._id, g.actor, `driver.${action}`, { driver: d.name, phone: d.phone, from: d.status, to: set.status, reason: set.rejectionReason || undefined, notice: notice || undefined })
    return NextResponse.json({ success: true, status: set.status, ...(notice ? { notice } : {}) })
  } catch (e: any) {
    console.error('[api/zone-admin/drivers/[id]]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
