import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { guardAdmin } from '@/lib/admin-guard'
import { connectDB } from '@/lib/mongodb'
import SurgePrice from '@/models/SurgePrice'
import Zone from '@/models/Zone'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanSurgeRule } from '@/lib/fares-policy'

// PUT: only the fields sent, checked like a new rule (lib/fares-policy
// cleanSurgeRule; 400 BAD_SURGE / SURGE_TOO_HIGH / BAD_ZONE).
export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  const denied = await guardAdmin(req); if (denied) return denied
  const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
  await auditAdminBody(req, (await requireAdmin(req)), 'surge.update', String(params.id))
  if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
  await connectDB()
  const c = cleanSurgeRule(await req.json().catch(() => null), true)
  if ('error' in c) return NextResponse.json({ error: c.error, code: c.code }, { status: 400 })
  const set: Record<string, any> = { ...c.value }
  if (set.zoneId) {
    const zone: any = await Zone.findById(set.zoneId).select('name').lean()
    if (!zone) return NextResponse.json({ error: 'That zone does not exist', code: 'BAD_ZONE' }, { status: 400 })
    set.zoneName = zone.name || ''
  }
  const surge = await SurgePrice.findByIdAndUpdate(params.id, { $set: set }, { returnDocument: 'after', runValidators: true })
  if (!surge) return NextResponse.json({ error: 'Not found' }, { status: 404 })
  return NextResponse.json(surge)
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  const denied = await guardAdmin(req); if (denied) return denied
  const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
  await auditAdminBody(req, (await requireAdmin(req)), 'surge.delete', String(params.id))
  if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
  await connectDB()
  await SurgePrice.findByIdAndDelete(params.id)
  return NextResponse.json({ ok: true })
}
