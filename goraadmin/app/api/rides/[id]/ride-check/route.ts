export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import { rideActor } from '@/lib/ride-view'
import { withCors, corsOptions } from '@/lib/cors'
import { answerRideCheck } from '@/lib/ride-check'

export async function OPTIONS() { return corsOptions() }

// POST /api/rides/{id}/ride-check — RideCheck answer (lib/ride-check), from
// the ride's RIDER (rider token) or its assigned DRIVER (driver token):
//   { checkId, answer: 'ok' | 'help' }
//   ← 200 { success: true, check: { id, kind, answer } }
//   ← 400 INVALID_ANSWER · 403 NOT_PARTICIPANT · 404 CHECK_NOT_FOUND
// 'ok' closes the question for that side; 'help' is final and flags the ride
// for admin review with a high-priority ticket (the app also opens its SOS
// screen). Each app finds its pending question on GET /rides/{id} → rideCheck.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Ride not found' }, 404)
    const b: any = await req.json().catch(() => ({}))
    const answer = String(b?.answer || '')
    if (answer !== 'ok' && answer !== 'help') return withCors({ error: "answer must be 'ok' or 'help'", code: 'INVALID_ANSWER' }, 400)
    const checkId = String(b?.checkId || '')
    await connectDB()
    const ride: any = await Ride.findById(params.id).select('riderId driverId').lean()
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    const who = await rideActor(req, ride)
    if ('status' in who) return withCors({ error: who.error, code: who.code }, who.status)
    if (who.actor.role === 'admin') return withCors({ error: 'Only the rider or the driver answers', code: 'NOT_PARTICIPANT' }, 403)
    const out = await answerRideCheck(params.id, checkId, who.actor.role, answer)
    if (!out.ok) return withCors({ error: out.error, code: out.code }, out.status)
    return withCors({ success: true, check: out.check })
  } catch (e: any) {
    console.error('[api/rides/[id]/ride-check]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
