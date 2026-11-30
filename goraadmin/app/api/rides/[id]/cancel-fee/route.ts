export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { cancelFeePlan } from '@/lib/cancel-fee'
import { withCors, corsOptions } from '@/lib/cors'
import { guardRideActor } from '@/lib/admin-guard'

export async function OPTIONS() { return corsOptions() }

// GET → what cancelling THIS ride right now would cost the rider, using the
// exact same rule POST /cancel applies (see that file) — so the rider sees it
// before they commit to cancelling, not only after in the response.
export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    await connectDB()
    const ride: any = await Ride.findById(params.id).select('riderId driverId service status prepaidAmount zoneId vehicleType').lean()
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
    const plan = await cancelFeePlan(ride, 'rider')
    const fee = plan.prepaidPart + plan.walletPart
    return withCors({ fee, appliesNow: fee > 0, configured: plan.configured, chargedFrom: plan.chargedFrom })
  } catch (e: any) {
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
