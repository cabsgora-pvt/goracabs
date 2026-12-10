export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { cancelFeePlan } from '@/lib/cancel-fee'
import { withCors, corsOptions } from '@/lib/cors'
import { guardRideActor } from '@/lib/admin-guard'
import { faresPolicy } from '@/lib/fares-policy'
import { driverLateness, LATENESS_FIELDS } from '@/lib/driver-late'

export async function OPTIONS() { return corsOptions() }

// GET → what cancelling THIS ride right now would cost the rider, using the
// exact same rule POST /cancel applies (see that file) — so the rider sees it
// before they commit to cancelling, not only after in the response.
// ← { fee, appliesNow, configured, chargedFrom,
//     waived?: 'free_window' | 'driver_late'   (no fee although one is set)
//     freeUntil?: ISO                          (free_window: free until then)
//     lateAt?: ISO }                           (accepted ride, fee applies now:
//                                               cancelling is free from then on
//                                               if the driver has not arrived)
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    await connectDB()
    const ride: any = await Ride.findById(params.id).select(`riderId service prepaidAmount zoneId vehicleType ${LATENESS_FIELDS}`).lean()
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    const denied = guardRideActor(req, ride)
    if (denied) {
      const j: any = await denied.json()
      return withCors(denied.status === 403 ? { ...j, code: 'NOT_PARTICIPANT' } : j, denied.status)
    }

    // fee = what will ACTUALLY be taken (prepayment, or wallet while the
    // admin's switch is on); configured = the zone / vehicle fee, else the
    // service's. Same rule as the cancel itself (lib/cancel-fee), so what the
    // rider sees is what happens.
    const now = new Date()
    const plan = await cancelFeePlan(ride, 'rider', now)
    const fee = plan.prepaidPart + plan.walletPart
    const extra: any = {}
    if (plan.waived) extra.waived = plan.waived
    if (plan.waived === 'free_window' && ride.acceptedAt) {
      extra.freeUntil = new Date(new Date(ride.acceptedAt).getTime() + (await faresPolicy()).freeCancelSeconds * 1000).toISOString()
    }
    if (!plan.waived && ride.status === 'accepted' && plan.configured > 0) {
      const l = await driverLateness(ride, now)
      if (l.lateAt) extra.lateAt = l.lateAt.toISOString()
    }
    return withCors({ fee, appliesNow: fee > 0, configured: plan.configured, chargedFrom: plan.chargedFrom, ...extra })
  } catch (e: any) {
    console.error('[api/rides/[id]/cancel-fee]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
