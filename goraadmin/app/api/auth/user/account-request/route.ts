export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import AccountRequest from '@/models/AccountRequest'
import { requireAuth, isAdminPayload, riderSessionLive } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { DELETE_REASONS, publicRequest } from '@/lib/account-requests'
import { deletionInfo, createDeletionRequest } from '@/lib/account-deletion'

export async function OPTIONS() { return corsOptions() }

// GET  → { reasons, requests, deletion } — the rider's own requests (latest 10)
//        and deletion: { processInDays, walletBalance, needsWalletAck,
//        blockedReason, duesAmount?, declineReason } (C5, lib/account-deletion).
// POST { kind: 'delete', reason, note?, walletAck? } → a delete request. With a
//        positive balance, walletAck must be true (400 WALLET_ACK_REQUIRED);
//        an older app that sends no walletAck is recorded for the admin.
// DELETE ?id= → withdraw a pending request.
// A rider token whose session is still current (not logged out / revoked).
async function rider(req: NextRequest) {
  const p: any = requireAuth(req)
  return p?.id && !isAdminPayload(p) && p.type !== 'driver' && await riderSessionLive(p) ? p : null
}

export async function GET(req: NextRequest) {
  const p = await rider(req); if (!p) return withCors({ error: 'Unauthorized' }, 401)
  await connectDB()
  const rows = await AccountRequest.find({ userType: 'rider', userId: p.id }).sort({ createdAt: -1 }).limit(10).lean()
  return withCors({ reasons: DELETE_REASONS, requests: rows.map(publicRequest), deletion: await deletionInfo('rider', p.id) })
}

export async function POST(req: NextRequest) {
  try {
    const p = await rider(req); if (!p) return withCors({ error: 'Unauthorized' }, 401)
    const b = await req.json().catch(() => ({}))
    if (b.kind !== 'delete') return withCors({ error: 'Unknown request' }, 400)
    const out = await createDeletionRequest('rider', p.id, { reason: b.reason, note: b.note, walletAck: b.walletAck }, publicRequest)
    return withCors(out.body, out.status)
  } catch (e: any) {
    console.error('[api/auth/user/account-request]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

export async function DELETE(req: NextRequest) {
  const p = await rider(req); if (!p) return withCors({ error: 'Unauthorized' }, 401)
  const id = req.nextUrl.searchParams.get('id') || ''
  await connectDB()
  const r = await AccountRequest.findOneAndUpdate({ _id: id, userType: 'rider', userId: p.id, status: 'pending' },
    { $set: { status: 'cancelled', handledAt: new Date(), handledBy: 'self' } }, { returnDocument: 'after' }).lean().catch(() => null)
  if (!r) return withCors({ error: 'Request not found' }, 404)
  return withCors({ success: true })
}
