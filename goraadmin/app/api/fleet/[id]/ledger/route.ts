import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import FleetLedger from '@/models/FleetLedger'
import FleetOwner from '@/models/FleetOwner'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { recordFleetPayout } from '@/lib/fleet'

export const dynamic = 'force-dynamic'

// GET  → { owner, rows } — the last 200 ride shares and payouts (lib/fleet).
// POST { amount, note } → record that Gora paid the owner (password; ≤ balance).
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    await connectDB()
    const owner = await FleetOwner.findById(params.id).lean()
    if (!owner) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    const rows = await FleetLedger.find({ fleetOwnerId: params.id }).sort({ createdAt: -1 }).limit(200)
      .populate('driverId', 'name phone').lean()
    return NextResponse.json({ owner, rows })
  } catch (e: any) {
    console.error('[api/fleet/[id]/ledger]', e)
    return NextResponse.json({ error: e.message }, { status: 500 })
  }
}

export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    const admin: any = (await requireAdmin(req))
    await auditAdminBody(req, admin, 'fleet.payout', params.id)
    await connectDB()
    const b = await req.json().catch(() => ({}))
    const r = await recordFleetPayout(params.id, Number(b?.amount), String(b?.note || ''), String(admin?.email || ''))
    if (!r.ok) return NextResponse.json({ error: r.error }, { status: 400 })
    return NextResponse.json({ success: true, balance: r.balance })
  } catch (e: any) {
    console.error('[api/fleet/[id]/ledger]', e)
    return NextResponse.json({ error: e.message }, { status: 500 })
  }
}
