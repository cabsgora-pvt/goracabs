import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Banner from '@/models/Banner'
import { cleanBanner } from '@/lib/banner-fields'
import { guardAdmin } from '@/lib/admin-guard'

export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const c = cleanBanner(await req.json().catch(() => ({})), true)
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    const banner = await Banner.findByIdAndUpdate(params.id, { $set: c.set }, { returnDocument: 'after' }).lean()
    if (!banner) return NextResponse.json({ error: 'Banner not found' }, { status: 404 })
    return NextResponse.json(banner)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    await Banner.findByIdAndDelete(params.id)
    return NextResponse.json({ success: true })
  } catch (error: any) {
    console.error('[api/banners/[id]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}
