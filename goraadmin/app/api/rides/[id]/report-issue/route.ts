export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { requireActiveRider, requireActiveDriver, requireDriverAuth, requireAdmin } from '@/lib/auth'
import { guardAdmin } from '@/lib/admin-guard'
import { auditAdmin } from '@/lib/admin-audit'
import { limitHit } from '@/lib/rate-limit'
import { cancelRide } from '@/lib/refunds'
import { openReviewTicket } from '@/lib/dispatch'
import { pushToDriverAsync } from '@/lib/push'
import { withCors, corsOptions } from '@/lib/cors'
import { driverLateness, LATENESS_FIELDS } from '@/lib/driver-late'

export async function OPTIONS() { return corsOptions() }

const KINDS = ['driver_unreachable', 'driver_not_arrived', 'other'] as const
const REPORTABLE = ['pending', 'accepted', 'arrived', 'ongoing']
const REPORT_RATE = { LIMIT: 5, WINDOW_MS: 10 * 60_000 }
const CHAT_REPORT_MAX = 5                                   // per person per ride (C3)
const CHAT_REPORT_RATE = { LIMIT: 20, WINDOW_MS: 10 * 60_000 } // per person, all rides

// C3 — { kind: 'chat_report', note? (≤500), messageId? } from the ride's rider
// (rider token) or the ride's driver (driver token). Never cancels anything:
// records the report, flags the ride for /review and opens a review ticket.
//   ← 200 { success: true, reported: true }
//   ← 429 { code: 'REPORT_LIMIT' } after CHAT_REPORT_MAX on this ride
//   ← 403 NOT_PARTICIPANT (someone else's ride) / 404 (no such ride)
async function chatReport(req: NextRequest, rideId: string, b: any) {
  const by: 'rider' | 'driver' = requireDriverAuth(req) ? 'driver' : 'rider'
  const act = by === 'driver' ? await requireActiveDriver(req) : await requireActiveRider(req)
  if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
  const note = typeof b.note === 'string' ? b.note.trim().slice(0, 500) : ''
  const messageId = typeof b.messageId === 'string' ? b.messageId.trim().slice(0, 64) : ''
  if (!(await limitHit(`chat-report:${by}:${act.id}`, CHAT_REPORT_RATE.LIMIT, CHAT_REPORT_RATE.WINDOW_MS))) {
    return withCors({ error: 'Too many reports. Please wait a few minutes or call support.', code: 'RATE_LIMITED' }, 429)
  }
  await connectDB()
  const ride: any = await Ride.findById(rideId).select('riderId riderName driverId driverName status needsReview').lean()
  if (!ride) return withCors({ error: 'Ride not found' }, 404)
  const mine = by === 'driver' ? String(ride.driverId || '') === act.id : String(ride.riderId || '') === act.id
  if (!mine) return withCors({ error: 'Not your ride', code: 'NOT_PARTICIPANT' }, 403)
  const now = new Date()
  const counter = `chatReports.${by}`
  // One atomic write: the cap check, the count and the report together.
  const res = await Ride.updateOne(
    { _id: ride._id, [counter]: { $not: { $gte: CHAT_REPORT_MAX } } },
    {
      $inc: { [counter]: 1 },
      $push: { issueReports: { $each: [{ kind: 'chat_report', note, ...(messageId ? { messageId } : {}), by, at: now }], $slice: -20 } },
      $set: { needsReview: true, reviewReason: `chat_report_by_${by}`, ...(ride.needsReview ? {} : { needsReviewAt: now }) },
    },
  )
  if (!res.modifiedCount) {
    return withCors({ error: 'You have already reported this chat. Our team will look into it.', code: 'REPORT_LIMIT' }, 429)
  }
  await openReviewTicket(ride, `Chat reported by the ${by}`,
    `The ${by} (${by === 'driver' ? ride.driverName || 'driver' : ride.riderName || 'rider'}) reported the ride chat. Ride status: ${ride.status}.${messageId ? ` Message: ${messageId}.` : ''}${note ? ` Note: ${note}` : ''}`)
  return withCors({ success: true, reported: true })
}

