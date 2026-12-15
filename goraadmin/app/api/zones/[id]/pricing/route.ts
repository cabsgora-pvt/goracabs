import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import { guardAdmin } from '@/lib/admin-guard'
import { PRICING_FIELDS, keptAdminRef } from '@/lib/zone-features'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdminBody } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { cleanRowCancelFee } from '@/lib/cancel-fee'
import { MAX_TOLL_PER_KM } from '@/lib/toll'
import { cleanRtMinKm } from '@/lib/round-trip'
import { pricingRowError } from '@/lib/money-input'
import { zoneReader, canReadZone } from '@/lib/zone-access'
import mongoose from 'mongoose'

/** A row's toll rate as saved: ₹0–20 per km, up to 2 decimals; blank = 0. */
function cleanTollPerKm(v: any): { value: number } | { error: string } {
  if (v === null || v === undefined || v === '') return { value: 0 }
  const n = Number(v)
  if (!Number.isFinite(n) || n < 0 || n > MAX_TOLL_PER_KM) return { error: `Toll per km must be ₹0–₹${MAX_TOLL_PER_KM}` }
  return { value: Math.round(n * 100) / 100 }
}

// GET → { pricing, pricingVersion }: super admin, or this zone's zone admin
// (commission % is not public — lib/zone-access).
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const who = await zoneReader(req)
    if (!who) return NextResponse.json({ error: 'Unauthorized' }, { status: 401 })
    if (!mongoose.isValidObjectId(params.id) || !canReadZone(who, params.id)) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    await connectDB()
    const zone = await Zone.findById(params.id).select('pricing pricingVersion').lean()
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    return NextResponse.json({ pricing: (zone as any).pricing || [], pricingVersion: Number((zone as any).pricingVersion || 0) })
  } catch (error: any) {
    console.error('[zones/[id]/pricing GET]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'zone.pricing.create', String(params.id))
    await connectDB()
    const body = await req.json()
    const zone = await Zone.findById(params.id)
    if (!zone) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })

    const existingIdx = zone.pricing.findIndex(
      (p: any) => p.vehicleTypeName === body.vehicleTypeName && p.service === body.service
    )
    // New fares from the super admin become the reference a zone admin's
    // limit is measured from (zone-admin/pricing); unchanged fares keep it.
    const { adminRef: _ignored, pricingVersion: _v, _id: _rid, ...fields } = body
    // Rates ₹0 and up, commission / GST / empty-return 0–100 % (lib/money-input).
    const bad = pricingRowError(fields, PRICING_FIELDS, String(fields.vehicleTypeName || 'A vehicle'))
    if (bad) return NextResponse.json({ error: bad }, { status: 400 })
    if ('cancellationFee' in fields) {
      const fee = cleanRowCancelFee(fields.cancellationFee)
      if ('error' in fee) return NextResponse.json({ error: fee.error }, { status: 400 })
      fields.cancellationFee = fee.value
    }
    if ('tollPerKm' in fields) {
      const t = cleanTollPerKm(fields.tollPerKm)
      if ('error' in t) return NextResponse.json({ error: t.error }, { status: 400 })
      fields.tollPerKm = t.value
    }
    if ('rtMinKmPerDay' in fields) {
      const m = cleanRtMinKm(fields.rtMinKmPerDay)
      if ('error' in m) return NextResponse.json({ error: m.error }, { status: 400 })
      fields.rtMinKmPerDay = m.value
    }
    if (existingIdx >= 0) {
      const stored = zone.pricing[existingIdx].toObject()
      zone.pricing[existingIdx] = { ...stored, ...fields, adminRef: keptAdminRef(stored, fields, PRICING_FIELDS) }
    } else {
      zone.pricing.push(fields)
    }
    zone.pricingVersion = Number(zone.pricingVersion || 0) + 1
    await zone.save()
    return NextResponse.json({ pricing: zone.pricing })
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await auditAdminBody(req, (await requireAdmin(req)), 'zone.pricing.update', String(params.id))
    await connectDB()
    const { pricing, expectedVersion } = await req.json()
    if (!Array.isArray(pricing)) return NextResponse.json({ error: 'pricing must be a list of rows' }, { status: 400 })
    for (const p of pricing) {
      const bad = pricingRowError(p, PRICING_FIELDS, String(p?.vehicleTypeName || 'A vehicle'))
      if (bad) return NextResponse.json({ error: bad }, { status: 400 })
    }
    // Optimistic concurrency: the page sends the pricingVersion it loaded.
    let version: number | null = null
    if (expectedVersion !== undefined && expectedVersion !== null) {
      version = Number(expectedVersion)
      if (!Number.isInteger(version) || version < 0) return NextResponse.json({ error: 'Invalid expectedVersion' }, { status: 400 })
    }
    const current: any = await Zone.findById(params.id).select('pricing').lean()
    const byId = new Map<string, any>((current?.pricing || []).map((p: any) => [String(p._id), p]))
    // A row's own cancellation fee: blank = the service's fee, else ₹0–5,000.
    if (Array.isArray(pricing)) {
      for (const p of pricing) {
        const fee = cleanRowCancelFee(p?.cancellationFee)
        if ('error' in fee) return NextResponse.json({ error: `${p?.vehicleTypeName || 'A vehicle'}: ${fee.error}` }, { status: 400 })
        if (p) p.cancellationFee = fee.value
        const t = cleanTollPerKm(p?.tollPerKm)
        if ('error' in t) return NextResponse.json({ error: `${p?.vehicleTypeName || 'A vehicle'}: ${t.error}` }, { status: 400 })
        if (p) p.tollPerKm = t.value
        if (p && 'rtMinKmPerDay' in p) {
          const m = cleanRtMinKm(p.rtMinKmPerDay)
          if ('error' in m) return NextResponse.json({ error: `${p?.vehicleTypeName || 'A vehicle'}: ${m.error}` }, { status: 400 })
          p.rtMinKmPerDay = m.value
        }
      }
    }
    const rows = pricing.map(({ adminRef: _r, ...p }: any) => ({ ...p, adminRef: keptAdminRef(byId.get(String(p._id)), p, PRICING_FIELDS) }))
    const filter: any = { _id: params.id }
    if (version !== null) filter.pricingVersion = version === 0 ? { $in: [0, null] } : version
    const zone = await Zone.findOneAndUpdate(filter, { $set: { pricing: rows }, $inc: { pricingVersion: 1 } }, { returnDocument: 'after' }).lean()
    if (!zone) {
      if (version !== null && mongoose.isValidObjectId(params.id) && await Zone.exists({ _id: params.id })) {
        return NextResponse.json({ error: 'These prices were changed by someone else (or a zone admin) after you opened the page. Reload to see them, then make your changes again.', code: 'PRICING_CHANGED' }, { status: 409 })
      }
      return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
    }
    return NextResponse.json({ pricing: (zone as any).pricing, pricingVersion: Number((zone as any).pricingVersion || 0) })
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
