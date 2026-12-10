export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import AccountRequest from '@/models/AccountRequest'
import User from '@/models/User'
import Driver from '@/models/Driver'
import { guardAdmin } from '@/lib/admin-guard'

// GET ?status=pending|all&kind=delete|zone_change → requests, plus the count
// of pending ones (for the sidebar badge). Pending requests come first, oldest
// first, so a waiting request is never pushed past the LIMIT by newer decided
// ones; the rest follow newest first. Each row carries the person's current
// walletBalance (null when the account is gone): a deletion is refused until
// it is ₹0.
const LIMIT = 300
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  const sp = req.nextUrl.searchParams
  const status = sp.get('status') || 'pending'
  const kind = sp.get('kind') || ''
  const q: any = {}
  if (kind) q.kind = kind
  const wantPending = status === 'all' || status === 'pending'
  const [pendingRows, pending] = await Promise.all([
    wantPending ? AccountRequest.find({ ...q, status: 'pending' }).sort({ createdAt: 1 }).limit(LIMIT).lean() : Promise.resolve([]),
    AccountRequest.countDocuments({ status: 'pending' }),
  ])
  let rest: any[] = []
  if (status !== 'pending' && pendingRows.length < LIMIT) {
    rest = await AccountRequest.find({ ...q, status: status === 'all' ? { $ne: 'pending' } : status })
      .sort({ createdAt: -1 }).limit(LIMIT - pendingRows.length).lean()
  }
  const requests: any[] = [...pendingRows, ...rest]
  // Current wallet balance of each person.
  const ids = (t: string) => Array.from(new Set(requests.filter(r => r.userType === t).map(r => String(r.userId))))
  const [riders, drivers]: any[][] = await Promise.all([
    User.find({ _id: { $in: ids('rider') } }).select('walletBalance').lean(),
    Driver.find({ _id: { $in: ids('driver') } }).select('walletBalance').lean(),
  ])
  const bal = new Map<string, number>()
  for (const u of riders) bal.set(`rider:${u._id}`, Number(u.walletBalance || 0))
  for (const d of drivers) bal.set(`driver:${d._id}`, Number(d.walletBalance || 0))
  for (const r of requests) {
    const k = `${r.userType === 'driver' ? 'driver' : 'rider'}:${r.userId}`
    r.walletBalance = bal.has(k) ? bal.get(k) : null
  }
  return NextResponse.json({ requests, pending })
}
