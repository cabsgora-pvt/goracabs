import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import ServiceConfig from '@/models/ServiceConfig'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { MAX_MIN_WALLET, _clearWalletMinCache } from '@/lib/driver-gates'

export async function GET(req: NextRequest, { params }: { params: { service: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const config = await ServiceConfig.findOne({ service: params.service }).lean()
    if (!config) return NextResponse.json({ error: 'Service not found' }, { status: 404 })
    return NextResponse.json(config)
  } catch (error: any) {
    console.error('[api/services/[service]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function PUT(req: NextRequest, { params }: { params: { service: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'service.config.update', String(params.service))
    await connectDB()
    // Per-service settings that something reads: the cancellation fee
    // (lib/cancel-fee) and the minimum driver wallet (lib/driver-gates). Fares
    // live in Zones → Pricing; on/off is POST /services.
    if (!['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'].includes(params.service)) {
      return NextResponse.json({ error: 'Unknown service' }, { status: 404 })
    }
    const body = await req.json().catch(() => ({}))
    const set: Record<string, any> = { service: params.service }
    if (body && 'cancellationFee' in body) {
      const fee = Number(body.cancellationFee)
      if (!Number.isFinite(fee) || fee < 0 || fee > 5000) {
        return NextResponse.json({ error: 'Cancellation fee must be ₹0–₹5,000' }, { status: 400 })
      }
      set.cancellationFee = Math.round(fee)
    }
    // Minimum driver wallet for this service (lib/driver-gates), 0 = none.
    if (body && 'minDriverWallet' in body) {
      const m = Number(body.minDriverWallet)
      if (!Number.isFinite(m) || m < 0 || m > MAX_MIN_WALLET) {
        return NextResponse.json({ error: `Minimum driver wallet must be ₹0–₹${MAX_MIN_WALLET.toLocaleString('en-IN')}` }, { status: 400 })
      }
      set.minDriverWallet = Math.round(m)
    }
    if (Object.keys(set).length === 1) return NextResponse.json({ error: 'Nothing to save' }, { status: 400 })
    const config = await ServiceConfig.findOneAndUpdate(
      { service: params.service },
      { $set: set },
      { upsert: true, returnDocument: 'after', setDefaultsOnInsert: true }
    ).lean()
    _clearWalletMinCache()
    return NextResponse.json(config)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
