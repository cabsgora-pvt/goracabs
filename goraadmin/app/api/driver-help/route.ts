export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import HelpRequest from '@/models/HelpRequest'
import { guardAdmin } from '@/lib/admin-guard'
import { expireOldHelp, labelOf } from '@/lib/driver-help'

// GET /api/driver-help?status=open|accepted|done|cancelled|expired&page=1
// → { requests, total, page, counts } — Captain Help Center (batch D15).
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  await expireOldHelp()
  const u = new URL(req.url)
  const status = u.searchParams.get('status') || ''
  const page = Math.max(1, Number(u.searchParams.get('page')) || 1)
  const limit = 30
  const q: any = ['open', 'accepted', 'done', 'cancelled', 'expired'].includes(status) ? { status } : {}
  const [rows, total, agg] = await Promise.all([
    HelpRequest.find(q).sort({ createdAt: -1 }).skip((page - 1) * limit).limit(limit).lean(),
    HelpRequest.countDocuments(q),
    HelpRequest.aggregate([{ $group: { _id: '$status', n: { $sum: 1 } } }]),
  ])
  const counts: Record<string, number> = {}
  for (const a of agg as any[]) counts[a._id] = a.n
  return NextResponse.json({
    requests: (rows as any[]).map(r => ({ ...r, label: labelOf(r.type) })),
    total, page, limit, counts,
  })
}
