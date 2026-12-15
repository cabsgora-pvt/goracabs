import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import FAQ from '@/models/FAQ'
import { guardAdmin } from '@/lib/admin-guard'

export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const body = await req.json()
    const faq = await FAQ.findByIdAndUpdate(params.id, body, { returnDocument: 'after' }).lean()
    if (!faq) return NextResponse.json({ error: 'FAQ not found' }, { status: 404 })
    return NextResponse.json(faq)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    await FAQ.findByIdAndDelete(params.id)
    return NextResponse.json({ success: true })
  } catch (error: any) {
    console.error('[api/support/faq/[id]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}
