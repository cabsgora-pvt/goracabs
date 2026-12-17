export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { guardAdmin } from '@/lib/admin-guard'
import { secretEquals } from '@/lib/auth'
import { sweepExpiredOffers, activateScheduledRides, expireUnmatchedRides, sweepStuckRides, sweepDriverCancels, sweepStaleOnlineDrivers } from '@/lib/dispatch'
import { sweepAllOverdueFaceVerification } from '@/lib/face-sweep'
import { sweepOrphanPrepayments } from '@/lib/prepay'
import { sweepUnfinishedSettlements } from '@/lib/settlement'
import { sweepDueDeletions } from '@/lib/account-deletion'
import { sweepDocExpiry } from '@/lib/doc-expiry'
import { recordCronBeat } from '@/lib/cron-beat'
import { sweepRideChecks } from '@/lib/ride-check'
import { sweepRideReminders } from '@/lib/ride-reminders'

// C8: the expired-documents sweep runs at most once an hour per process
// (forced by ?only=docsExpired).
const DOC_SWEEP_EVERY_MS = 60 * 60_000
let lastDocSweep = 0

// POST /api/cron/dispatch — the dispatch sweeps, for an external scheduler
// (e.g. every 15–30 s). Auth: CRON_SECRET in `x-cron-secret`, or an admin.
//   • lapsed offers move to the next captain (sweepExpiredOffers, which first
//     closes overdue "No driver found" rides and retries unfinished refunds)
//   • scheduled rides due within 30 min start their offer ladder
//   • every driver's overdue face checks are resolved as no_response (fix s2:
//     never a cancel or a lock; a leftover mid-trip one flags the ride) — `faceLocked`
//     now counts the attempts resolved
//   • stuck active rides (no driver location for 20 min, or 3 h past their
//     expected end) are flagged needsReview for an admin (`stuck`)
//   • driver cancels are counted, mid-trip ones flagged (`driverCancels`)
//   • RideCheck: an ongoing ride's long stop / route deviation asks the rider
//     "Is everything OK?"; unanswered after 5 min → needsReview (`rideChecks`,
//     lib/ride-check)
//   • online drivers with no location for 15 min are set offline until their
//     next ping (`staleOffline`, lib/dispatch STALE_ONLINE)
//   • ride settlements a crash left half-done are finished (`settlementsResumed`,
//     lib/settlement — each money step runs at most once)
//   • account deletion requests pending ≥ settings.accountDeletion.autoDays
//     (default 7) are approved when the rules allow (`deletionsApproved`,
//     lib/account-deletion — the balance is forfeited only with the ack)
//   • hourly: drivers' expired documents stored, expiry reminders sent
//     15 / 7 / 1 days ahead (`docsExpired`, lib/doc-expiry)
//   • rides booked for later: the rider and the assigned captain are reminded
//     ~30 min before pickup, once each (`rideReminders`, lib/ride-reminders)
// scripts/cron-ping.js calls this 4x a minute (every 15 s).
// The same sweeps also run opportunistically (throttled) from the driver feed.
export async function POST(req: NextRequest) {
  const secret = process.env.CRON_SECRET
  const viaSecret = !!secret && secretEquals(req.headers.get('x-cron-secret'), secret)
  if (!viaSecret) { const denied = await guardAdmin(req); if (denied) return denied }
  await connectDB()
  const out: Record<string, number | string> = {}
  // ?only=step1,step2 runs just those steps (an admin running one by hand);
  // &requestIds=a,b limits deletionsApproved to those requests.
  const sp = req.nextUrl.searchParams
  const only = new Set((sp.get('only') || '').split(',').map(x => x.trim()).filter(Boolean))
  let failedSteps = 0
  const run = async (k: string, f: () => Promise<number>) => {
    if (only.size && !only.has(k)) return
    try { out[k] = await f() } catch (e: any) {
      out[k] = 'error: ' + (e?.message || e)
      failedSteps++
      // One failing sweep must not stop the rest, but it must reach the log.
      console.error(`[cron/dispatch] step ${k} failed:`, e?.stack || e?.message || e)
    }
  }
  await run('expired', () => expireUnmatchedRides(50))
  await run('reoffered', () => sweepExpiredOffers(50))
  await run('scheduledStarted', () => activateScheduledRides(50))
  await run('faceLocked', () => sweepAllOverdueFaceVerification(100))
  await run('stuck', () => sweepStuckRides(300))
  await run('driverCancels', () => sweepDriverCancels(50))
  // RideCheck: long stop / route deviation on ongoing rides, and checks the
  // rider left unanswered sent to review (lib/ride-check).
  await run('rideChecks', () => sweepRideChecks(300))
  // Prepayments captured but never tied to a ride (lib/prepay).
  await run('orphanPrepayments', async () => { const o = await sweepOrphanPrepayments(50); return (o.walletRefunded || 0) + (o.onlineRefunded || 0) + (o.linked || 0) })
  await run('staleOffline', () => sweepStaleOnlineDrivers(200))
  await run('settlementsResumed', () => sweepUnfinishedSettlements(25))
  await run('rideReminders', () => sweepRideReminders())
  const reqIds = sp.get('requestIds')
  await run('deletionsApproved', () => sweepDueDeletions(20, new Date(), reqIds !== null ? { ids: reqIds.split(',').map(x => x.trim()) } : {}))
  if (only.size ? only.has('docsExpired') : Date.now() - lastDocSweep >= DOC_SWEEP_EVERY_MS) {
    lastDocSweep = Date.now()
    // &driverIds=a,b limits it to those drivers (an admin checking one by hand).
    const dIds = sp.get('driverIds')
    await run('docsExpired', async () => { const r = await sweepDocExpiry(Date.now(), dIds !== null ? { ids: dIds.split(',').map(x => x.trim()) } : {}); out.docReminders = r.reminders; return r.expired })
  }
  // Only a full run is a heartbeat (an admin's ?only= run by hand is not).
  if (!only.size) recordCronBeat('dispatch', failedSteps)
  return NextResponse.json({ success: true, ...out })
}
