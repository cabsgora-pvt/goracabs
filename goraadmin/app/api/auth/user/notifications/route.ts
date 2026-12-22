export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import PushNotification from '@/models/PushNotification'
import SupportTicket from '@/models/SupportTicket'
import { STAFF_TICKET_CATEGORIES } from '@/lib/support-ticket-view'
import { SENT_ONLY, sweepDueNotifications } from '@/lib/notifications'
import { requireAuth, isAdminPayload, riderSessionLive } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() { return corsOptions() }

// GET → the rider's notification feed: broadcasts to everyone / all riders, and
// ones sent to this rider by name. Newest first.
export async function GET(req: NextRequest) {
  try {
    const p: any = requireAuth(req)
    if (!p?.id || isAdminPayload(p) || p.type === 'driver') return withCors({ error: 'Unauthorized' }, 401)
    if (!(await riderSessionLive(p))) return withCors({ error: 'Unauthorized' }, 401)   // logged out / revoked
    await connectDB()
    sweepDueNotifications()
    let rows: any[] = await PushNotification.find({
      ...SENT_ONLY,
      $or: [{ target: 'all' }, { target: 'riders' }, { target: 'specific', targetUserId: String(p.id) }, { target: 'zone_riders', targetUserIds: String(p.id) }],
    }).sort({ sentAt: -1 }).limit(50).lean()
    // R3: an admin reply on a ticket the system opened for staff (sent to the
    // rider before that stopped) is a staff note — not shown in the feed.
    const replyTickets = rows.filter(n => n.source === 'support_reply' && mongoose.isValidObjectId(String(n.ticketId || ''))).map(n => String(n.ticketId))
    if (replyTickets.length) {
      const staff = new Set((await SupportTicket.find({
        _id: { $in: replyTickets }, $or: [{ staffOnly: true }, { category: { $in: STAFF_TICKET_CATEGORIES } }],
      }).select('_id').lean()).map((t: any) => String(t._id)))
      if (staff.size) rows = rows.filter(n => !(n.source === 'support_reply' && staff.has(String(n.ticketId))))
    }
    return withCors({
      notifications: rows.map(n => ({
        id: String(n._id),
        title: n.title || '',
        body: n.message || '',
        imageUrl: n.imageUrl || '',
        sentAt: n.sentAt || n.createdAt || null,
        type: n.target === 'specific' ? 'personal' : 'broadcast',
      })),
    })
  } catch (e: any) {
    console.error('[api/auth/user/notifications]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
