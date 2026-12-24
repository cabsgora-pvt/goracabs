export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { guardAdmin } from '@/lib/admin-guard'
import SOSAlert, { SOS_OPEN_STATUSES } from '@/models/SOSAlert'
import SupportTicket from '@/models/SupportTicket'
import Driver from '@/models/Driver'
import Withdrawal from '@/models/Withdrawal'
import AccountRequest from '@/models/AccountRequest'
import Ride from '@/models/Ride'
import Settings from '@/models/Settings'
import { pendingRenewalCount, pendingRenewals } from '@/lib/doc-renewal'
import { pendingVehicleCount, pendingVehicles } from '@/lib/vehicle-review'

// GET — what needs an admin now, for the topbar bell, the SOS banner and the
// sidebar badges (one poll, every 10 s while the tab is visible). Counts plus
// the latest few items, each with the page that handles it. Read-only and
// cheap: indexed counts and a handful of small finds.
export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const [sosActive, sosAcknowledged, ticketsOpen, driversPending, withdrawalsPending, accountRequests, needsReview,
      sos, tickets, drivers, withdrawals, requests, sosNotEscalated, smsCap] = await Promise.all([
      SOSAlert.countDocuments({ status: 'active' }),
      SOSAlert.countDocuments({ status: 'acknowledged' }),
      SupportTicket.countDocuments({ status: { $in: ['open', 'in_progress'] } }),
      Driver.countDocuments({ status: 'pending' }),
      Withdrawal.countDocuments({ status: 'pending' }),
      AccountRequest.countDocuments({ status: 'pending' }),
      Ride.countDocuments({ needsReview: true }),
      SOSAlert.find({ status: { $in: SOS_OPEN_STATUSES } }).sort({ createdAt: -1 }).limit(5).select('name phone triggeredBy status createdAt escalated').lean(),
      SupportTicket.find({ status: 'open' }).sort({ createdAt: -1 }).limit(3).select('subject userName priority createdAt').lean(),
      Driver.find({ status: 'pending' }).sort({ createdAt: 1 }).limit(3).select('name phone createdAt').lean(),
      Withdrawal.find({ status: 'pending' }).sort({ createdAt: 1 }).limit(3).select('driverName amount createdAt').lean(),
      AccountRequest.find({ status: 'pending' }).sort({ createdAt: 1 }).limit(3).select('name kind createdAt').lean(),
      // Open SOS alerts no outside channel took (C4): only the panel knows.
      SOSAlert.countDocuments({ status: { $in: SOS_OPEN_STATUSES }, escalated: false }),
      Settings.findOne({ key: 'global' }).select('smsCapHit').lean(),
    ])
    // R2: captains' document renewals waiting for an admin — counted in the
    // Needs review badge (its Renewals tab) and listed in the bell.
    // Vehicles captains added in the app, waiting for their documents to be
    // checked (lib/vehicle-review) — the Vehicles to review page / bell.
    const [renewalCount, renewalRows, vehicleCount, vehicleRows] = await Promise.all([pendingRenewalCount(), pendingRenewals(3), pendingVehicleCount(), pendingVehicles(3)])
    const capHit: any = (smsCap as any)?.smsCapHit
    const capRecent = capHit?.at && Date.now() - new Date(capHit.at).getTime() < 24 * 3600e3
    const items = [
      ...(capRecent ? [{ kind: 'sms_cap', id: `sms_cap:${new Date(capHit.at).getTime()}`, at: capHit.at, href: '/settings/sms',
        text: `OTP SMS ${capHit.scope} limit reached (${capHit.cap}) — logins could not get an OTP` }] : []),
      ...sos.map((s: any) => ({ kind: 'sos', id: String(s._id), at: s.createdAt, href: '/support/sos',
        text: `SOS${s.status === 'acknowledged' ? ' (acknowledged)' : ''}${s.escalated === false ? ' — NOT sent to ops/contacts' : ''}: ${s.triggeredBy === 'driver' ? 'driver' : 'rider'} ${s.name || s.phone || ''}` })),
      ...tickets.map((t: any) => ({ kind: 'ticket', id: String(t._id), at: t.createdAt, href: '/support/tickets',
        text: `Ticket: ${String(t.subject || 'No subject').slice(0, 60)}${t.userName ? ' — ' + t.userName : ''}` })),
      ...drivers.map((d: any) => ({ kind: 'driver', id: String(d._id), at: d.createdAt, href: `/drivers/${d._id}`,
        text: `Driver waiting for approval: ${d.name || d.phone || ''}` })),
      ...withdrawals.map((w: any) => ({ kind: 'withdrawal', id: String(w._id), at: w.createdAt, href: '/finance/withdrawals',
        text: `Withdrawal ₹${Math.round(w.amount || 0).toLocaleString('en-IN')} — ${w.driverName || 'driver'}` })),
      ...requests.map((r: any) => ({ kind: 'request', id: String(r._id), at: r.createdAt, href: '/account-requests',
        text: `${r.kind === 'delete' ? 'Account deletion' : 'Zone change'} request — ${r.name || ''}` })),
      ...renewalRows.rows.map((r: any) => ({ kind: 'doc_renewal', id: `renewal:${r.driverId}:${r.type}:${new Date(r.uploadedAt || 0).getTime()}`, at: r.uploadedAt, href: `/drivers/${r.driverId}`,
        text: `Document renewal to check: ${r.name} — ${r.driverName || r.driverPhone || 'captain'}` })),
      ...vehicleRows.rows.map((r: any) => ({ kind: 'vehicle_review', id: `vehicle:${r.driverId}:${r.vehicleId}:${new Date(r.submittedAt || 0).getTime()}`, at: r.submittedAt, href: `/drivers/${r.driverId}`,
        text: `Vehicle to approve: ${r.registrationNumber} (${r.vehicleTypeName || 'type ?'}) — ${r.driverName || r.driverPhone || 'captain'}` })),
    ]
    return NextResponse.json({
      counts: { sosActive, sosAcknowledged, ticketsOpen, driversPending, withdrawalsPending, accountRequests, needsReview: needsReview + renewalCount, docRenewals: renewalCount, vehiclesToReview: vehicleCount, sosNotEscalated, smsCapHit: capRecent ? 1 : 0 },
      items,
      at: new Date(),
    }, { headers: { 'Cache-Control': 'no-store' } })
  } catch (error: any) {
    console.error('[api/admin/alerts]', error)
    return NextResponse.json({ error: error.message || 'Server error' }, { status: 500 })
  }
}
