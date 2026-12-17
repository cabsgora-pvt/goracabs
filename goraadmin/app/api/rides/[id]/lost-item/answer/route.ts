export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import { requireActiveDriver, activeDenied } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { answerLostItem, lostItemView } from '@/lib/lost-item'

export async function OPTIONS() { return corsOptions() }

// POST /api/rides/{id}/lost-item/answer — driver token (the driver the
// rider's lost-item report was sent to; lib/lost-item).
// body: { answer: 'found' | 'not_found', note? (≤ 300) }
//   → 200 { success, changed, lostItem } — changed=false: the same answer and
//     note were already given (nothing re-sent). Otherwise the ticket gets the
//     answer and a message, and the rider is pushed.
//   → 4xx { error, code }: LOST_BAD_ANSWER, LOST_NOTE_TOO_LONG, LOST_NOT_FOUND (no report
//     for this ride to this driver), LOST_REPORT_CLOSED, RATE_LIMITED.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const act = await requireActiveDriver(req)
    if (!act.ok) return activeDenied(act)
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'No lost item report for this ride', code: 'LOST_NOT_FOUND' }, 404)
    const b = await req.json().catch(() => ({}))
    if (!(await limitHit(`lost-item-answer:driver:${act.id}`, 10, 10 * 60_000))) {
      return withCors({ error: 'Too many answers. Please wait a few minutes.', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const r = await answerLostItem({ rideId: params.id, driverId: act.id, answer: b?.answer, note: b?.note })
    if (!r.ok) return withCors({ error: r.error, code: r.code }, r.status)
    return withCors({ success: true, changed: r.changed, lostItem: lostItemView(r.ticket, 'driver') })
  } catch (err) {
    console.error('[api/rides/[id]/lost-item/answer]', err)
    return withCors({ error: 'Server error' }, 500)
  }
}
