export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { CHAT_RATE, appendChatMessage, chatView, chatWriteRefusal, loadChatRide, notifyChat, senderOf } from '@/lib/ride-chat'

export async function OPTIONS() {
  return corsOptions()
}

// In-ride chat. Only the ride's rider, its assigned driver, or an admin (read
// only) may use it. The sender is taken from the TOKEN — a body `sender` is
// ignored — so neither side can write as the other.
// GET  → { messages: [{ sender, text, createdAt, kind?, audio?, durationMs? }] }
//        (a voice message — POST ./voice — has kind 'voice', its private
//        audio URL and a text line for apps that cannot play it; a live
//        location — ./location — has kind 'location', lat/lng/locAt/liveUntil
//        and `live`, worked out here)
// POST { text } → appends a message as 'user' (rider token) or 'driver'.

export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    await connectDB()
    const r = await loadChatRide(req, params.id)
    if (r.res) return r.res
    return withCors({ messages: chatView(r.ride.messages, r.ride.status) })
  } catch (error: any) {
    console.error('[api/rides/[id]/messages]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}

export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const { text } = await req.json().catch(() => ({}))
    if (!text || !text.toString().trim()) return withCors({ error: 'text is required' }, 400)
    await connectDB()
    const r = await loadChatRide(req, params.id)
    if (r.res) return r.res
    const refused = chatWriteRefusal(r.ride, r.actor)
    if (refused) return refused
    const sender = senderOf(r.actor)
    if (!(await limitHit(`chat:${sender}:${r.actor.id}`, CHAT_RATE.LIMIT, CHAT_RATE.WINDOW_MS))) {
      return withCors({ error: 'You are sending messages too fast. Please wait a moment.', code: 'RATE_LIMITED' }, 429)
    }
    const msg = { sender, text: text.toString().trim().slice(0, 1000), createdAt: new Date() }
    const ride = await appendChatMessage(params.id, msg)
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    notifyChat(ride, params.id, sender, msg.text)
    return withCors({ success: true, messages: chatView(ride.messages, ride.status) })
  } catch (error: any) {
    console.error('[api/rides/[id]/messages]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
