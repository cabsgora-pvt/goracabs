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

// POST /api/cron/dispatch — the dispatch sweeps, for an external scheduler
// (e.g. every 15–30 s). Auth: CRON_SECRET in `x-cron-secret`, or an admin.
//   • lapsed offers move to the next captain (sweepExpiredOffers, which first
//     closes overdue "No driver found" rides and retries unfinished refunds)
//   • scheduled rides due within 30 min start their offer ladder
//   • every driver's overdue mid-ride face checks are resolved
//   • stuck active rides (no driver location for 20 min, or 3 h past their
//     expected end) are flagged needsReview for an admin (`stuck`)
//   • driver cancels are counted, mid-trip ones flagged (`driverCancels`)
//   • online drivers with no location for 15 min are set offline until their
//     next ping (`staleOffline`, lib/dispatch STALE_ONLINE)
//   • ride settlements a crash left half-done are finished (`settlementsResumed`,
//     lib/settlement — each money step runs at most once)
//   • account deletion requests pending ≥ settings.accountDeletion.autoDays
//     (default 7) are approved when the rules allow (`deletionsApproved`,
//     lib/account-deletion — the balance is forfeited only with the ack)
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
  const run = async (k: string, f: () => Promise<number>) => {
    if (only.size && !only.has(k)) return
    try { out[k] = await f() } catch (e: any) { out[k] = 'error: ' + (e?.message || e) }
  }
  await run('expired', () => expireUnmatchedRides(50))
  await run('reoffered', () => sweepExpiredOffers(50))
  await run('scheduledStarted', () => activateScheduledRides(50))
  await run('faceLocked', () => sweepAllOverdueFaceVerification(100))
  await run('stuck', () => sweepStuckRides(300))
  await run('driverCancels', () => sweepDriverCancels(50))
  // Prepayments captured but never tied to a ride (lib/prepay).
  await run('orphanPrepayments', async () => { const o = await sweepOrphanPrepayments(50); return (o.walletRefunded || 0) + (o.onlineRefunded || 0) + (o.linked || 0) })
  await run('staleOffline', () => sweepStaleOnlineDrivers(200))
  await run('settlementsResumed', () => sweepUnfinishedSettlements(25))
  const reqIds = sp.get('requestIds')
  await run('deletionsApproved', () => sweepDueDeletions(20, new Date(), reqIds !== null ? { ids: reqIds.split(',').map(x => x.trim()) } : {}))
  return NextResponse.json({ success: true, ...out })
}
