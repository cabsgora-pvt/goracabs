import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdmin } from '@/lib/auth'
import { auditAdmin } from '@/lib/admin-audit'
import { VEHICLE_SELECT, vehiclesView } from '@/lib/driver-vehicles'
import { checkReviewBody, reviewVehicle } from '@/lib/vehicle-review'

// POST { action: 'approve' | 'reject', note? } → the admin decides on a vehicle
// the captain added in the app (lib/vehicle-review). A reject needs a note
// (3–300 characters): the captain sees it. Only a pending vehicle (atomic);
// approving does not make it active — the captain chooses. The captain gets a
// feed row + push in their language. Audited as 'driver.vehicle.review'.
//   200 { success, action, vehicle, vehicles, activeVehicleId }
//   400 BAD_REQUEST / NOTE_REQUIRED · 404 · 409 NOT_PENDING {reviewStatus}
export async function POST(req: NextRequest, { params }: { params: { id: string; vid: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    const b = await req.json().catch(() => ({} as any))
    const chk = checkReviewBody(b)
    if ('error' in chk) return NextResponse.json({ error: chk.error, code: chk.code }, { status: 400 })
    await connectDB()
    const admin: any = await requireAdmin(req)
    const by = String(admin?.email || 'admin')
    const out = await reviewVehicle(params.id, params.vid, chk.action, chk.note, by)
    if (!out.ok) {
      return NextResponse.json({ error: out.error, code: out.code, ...(out.reviewStatus ? { reviewStatus: out.reviewStatus } : {}) }, { status: out.status })
    }
    const v = out.vehicle
    await auditAdmin(req, admin, 'driver.vehicle.review', {
      target: `driver:${params.id}`,
      summary: `${chk.action === 'approve' ? 'approved' : 'rejected'} vehicle ${v?.registrationNumber || params.vid} (${v?.vehicleTypeName || 'type ?'}${v?.model ? `, ${v.model}` : ''})${chk.note ? `: ${chk.note}` : ''}`,
      details: { vehicleId: params.vid, action: chk.action, ...(chk.note ? { note: chk.note } : {}), vehicle: v ? { registrationNumber: v.registrationNumber, vehicleTypeName: v.vehicleTypeName, model: v.model, year: v.year } : null },
    })
    const fresh: any = await Driver.findById(params.id).select(VEHICLE_SELECT).lean()
    const view = await vehiclesView(fresh, { admin: true })
    return NextResponse.json({ success: true, action: chk.action, vehicle: view.vehicles.find(x => x.id === params.vid), vehicles: view.vehicles, activeVehicleId: view.activeVehicleId })
  } catch (e: any) {
    console.error('[api/drivers/[id]/vehicles/[vid]/review]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
