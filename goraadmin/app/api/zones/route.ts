import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import { guardAdmin } from '@/lib/admin-guard'
import { zoneReader, PUBLIC_ZONE_FIELDS, cleanZoneBody } from '@/lib/zone-access'

// GET → { zones }. Super admin: every zone in full. Zone admin: their zones.
// Anyone else (the driver app's registration picks its city here): only
// _id / name / city / type / isActive — no pricing or commission (lib/zone-access).
export async function GET(req: NextRequest) {
  try {
    const who = await zoneReader(req)
    await connectDB()
    if (who?.admin) {
      const zones = await Zone.find().sort({ createdAt: -1 }).lean()
      return NextResponse.json({ zones })
    }
    if (who) {
      const zones = await Zone.find({ _id: { $in: who.zoneIds } }).sort({ createdAt: -1 }).lean()
      return NextResponse.json({ zones })
    }
    const zones = await Zone.find().select(PUBLIC_ZONE_FIELDS).sort({ createdAt: -1 }).lean()
    return NextResponse.json({ zones })
  } catch (error: any) {
    console.error('[zones GET]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

// POST → create a zone from the allowed fields (pricing is set on the
// zone's pricing page, never here).
export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const c = cleanZoneBody(await req.json().catch(() => null))
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    if (!c.fields.name) return NextResponse.json({ error: 'Zone name is required' }, { status: 400 })
    const zone = await Zone.create(c.fields)
    return NextResponse.json(zone, { status: 201 })
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
