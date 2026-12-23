export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import User from '@/models/User'
import Zone from '@/models/Zone'
import Transaction from '@/models/Transaction'
import WalletTransaction from '@/models/WalletTransaction'
import AdminAudit from '@/models/AdminAudit'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdmin } from '@/lib/auth'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { cancelRide } from '@/lib/refunds'
import { refundSummaryFor, adminRefundRide, adminRefundMade, extraKmWaivable } from '@/lib/ride-admin-refund'
import { tripKmView } from '@/lib/trip-km'
import { pushToUserAsync, pushToDriverAsync } from '@/lib/push'
import { riderMsg } from '@/lib/rider-i18n'
import { driverMsg } from '@/lib/driver-i18n'
import { chatView } from '@/lib/ride-chat'

// Admin ride detail (the /rides/{id} page).
//
// GET  → { ride (full document, chat included), rider, driver, zone,
//          walletTx (the rider's wallet rows for this ride), driverTx (driver
//          ledger rows for this ride), refund (lib/ride-admin-refund summary),
//          audit (admin actions on this ride), tripKm (lib/trip-km: the round
//          trip km record — raw / accepted / dropped km and why, fixes, gaps,
//          back near the pickup — or null), extraKmWaivable }
//       Read-only: unlike GET /rides/{id} it never closes an overdue request.
// POST { action: 'cancel', reason }                → lib/refunds cancelRide(id, 'admin', reason)
//      { action: 'refund', amount, reason, key }   → lib/ride-admin-refund adminRefundRide
//      { action: 'waive_extra_km', amount?, reason, key } → the same refund,
//          capped at the round trip extra km charge not yet waived (amount
//          left out = all of it); Ride.rtExtraKmWaived grows by it.
//      All need the admin password (sudo window) and are audited.

const notFound = () => NextResponse.json({ error: 'Ride not found' }, { status: 404 })

