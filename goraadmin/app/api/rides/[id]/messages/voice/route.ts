export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { writeFile, mkdir } from 'fs/promises'
import path from 'path'
import crypto from 'crypto'
import { connectDB } from '@/lib/mongodb'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import { PRIVATE_DIR, PRIVATE_PREFIX } from '@/lib/private-files'
import Upload from '@/models/Upload'
import {
  CHAT_RATE, VOICE_MAX_BYTES, VOICE_MAX_MS, VOICE_MIN_MS, VOICE_RATE, VOICE_SLACK_MS, VOICE_TEXT,
  appendChatMessage, chatView, chatWriteRefusal, isM4a, loadChatRide, m4aDurationMs, notifyChat, senderOf,
} from '@/lib/ride-chat'

export async function OPTIONS() {
  return corsOptions()
}

// POST multipart { file: <.m4a>, durationMs? } — a voice message in the
// ride's chat, from its rider or its driver while the ride is live (the same
// rules as a text message: ./route.ts).
//   • The file must be MPEG-4 audio (checked by content), at most 1.5 MB and
//     60 s long — the length is read from the file; the app's durationMs is
//     used only when the file does not say.
//   • It is stored as a PRIVATE file (/api/files/<name>.m4a): only this ride's
//     rider and driver, and admins, can play it (app/api/files/[name]).
//   • The message also carries the text '🎤 Voice message', which is what an
//     app that predates voice shows, and what the push says.
// → { success, messages } like a text message.
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const len = Number(req.headers.get('content-length') || 0)
    if (len && len > VOICE_MAX_BYTES + 64 * 1024) return withCors({ error: 'Voice message is too large', code: 'VOICE_TOO_LARGE' }, 413)

    await connectDB()
    const r = await loadChatRide(req, params.id)
    if (r.res) return r.res
    const refused = chatWriteRefusal(r.ride, r.actor)
    if (refused) return refused
    const sender = senderOf(r.actor)

    let form: FormData
    try { form = await req.formData() } catch { return withCors({ error: 'No voice message sent' }, 400) }
    const file = form.get('file')
    if (!file || typeof file === 'string' || !file.size) return withCors({ error: 'No voice message sent' }, 400)
    if (file.size > VOICE_MAX_BYTES) return withCors({ error: 'Voice message is too large', code: 'VOICE_TOO_LARGE' }, 413)
    const buf = Buffer.from(await file.arrayBuffer())
    if (buf.length > VOICE_MAX_BYTES) return withCors({ error: 'Voice message is too large', code: 'VOICE_TOO_LARGE' }, 413)
    if (!isM4a(buf)) return withCors({ error: 'Not a voice recording', code: 'VOICE_BAD_FILE' }, 400)

    const fromFile = m4aDurationMs(buf)
    const fromApp = Number(form.get('durationMs'))
    const durationMs = fromFile ?? (Number.isFinite(fromApp) ? Math.round(fromApp) : NaN)
    if (!Number.isFinite(durationMs) || durationMs < VOICE_MIN_MS) {
      return withCors({ error: 'Voice message is too short', code: 'VOICE_TOO_SHORT' }, 400)
    }
    if (durationMs > VOICE_MAX_MS + VOICE_SLACK_MS) {
      return withCors({ error: 'Voice message is too long (60 seconds at most)', code: 'VOICE_TOO_LONG' }, 400)
    }

    // The chat's own limit (text and voice together), then one for files.
    if (!(await limitHit(`chat:${sender}:${r.actor.id}`, CHAT_RATE.LIMIT, CHAT_RATE.WINDOW_MS))) {
      return withCors({ error: 'You are sending messages too fast. Please wait a moment.', code: 'RATE_LIMITED' }, 429)
    }
    if (!(await limitHit(`chat-voice:${sender}:${r.actor.id}`, VOICE_RATE.LIMIT, VOICE_RATE.WINDOW_MS))) {
      return withCors({ error: 'Too many voice messages. Please type instead for a while.', code: 'RATE_LIMITED' }, 429)
    }

    const name = `${Date.now()}-${crypto.randomBytes(6).toString('hex')}.m4a`
    await mkdir(PRIVATE_DIR(), { recursive: true })
    await writeFile(path.join(PRIVATE_DIR(), name), buf)
    await Upload.create({
      name, ownerType: r.actor.role, ownerId: r.actor.id, private: true,
      purpose: 'chat_voice', rideId: String(params.id), mime: 'audio/mp4', size: buf.length,
    })

    const msg = {
      sender, kind: 'voice', text: VOICE_TEXT, audio: PRIVATE_PREFIX + name,
      durationMs: Math.min(durationMs, VOICE_MAX_MS), createdAt: new Date(),
    }
    const ride = await appendChatMessage(params.id, msg)
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    notifyChat(ride, params.id, sender, VOICE_TEXT)
    return withCors({ success: true, messages: chatView(ride.messages, ride.status) })
  } catch (error: any) {
    console.error('[api/rides/[id]/messages/voice]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
