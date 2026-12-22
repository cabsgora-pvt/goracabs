export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import SOSContact from '@/models/SOSContact'
import { requireActiveRider, activeDenied } from '@/lib/auth'
import { markRideCheckCapable } from '@/lib/ride-check'
import { withCors, corsOptions } from '@/lib/cors'
import { autoShareMode, AUTO_SHARE_MODES } from '@/lib/ride-safety-rules'
import { tripShareSmsReady, TRIP_SHARE_MAX_CONTACTS } from '@/lib/trip-share'

export async function OPTIONS() { return corsOptions() }

// "Share my rides automatically" (lib/trip-share), the rider's own setting.
//
// GET → { mode: 'off' | 'always' | 'night', smsReady, contacts }
//   smsReady: Gora texts the contacts itself (the ride-share SMS template is
//   set up); false = the app offers a one-tap share when the ride starts.
//   contacts: how many emergency contacts the rider has (at most 5 are used).
// POST { mode } → { success, mode, smsReady, contacts } · 400 INVALID_MODE
async function view(riderId: string, mode: string) {
  const [smsReady, contacts] = await Promise.all([
    tripShareSmsReady().catch(() => false),
    SOSContact.countDocuments({ addedBy: 'user', ownerId: riderId, isActive: true }),
  ])
  return { mode: autoShareMode(mode), smsReady, contacts: Math.min(contacts, TRIP_SHARE_MAX_CONTACTS) }
}

export async function GET(req: NextRequest) {
  try {
    const a = await requireActiveRider(req); if (!a.ok) return activeDenied(a)
    await connectDB()
    // Only rider apps 1.8.3+ have this screen, and they show RideCheck (lib/ride-check).
    await markRideCheckCapable(a.id)
    const u: any = await User.findById(a.id).select('autoShareRides').lean()
    return withCors(await view(a.id, u?.autoShareRides))
  } catch (e: any) {
    console.error('[api/user/auto-share]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}

export async function POST(req: NextRequest) {
  try {
    const a = await requireActiveRider(req); if (!a.ok) return activeDenied(a)
    const b: any = await req.json().catch(() => ({}))
    const mode = String(b?.mode ?? '')
    if (!(AUTO_SHARE_MODES as readonly string[]).includes(mode)) {
      return withCors({ error: `mode must be one of ${AUTO_SHARE_MODES.join(', ')}`, code: 'INVALID_MODE' }, 400)
    }
    await connectDB()
    await User.updateOne({ _id: a.id }, mode === 'off' ? { $unset: { autoShareRides: 1 } } : { $set: { autoShareRides: mode } })
    return withCors({ success: true, ...(await view(a.id, mode)) })
  } catch (e: any) {
    console.error('[api/user/auto-share]', e)
    return withCors({ error: 'Server error' }, 500)
  }
}
