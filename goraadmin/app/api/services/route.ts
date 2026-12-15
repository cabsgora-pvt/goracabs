import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import ServiceConfig from '@/models/ServiceConfig'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'

const SERVICES = ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver']

export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const services = await ServiceConfig.find().lean()
    return NextResponse.json({ services })
  } catch (error: any) {
    console.error('[api/services]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function POST(req: NextRequest) {
  try {
    // Switching a service on/off (lib/service-switch: off = no quotes, no
    // bookings). Only { service, isActive } — fees are edited per service.
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const body = await req.json().catch(() => ({}))
    if (!SERVICES.includes(body?.service) || typeof body?.isActive !== 'boolean') {
      return NextResponse.json({ error: 'Send { service, isActive }' }, { status: 400 })
    }
    await auditAdminBody(req, (await requireAdmin(req)), 'service.toggle', String(body.service))
    await connectDB()
    const service = await ServiceConfig.findOneAndUpdate(
      { service: body.service },
      { $set: { isActive: body.isActive } },
      { upsert: true, returnDocument: 'after', setDefaultsOnInsert: true }
    ).lean()
    return NextResponse.json(service, { status: 201 })
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
