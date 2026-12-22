export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdmin } from '@/lib/auth'
import { auditAdmin } from '@/lib/admin-audit'
import { approveRenewal, rejectRenewal } from '@/lib/doc-renewal'

// POST { type, action: 'approve' | 'reject', reason? } — the admin decides on a
// captain's document renewal (R2, lib/doc-renewal).
//   approve → the document becomes the renewed one (verified), the active
//             vehicle's copy too for a vehicle document; docsExpired redone;
//             the captain is told they can go online.
//   reject  → the renewal stays as 'rejected' with the reason; the captain is
//             told to upload it again.
// ← { success, action, name, docsExpired } · 404 NO_RENEWAL · 409 RENEWAL_CHANGED / RENEWAL_NOT_PENDING
// Audited as 'driver.document_renewal'.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    const b = await req.json().catch(() => ({} as any))
    const type = typeof b.type === 'string' ? b.type.trim().slice(0, 60) : ''
    const action = b.action === 'approve' || b.action === 'reject' ? b.action : null
    if (!type || !action) return NextResponse.json({ error: 'Send the document type and approve or reject', code: 'BAD_REQUEST' }, { status: 400 })
    const reason = typeof b.reason === 'string' ? b.reason.trim().slice(0, 300) : ''
    await connectDB()
    const out = action === 'approve' ? await approveRenewal(params.id, type) : await rejectRenewal(params.id, type, reason)
    if (!('ok' in out)) return NextResponse.json({ error: out.error, code: out.code }, { status: out.status })
    await auditAdmin(req, await requireAdmin(req), 'driver.document_renewal', {
      target: `driver:${params.id}`,
      summary: `${action === 'approve' ? 'Approved' : 'Rejected'} ${out.name} renewal${action === 'reject' && reason ? `: ${reason}` : ''}`,
      details: { type, action, ...(reason ? { reason } : {}) },
    })
    return NextResponse.json({ success: true, action, name: out.name, docsExpired: out.docsExpired })
  } catch (e: any) {
    console.error('[api/drivers/[id]/documents/renewals]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
