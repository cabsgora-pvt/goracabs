import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Banner from '@/models/Banner'
import { guardAdmin } from '@/lib/admin-guard'
import { cleanBanner } from '@/lib/banner-fields'

export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const banners = await Banner.find().sort({ sortOrder: 1, createdAt: -1 }).lean()
    return NextResponse.json({ banners })
  } catch (error: any) {
    console.error('[api/banners]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const c = cleanBanner(await req.json().catch(() => ({})), false)
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    const banner = await Banner.create(c.set)
    return NextResponse.json(banner, { status: 201 })
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}
