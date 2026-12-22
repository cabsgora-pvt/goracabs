export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import HelpRequest from '@/models/HelpRequest'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { pushToDriverAsync } from '@/lib/push'
import { driverMsg, helpTypeRef } from '@/lib/driver-i18n'
import { completeHelp, labelOf } from '@/lib/driver-help'

// POST { action: 'cancel' | 'complete' } — support settles a help request
// (batch D15). cancel: no money moves. complete: as if the asking captain
// confirmed — the fee moves from their wallet to the helper's, so it needs
// the admin password. Both audited.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    const action = String((await req.json().catch(() => ({})))?.action || '')
    await connectDB()
    const h0: any = await HelpRequest.findById(params.id).lean()
    if (!h0) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    const admin = await requireAdmin(req)
    if (action === 'cancel') {
      const h: any = await HelpRequest.findOneAndUpdate(
        { _id: h0._id, status: { $in: ['open', 'accepted'] } },
        { $set: { status: 'cancelled', cancelledAt: new Date(), cancelledBy: 'admin' } },
        { returnDocument: 'after' },
      ).lean()
      if (!h) return NextResponse.json({ error: 'Only an open or accepted request can be cancelled' }, { status: 409 })
      for (const id of [h.driverId, h.helperId].filter(Boolean)) {
        pushToDriverAsync(id, driverMsg({ key: 'help.closed.title' }, { key: 'help.closed.body', params: { type: helpTypeRef(h.type) } },
          { channelId: 'ride_updates', data: { type: 'help_cancelled', helpId: String(h._id) } }))
      }
      await auditAdmin(req, admin, 'driver_help.cancel', { target: `help:${h._id}`, summary: `Cancelled help request (${labelOf(h.type)}) from ${h.askerName || h.driverId}` })
      return NextResponse.json({ success: true, request: h })
    }
    if (action === 'complete') {
      if ((Number(h0.fee) || 0) > 0) { const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd }
      const h: any = await completeHelp(h0._id)
      if (!h) return NextResponse.json({ error: 'Only an accepted request (a captain is helping) can be completed' }, { status: 409 })
      await auditAdmin(req, admin, 'driver_help.complete', {
        target: `help:${h._id}`,
        summary: `Completed help (${labelOf(h.type)}): ${h.helperName || h.helperId} helped ${h.askerName || h.driverId}${h.fee > 0 ? `, fee ₹${h.fee} moved` : ''}`,
      })
      return NextResponse.json({ success: true, request: h })
    }
    return NextResponse.json({ error: 'Unknown action' }, { status: 400 })
  } catch (e: any) {
    console.error('[api/driver-help/[id]]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
