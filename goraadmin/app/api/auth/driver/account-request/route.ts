export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import Zone from '@/models/Zone'
import AccountRequest from '@/models/AccountRequest'
import { requireDriverSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { DELETE_REASONS, publicRequest } from '@/lib/account-requests'
import { deletionInfo, createDeletionRequest } from '@/lib/account-deletion'

export async function OPTIONS() { return corsOptions() }

// GET  → { reasons, requests, deletion } — deletion: { processInDays,
//        walletBalance, needsWalletAck, blockedReason ('ACTIVE_RIDE' |
//        'DRIVER_DUES'), duesAmount?, declineReason } (C5, lib/account-deletion)
// POST { kind: 'delete', reason, note?, walletAck? } — positive balance needs
//        walletAck: true from apps that send it (400 WALLET_ACK_REQUIRED). A
//        driver with dues may still ask; it is processed once they are cleared.
//      { kind: 'zone_change', toZoneId, note? }   — the admin approves the move
// DELETE ?id= → withdraw a pending request
// All three need a live session (B3): a token from before logout / sign-in on
// another phone gets 401 SESSION_REVOKED. A blocked driver may still use them
// (deletion stays possible); a deleted account gets 403 ACCOUNT_DELETED.
async function sessionOf(req: NextRequest) {
  const s = await requireDriverSession(req)
  return s.ok ? { p: s.payload, denied: null } : { p: null, denied: withCors({ error: s.error, code: s.code }, s.status) }
}

export async function GET(req: NextRequest) {
  const { p, denied } = await sessionOf(req); if (denied) return denied
  await connectDB()
  const rows = await AccountRequest.find({ userType: 'driver', userId: p.id }).sort({ createdAt: -1 }).limit(10).lean()
  return withCors({ reasons: DELETE_REASONS, requests: rows.map(publicRequest), deletion: await deletionInfo('driver', p.id) })
}

export async function POST(req: NextRequest) {
  try {
    const { p, denied } = await sessionOf(req); if (denied) return denied
    const b = await req.json().catch(() => ({}))
    await connectDB()
    const d: any = await Driver.findById(p.id).select('name phone status zoneId zoneName').lean()
    if (!d || d.status === 'deleted') return withCors({ error: 'Driver not found' }, 404)
    const base = { userType: 'driver', userId: p.id, name: d.name || '', phone: d.phone || '', note: String(b.note || '').trim().slice(0, 500) }

    if (b.kind === 'delete') {
      const out = await createDeletionRequest('driver', p.id, { reason: b.reason, note: b.note, walletAck: b.walletAck }, publicRequest)
      return withCors(out.body, out.status)
    }

    if (b.kind === 'zone_change') {
      const toZoneId = String(b.toZoneId || '')
      if (!mongoose.isValidObjectId(toZoneId)) return withCors({ error: 'Choose a zone' }, 400)
      const z: any = await Zone.findById(toZoneId).select('name isActive').lean()
      if (!z || z.isActive === false) return withCors({ error: 'That zone is not available' }, 400)
      if (String(d.zoneId || '') === toZoneId) return withCors({ error: 'You are already in this zone' }, 400)
      // One open zone request at a time: a new choice replaces the old one.
      await AccountRequest.updateMany({ userType: 'driver', userId: p.id, kind: 'zone_change', status: 'pending' },
        { $set: { status: 'cancelled', handledAt: new Date(), handledBy: 'self' } })
      const r = await AccountRequest.create({
        ...base, kind: 'zone_change', reason: 'Zone change', toZoneId, toZoneName: z.name,
        fromZoneId: d.zoneId || '', fromZoneName: d.zoneName || '',
      })
      return withCors({ success: true, request: publicRequest(r.toObject()) }, 201)
    }
    return withCors({ error: 'Unknown request' }, 400)
  } catch (e: any) {
    console.error('[api/auth/driver/account-request]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

export async function DELETE(req: NextRequest) {
  const { p, denied } = await sessionOf(req); if (denied) return denied
  const id = req.nextUrl.searchParams.get('id') || ''
  await connectDB()
  const r = await AccountRequest.findOneAndUpdate({ _id: id, userType: 'driver', userId: p.id, status: 'pending' },
    { $set: { status: 'cancelled', handledAt: new Date(), handledBy: 'self' } }, { returnDocument: 'after' }).lean().catch(() => null)
  if (!r) return withCors({ error: 'Request not found' }, 404)
  return withCors({ success: true })
}