export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  const denied = await guardAdmin(req); if (denied) return denied
  try {
    if (!mongoose.isValidObjectId(params.id)) return notFound()
    await connectDB()
    const ride: any = await Ride.findById(params.id).lean()
    if (!ride) return notFound()
    const id = String(ride._id)
    const [rider, driver, zone, walletTx, driverTx, refund, audit] = await Promise.all([
      ride.riderId ? User.findById(ride.riderId).select('name phone email walletBalance status profilePicUrl createdAt').lean() : null,
      ride.driverId ? Driver.findById(ride.driverId)
        .select('name phone profilePicUrl vehicleModel vehicleNumber vehicleRegistrationNumber selectedVehicleTypeName rating totalRides walletBalance status isOnline currentLat currentLng currentHeading locationUpdatedAt zoneName')
        .lean() : null,
      ride.zoneId ? Zone.findById(ride.zoneId).select('name').lean() : null,
      ride.riderId ? WalletTransaction.find({
        userId: ride.riderId,
        $or: [{ ref: id }, { ref: `void:${id}` }, { ref: { $regex: `^refund:${id}:` } }, { ref: `cod:${id}` }],
      }).sort({ createdAt: 1 }).limit(100).lean() : [],
      Transaction.find({ rideId: ride._id }).sort({ createdAt: 1 }).limit(100).lean(),
      refundSummaryFor(ride),
      AdminAudit.find({ target: { $in: [id, `ride:${id}`] } }).sort({ at: -1 }).limit(50).select('email action summary details at path').lean(),
    ])
    // A live location in the chat says whether it is live now.
    ride.messages = chatView(ride.messages, ride.status)
    return NextResponse.json({ ride, rider, driver, zone, walletTx, driverTx, refund, audit, tripKm: tripKmView(ride), extraKmWaivable: extraKmWaivable(ride) })
  } catch (e: any) {
    console.error('[api/rides/[id]/admin]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}

export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  const denied = await guardAdmin(req); if (denied) return denied
  try {
    if (!mongoose.isValidObjectId(params.id)) return notFound()
    const b: any = await req.json().catch(() => ({}))
    const action = String(b?.action || '')
    if (!['cancel', 'refund', 'waive_extra_km'].includes(action)) return NextResponse.json({ error: "action must be 'cancel', 'refund' or 'waive_extra_km'" }, { status: 400 })
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    const admin: any = (await requireAdmin(req))
    await connectDB()

    if (action === 'cancel') {
      const reason = typeof b.reason === 'string' ? b.reason.trim() : ''
      if (reason.length < 3 || reason.length > 300) return NextResponse.json({ error: 'Give a reason (3–300 characters)', code: 'REASON_REQUIRED' }, { status: 400 })
      const before: any = await Ride.findById(params.id).select('status riderId driverId').lean()
      if (!before) return notFound()
      const out = await cancelRide(params.id, 'admin', reason)
      if (out.error) return NextResponse.json({ error: out.error, ...(out.code ? { code: out.code } : {}) }, { status: out.status || 400 })
      if (out.alreadyCancelled) return NextResponse.json({ success: true, alreadyCancelled: true })
      await auditAdmin(req, admin, 'ride.cancel', {
        target: `ride:${params.id}`,
        summary: `Cancelled ride (was ${before.status}): ${reason}`,
        details: { reason, fromStatus: before.status, refundedAmount: out.refundedAmount, refundReview: out.review },
      })
      const ride = out.ride
      pushToUserAsync(ride.riderId, riderMsg({ key: 'cancel.title' }, { key: 'cancel.byAdmin', params: { reason } }, {
        channelId: 'ride_updates',
        data: { type: 'ride_cancelled', rideId: String(ride._id), cancelledBy: 'admin' },
      }))
      if (ride.driverId) pushToDriverAsync(ride.driverId, driverMsg(
        { key: 'cancel.title' }, { key: 'cancel.byAdmin', params: { reason } },
        { channelId: 'ride_updates', data: { type: 'ride_cancelled', rideId: String(ride._id), cancelledBy: 'admin' } },
      ))
      return NextResponse.json({ success: true, refundedAmount: out.refundedAmount, ...(out.review ? { refundReview: out.review } : {}) })
    }

    // refund / waive_extra_km (the latter: a refund capped at the extra km charge)
    const waive = action === 'waive_extra_km'
    let amount = Number(b.amount)
    let before: any = null
    const key = String(b.key || '')
    const refundKey = waive && key ? `xkm-${key}` : key
    if (waive) {
      before = await Ride.findById(params.id).select('rtExtraKm rtExtraKmCharge rtExtraKmWaived rtGpsKm rtIncludedKm').lean()
      if (!before) return notFound()
      // The same request again (its answer was lost): answered as a duplicate
      // by adminRefundRide, even when this waive used up the whole charge.
      const made = await adminRefundMade(params.id, refundKey)
      if (made != null) amount = made
      else {
        if (!(extraKmWaivable(before) > 0)) return NextResponse.json({ error: 'This ride has no extra km charge left to waive', code: 'NO_EXTRA_KM', refundable: 0 }, { status: 409 })
        if (b.amount == null || b.amount === '') amount = extraKmWaivable(before)
      }
    }
    const out = await adminRefundRide(params.id, { amount, reason: String(b.reason || ''), key: refundKey, extraKm: waive })
    if (!out.ok) return NextResponse.json({ error: out.error, code: out.code, ...(out.refundable != null ? { refundable: out.refundable } : {}) }, { status: out.status })
    const what = waive ? 'extra km waive' : 'refund'
    await auditAdmin(req, admin, waive ? (out.duplicate ? 'ride.extra_km_waive.duplicate' : 'ride.extra_km_waive') : (out.duplicate ? 'ride.refund.duplicate' : 'ride.refund'), {
      target: `ride:${params.id}`,
      summary: out.duplicate ? `Repeated ${what} request (nothing credited)`
        : waive ? `Waived ₹${out.amount} of the round trip extra km charge (₹${before?.rtExtraKmCharge || 0} for ${before?.rtExtraKm || 0} km) to the rider's wallet: ${String(b.reason || '').trim()}`
        : `Refunded ₹${out.amount} to the rider's wallet: ${String(b.reason || '').trim()}`,
      details: {
        amount: out.amount, reason: String(b.reason || '').trim(), paid: out.summary.paid, refundedAfter: out.summary.refunded,
        ...(waive ? { extraKm: before?.rtExtraKm, extraKmCharge: before?.rtExtraKmCharge, waivedBefore: before?.rtExtraKmWaived || 0, gpsKm: before?.rtGpsKm, includedKm: before?.rtIncludedKm } : {}),
      },
    })
    if (!out.duplicate) {
      const ride: any = await Ride.findById(params.id).select('riderId').lean()
      if (ride?.riderId) pushToUserAsync(ride.riderId, riderMsg({ key: 'refund.title' }, { key: 'refund.body', params: { amount: out.amount } }, {
        channelId: 'payments',
        data: { type: 'wallet_refund', rideId: params.id },
      }))
    }
    return NextResponse.json({ success: true, amount: out.amount, balance: out.balance, duplicate: !!out.duplicate, refund: out.summary })
  } catch (e: any) {
    console.error('[api/rides/[id]/admin]', e)
    return NextResponse.json({ error: e.message || 'Server error' }, { status: 500 })
  }
}
