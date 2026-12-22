import { NextRequest, NextResponse } from 'next/server'
import { guardAdmin } from '@/lib/admin-guard'
import { connectDB } from '@/lib/mongodb'
import SurgePrice from '@/models/SurgePrice'
import Zone from '@/models/Zone'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanSurgeRule } from '@/lib/fares-policy'

// Surge rules (admin only; the apps never read this list — fares carry the
// surge already). 2026-12-22: GET needs an admin too; POST takes only the
// known fields, checked (lib/fares-policy cleanSurgeRule): 400 BAD_SURGE,
// 400 SURGE_TOO_HIGH above 2×, 400 BAD_ZONE for a zone that does not exist.
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  const surges = await SurgePrice.find().sort({ createdAt: -1 }).lean()
  return NextResponse.json({ surges })
}

export async function POST(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
  await auditAdminBody(req, (await requireAdmin(req)), 'surge.create', undefined)
  await connectDB()
  const c = cleanSurgeRule(await req.json().catch(() => null))
  if ('error' in c) return NextResponse.json({ error: c.error, code: c.code }, { status: 400 })
  const zone: any = await Zone.findById(c.value.zoneId).select('name').lean()
  if (!zone) return NextResponse.json({ error: 'That zone does not exist', code: 'BAD_ZONE' }, { status: 400 })
  const surge = await SurgePrice.create({ ...c.value, zoneName: zone.name || '' })
  return NextResponse.json(surge, { status: 201 })
}
