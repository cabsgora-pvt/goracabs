export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import User from '@/models/User'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { DRIVER_RIDE_FIELDS as HISTORY_FIELDS } from '@/lib/driver-ride-fields'

export async function OPTIONS() { return corsOptions() }

const HISTORY_MAX_LIMIT = 50

/** 'YYYY-MM-DD' (an IST day) → the UTC instant it starts; null if malformed. */
function istDayStart(s: string | null): Date | null {
  if (!s || !/^\d{4}-\d{2}-\d{2}$/.test(s)) return null
  const t = Date.parse(`${s}T00:00:00+05:30`)
  return Number.isFinite(t) ? new Date(t) : null
}

// GET ?page=1&limit=50[&status=completed|cancelled][&from=YYYY-MM-DD&to=YYYY-MM-DD]
// → completed/cancelled rides of the authenticated driver, newest first,
// paginated (limit ≤ 50, default 50). status narrows to one of the two;
// from/to (IST days, inclusive) narrow by when the ride was booked.
// → { rides, page, limit, hasMore }
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const sp = new URL(req.url).searchParams
    const page = Math.max(1, Math.min(1000, parseInt(sp.get('page') || '1', 10) || 1))
    const limit = Math.max(1, Math.min(HISTORY_MAX_LIMIT, parseInt(sp.get('limit') || String(HISTORY_MAX_LIMIT), 10) || HISTORY_MAX_LIMIT))
    const status = sp.get('status')
    const statuses = status === 'completed' || status === 'cancelled' ? [status] : ['completed', 'cancelled']

    const q: any = { driverId: payload.id, status: { $in: statuses } }
    const from = istDayStart(sp.get('from')), toStart = istDayStart(sp.get('to'))
    if (from || toStart) {
      q.createdAt = {}
      if (from) q.createdAt.$gte = from
      if (toStart) q.createdAt.$lt = new Date(toStart.getTime() + 24 * 60 * 60 * 1000)
    }

    await connectDB()
    const rows = await Ride.find(q).sort({ createdAt: -1 }).skip((page - 1) * limit).limit(limit + 1).select(HISTORY_FIELDS).lean() as any[]
    const hasMore = rows.length > limit
    const rides = rows.slice(0, limit)

    // The rider's profile photo isn't snapshotted on the ride; one batched
    // lookup for the page (no per-ride query).
    const riderIds = Array.from(new Set(rides.map(r => r.riderId).filter(Boolean).map(String)))
    const riders = riderIds.length
      ? await User.find({ _id: { $in: riderIds } }).select('profilePicUrl').lean() as any[]
      : []
    const picById = new Map<string, string>(riders.map(u => [String(u._id), u.profilePicUrl || '']))
    const hydrated = rides.map(({ riderId, ...r }) => ({
      ...r,
      riderProfilePicUrl: riderId ? (picById.get(String(riderId)) || '') : '',
    }))

    return withCors({ rides: hydrated, page, limit, hasMore })
  } catch (e: any) {
    console.error('[api/rides/driver/history]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
