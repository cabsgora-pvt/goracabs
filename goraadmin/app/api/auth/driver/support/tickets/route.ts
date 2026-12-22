export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import SupportTicket from '@/models/SupportTicket'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cleanTicketAttachments } from '@/lib/support-attachments'
import { NOT_STAFF_TICKET, driverTicketView } from '@/lib/support-ticket-view'

export async function OPTIONS() { return corsOptions() }

// GET → driver's own tickets. Not tickets a RIDER raised that name this
// driver (a lost-item report, lib/lost-item: role 'user' with driverId) — those
// are answered on the ride (/rides/:id/lost-item) and stay the rider's —
// nor a ticket the system opened for staff, nor the system's notes (R3).
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()
    const tickets = await SupportTicket.find({ driverId: payload.id, role: { $ne: 'user' } }).and([NOT_STAFF_TICKET]).sort({ updatedAt: -1 }).limit(50).lean()
    return withCors({ tickets: tickets.map(driverTicketView) })
  } catch (e: any) {
    console.error('[api/auth/driver/support/tickets]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}

// POST → create a ticket  body: { subject, category?, message, attachments? }
//   attachments: up to 3 images this driver uploaded (POST /api/upload
//   private=1 purpose=support) — lib/support-attachments.
export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    const { subject, category, message, attachments } = await req.json()
    if (!subject || !message) return withCors({ error: 'Subject and message are required' }, 400)

    await connectDB()
    const att = await cleanTicketAttachments(attachments, { type: 'driver', id: String(payload.id) })
    if ('error' in att) return withCors({ error: att.error, code: 'INVALID_ATTACHMENTS' }, 400)
    const driver: any = await Driver.findById(payload.id).select('name phone zoneName').lean()

    const ticket = await SupportTicket.create({
      driverId: payload.id,
      role: 'driver',
      userName: driver?.name || 'Driver',
      driverPhone: driver?.phone || '',
      zoneName: driver?.zoneName || '',
      subject,
      category: category || 'general',
      status: 'open',
      messages: [{ sender: 'driver', message, sentAt: new Date() }],
      ...(att.urls.length ? { attachments: att.urls } : {}),
    })
    return withCors({ success: true, ticket })
  } catch (e: any) {
    console.error('[api/auth/driver/support/tickets]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