// POST /api/rides/{id}/report-issue
//
// Rider (the ride's rider; blocked / deleted accounts refused):
//   { kind: 'driver_unreachable' | 'driver_not_arrived' | 'other', note? }
//   → the ride is flagged needsReview (an admin ticket is opened), the report
//     kept in issueReports. 'driver_unreachable' on an ACCEPTED ride whose
//     driver is late (lib/driver-late: no location for 2 min, or past the
//     pickup promised at accept + 5 min — 15 min when none was given) also
//     CANCELS it as the system — no cancellation fee — and refunds anything
//     prepaid (lib/refunds cancelRide):
//   ← { success, needsReview: true, cancelled: true, cancellationFee: 0, status }
//     A driver still on the way, or already at the pickup, is not cancelled:
//   ← { success: true, needsReview: true, cancelled: false,
//       code: 'DRIVER_ON_THE_WAY' | 'DRIVER_AT_PICKUP', message,
//       etaMin?  (minutes to the pickup promised at accept),
//       lateAt?  (ISO: from then on the rider may cancel free), status }
//     Any other report: { success, needsReview: true, cancelled: false, status }
//   Rate limited: REPORT_RATE per rider (429 RATE_LIMITED).
//
// Admin: { action: 'resolve', note? } → clears needsReview (reviewResolvedAt /
//   reviewResolvedBy / reviewNote), audited. The sweep leaves a resolved ride
//   alone for an hour.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found' }, 404)
    const b = await req.json().catch(() => ({}))

    // ── Admin: resolve ──
    if ((await requireAdmin(req))) {
      const denied = await guardAdmin(req); if (denied) return denied
      const admin: any = (await requireAdmin(req))
      if (b?.action !== 'resolve') return withCors({ error: "action must be 'resolve'" }, 400)
      await connectDB()
      const note = typeof b.note === 'string' ? b.note.trim().slice(0, 500) : ''
      const r: any = await Ride.findOneAndUpdate(
        { _id: params.id },
        { $set: { needsReview: false, reviewResolvedAt: new Date(), reviewResolvedBy: String(admin.email || admin.id), reviewNote: note }, $unset: { stuckSince: 1 } },
        { returnDocument: 'after' },
      ).select('_id status needsReview reviewReason').lean()
      if (!r) return withCors({ error: 'Ride not found' }, 404)
      await auditAdmin(req, admin, 'ride.review.resolve', { target: `ride:${params.id}`, summary: `Resolved review (${r.reviewReason || 'n/a'})`, details: { note } })
      return withCors({ success: true, needsReview: false, status: r.status })
    }

    // ── Rider or driver: chat report (C3) ──
    if (b?.kind === 'chat_report') return await chatReport(req, params.id, b)

    // ── Rider: report ──
    const act = await requireActiveRider(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const kind = String(b?.kind || '')
    if (!(KINDS as readonly string[]).includes(kind)) return withCors({ error: `kind must be one of ${KINDS.join(', ')}`, code: 'INVALID_KIND' }, 400)
    const note = typeof b.note === 'string' ? b.note.trim().slice(0, 500) : ''
    if (!(await limitHit(`report-issue:${act.id}`, REPORT_RATE.LIMIT, REPORT_RATE.WINDOW_MS))) {
      return withCors({ error: 'Too many reports. Please wait a few minutes or call support.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const ride: any = await Ride.findById(params.id).select(`riderId riderName service needsReview ${LATENESS_FIELDS}`).lean()
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    if (String(ride.riderId || '') !== act.id) return withCors({ error: 'Not your ride', code: 'NOT_PARTICIPANT' }, 403)
    if (!REPORTABLE.includes(ride.status)) {
      return withCors({ error: `This ride is ${ride.status}; contact support from Help`, code: 'NOT_ACTIVE', status: ride.status }, 409)
    }

    const now = new Date()
    await Ride.updateOne({ _id: ride._id }, {
      $push: { issueReports: { $each: [{ kind, note, by: 'rider', at: now }], $slice: -20 } },
      $set: { needsReview: true, reviewReason: `rider_${kind}`, ...(ride.needsReview ? {} : { needsReviewAt: now }) },
    })

    let cancelled = false
    let notice: any = null
    const late = kind === 'driver_unreachable' && ride.status === 'accepted' ? await driverLateness(ride, now) : null
    if (kind === 'driver_unreachable' && ride.status === 'arrived') {
      notice = { code: 'DRIVER_AT_PICKUP', message: 'Your driver has reached the pickup point. Please look around or call them. We have noted your report and support will check.' }
    } else if (late && !late.late) {
      notice = {
        code: 'DRIVER_ON_THE_WAY',
        message: `Your driver is on the way${late.etaMin ? ` (about ${late.etaMin} min)` : ''}. We have noted your report and support will check. If they still have not come, you can cancel free of charge.`,
        ...(late.etaMin ? { etaMin: late.etaMin } : {}),
        ...(late.lateAt ? { lateAt: late.lateAt.toISOString() } : {}),
      }
    }
    if (late?.late) {
      // Claim the ride first: /start refuses a ride carrying this, so the trip
      // cannot begin between this check and the cancel below.
      const claim = await Ride.updateOne(
        { _id: ride._id, status: 'accepted', unreachableCancelAt: null },
        { $set: { unreachableCancelAt: now } },
      )
      if (claim.modifiedCount) {
        const out: any = await cancelRide(ride._id, 'system', 'driver_unreachable')
        cancelled = !!out?.ride && !out.alreadyCancelled && !out.error
        // Not cancelled (e.g. the driver arrived in between): the trip may go on.
        if (!cancelled) await Ride.updateOne({ _id: ride._id, status: { $ne: 'cancelled' }, unreachableCancelAt: now }, { $unset: { unreachableCancelAt: 1 } })
        if (cancelled && ride.driverId) {
          pushToDriverAsync(ride.driverId, {
            title: 'Ride cancelled',
            body: 'The rider could not reach you, so this ride was cancelled.',
            channelId: 'ride_updates',
            data: { type: 'ride_cancelled', rideId: String(ride._id), cancelledBy: 'system', reason: 'driver_unreachable' },
          })
        }
      }
    }
    await openReviewTicket(ride, `Rider reported: ${kind.replace(/_/g, ' ')}${cancelled ? ' (ride cancelled)' : notice ? ` (${notice.code === 'DRIVER_AT_PICKUP' ? 'driver at pickup' : 'driver on the way'})` : ''}`,
      `Ride status when reported: ${ride.status}.${note ? ` Rider's note: ${note}` : ''}`)

    const after: any = await Ride.findById(ride._id).select('status').lean()
    return withCors({
      success: true, needsReview: true,
      ...(cancelled ? { cancelled: true, cancellationFee: 0 } : { cancelled: false, ...(notice || {}) }),
      status: after?.status,
    })
  } catch (e: any) {
    console.error('[api/rides/[id]/report-issue]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
