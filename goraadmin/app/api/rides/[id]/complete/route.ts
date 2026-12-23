export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import { requireDriverAuth, requireActiveDriver, requireAdmin, requireRiderSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { completeRide, type Actor } from '@/lib/settlement'
import { guardAdmin } from '@/lib/admin-guard'
import { mockLocationRefusal } from '@/lib/mock-location'
import { pushToUserAsync } from '@/lib/push'
import { riderMsg } from '@/lib/rider-i18n'
import Ride from '@/models/Ride'

/** A usable lat/lng pair from the request, or null. */
function fixOf(lat: unknown, lng: unknown): { lat: number; lng: number } | null {
  const a = typeof lat === 'string' ? Number(lat) : lat
  const b = typeof lng === 'string' ? Number(lng) : lng
  if (typeof a !== 'number' || typeof b !== 'number' || !Number.isFinite(a) || !Number.isFinite(b)) return null
  if (Math.abs(a) > 90 || Math.abs(b) > 180 || (a === 0 && b === 0)) return null
  return { lat: a, lng: b }
}

export async function OPTIONS() { return corsOptions() }

// POST → end an ONGOING ride and settle it (lib/settlement.ts has the rules).
//   driver  (assigned)            → any payment mode
//   admin   (x-admin-override: 1) → any payment mode (force-complete)
//   rider                         → online rides only, and only as "the driver
//                                   ended it": the ride stays unpaid until a
//                                   verified Razorpay payment arrives.
// Response: { success, paymentStatus, paymentMode, amountDue, couponDiscount,
//   awaitingPayment, paymentSwitchedToCash?, cashToCollect?, fare,
//   commissionPercent, adminProfit, driverEarning, driverWalletBalance, codSettled }
// Fix s2: body { mocked?, lat?, lng? } from the driver app (optional — old apps
// send none). mocked:true → 403 MOCK_LOCATION (C7); lat/lng = where the trip
// ended, for the far-from-drop flag (C3, lib/settlement). The rider gets a
// "trip completed" push (C10). A rider ending it gets no commission figures (C13).
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found' }, 404)
    const asDriver = requireDriverAuth(req) as any
    const asRider = (await requireRiderSession(req)) as any
    const asAdmin = req.headers.get('x-admin-override') === '1' ? (await requireAdmin(req)) as any : null
    let actor: Actor | null = null
    if (asDriver?.id) {
      // A live driver account only: blocked / deleted / a revoked session
      // (signed in on another phone) cannot end — and settle — a ride.
      const act = await requireActiveDriver(req)
      if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
      actor = { kind: 'driver', id: String(asDriver.id) }
    }
    else if (asAdmin?.id) {
      // Admin override (force-complete): a live admin session, audited.
      const denied = await guardAdmin(req)
      if (denied) return withCors({ error: 'Unauthorized' }, 401)
      actor = { kind: 'admin', id: String(asAdmin.id) }
    }
    else if (asRider?.id) actor = { kind: 'rider', id: String(asRider.id) }
    if (!actor) return withCors({ error: 'Unauthorized' }, 401)

    const body: any = await req.json().catch(() => ({}))
    await connectDB()
    let endFix: { lat: number; lng: number } | null = null
    if (actor.kind === 'driver') {
      const mock = await mockLocationRefusal(actor.id, body)
      if (mock) return withCors(mock, 403)
      endFix = fixOf(body?.lat, body?.lng)
    }
    const out = await completeRide(params.id, actor, 0, { endFix })
    if (out.status === 200 && actor.kind !== 'rider') {
      const r: any = await Ride.findById(params.id).select('riderId').lean()
      if (r?.riderId) {
        pushToUserAsync(r.riderId, riderMsg({ key: 'complete.title' }, { key: 'complete.body' }, {
          channelId: 'ride_updates',
          data: { type: 'ride_completed', rideId: String(params.id) },
        }))
      }
    }
    if (actor.kind === 'rider' && out.body && typeof out.body === 'object') {
      const { commissionPercent: _c, adminProfit: _a, driverEarning: _d, driverWalletBalance: _w, ...rest } = out.body as any
      return withCors(rest, out.status)
    }
    return withCors(out.body, out.status)
  } catch (e: any) {
    console.error('[api/rides/[id]/complete]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
