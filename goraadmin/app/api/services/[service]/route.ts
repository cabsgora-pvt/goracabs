import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import ServiceConfig from '@/models/ServiceConfig'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'

export async function GET(req: NextRequest, { params }: { params: { service: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const config = await ServiceConfig.findOne({ service: params.service }).lean()
    if (!config) return NextResponse.json({ error: 'Service not found' }, { status: 404 })
    return NextResponse.json(config)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function PUT(req: NextRequest, { params }: { params: { service: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, requireAdmin(req), 'service.config.update', String(params.service))
    await connectDB()
    // Only the cancellation fee is a per-service setting that anything reads
    // (lib/cancel-fee). Fares live in Zones → Pricing; on/off is POST /services.
    if (!['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'].includes(params.service)) {
      return NextResponse.json({ error: 'Unknown service' }, { status: 404 })
    }
    const body = await req.json().catch(() => ({}))
    const fee = Number(body?.cancellationFee)
    if (!Number.isFinite(fee) || fee < 0 || fee > 5000) {
      return NextResponse.json({ error: 'Cancellation fee must be ₹0–₹5,000' }, { status: 400 })
    }
    const config = await ServiceConfig.findOneAndUpdate(
      { service: params.service },
      { $set: { cancellationFee: Math.round(fee), service: params.service } },
      { upsert: true, new: true, setDefaultsOnInsert: true }
    ).lean()
    return NextResponse.json(config)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
