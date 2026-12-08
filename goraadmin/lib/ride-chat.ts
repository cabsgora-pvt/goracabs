import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import { withCors } from '@/lib/cors'
import { pushToUserAsync, pushToDriverAsync } from '@/lib/push'
import { rideActor, RideActor } from '@/lib/ride-view'

// ─────────────────────────────────────────────────────────────────────────────
// In-ride chat (rider ↔ driver), shared by POST /rides/:id/messages (text) and
// POST /rides/:id/messages/voice (a recorded voice message).
// Only the ride's rider, its assigned driver, or an admin (read only) may use
// it; the sender always comes from the token.
// ─────────────────────────────────────────────────────────────────────────────

export const CHAT_STATUSES = ['accepted', 'arrived', 'ongoing']
/** Messages per minute per sender account (each one is a push to the other side). Text and voice together. */
export const CHAT_RATE = { LIMIT: 20, WINDOW_MS: 60_000 }
/** Voice messages per hour per sender account (each one is a file on disk). */
export const VOICE_RATE = { LIMIT: 40, WINDOW_MS: 3_600_000 }
/** A voice message: at most 60 s (a little slack for the encoder) and 1.5 MB (AAC 60 s is ~0.5 MB). */
export const VOICE_MAX_MS = 60_000
export const VOICE_SLACK_MS = 2_000
export const VOICE_MIN_MS = 500
export const VOICE_MAX_BYTES = 1_500_000
/** What a voice message says to an app that cannot play it, and in the push. */
export const VOICE_TEXT = '🎤 Voice message'

export type ChatSender = 'user' | 'driver'

export async function loadChatRide(req: NextRequest, id: string):
  Promise<{ res: Response; ride?: undefined; actor?: undefined } | { res?: undefined; ride: any; actor: RideActor }> {
  if (!mongoose.isValidObjectId(id)) return { res: withCors({ error: 'Ride not found' }, 404) }
  const ride: any = await Ride.findById(id).select('messages riderId driverId riderName driverName status').lean()
  if (!ride) return { res: withCors({ error: 'Ride not found' }, 404) }
  const who = rideActor(req, ride)
  if (!('actor' in who)) return { res: withCors({ error: who.error, code: who.code }, who.status) }
  return { ride, actor: who.actor }
}

/** Why this actor may not write in this ride's chat now, or null. */
export function chatWriteRefusal(ride: any, actor: RideActor): Response | null {
  if (actor.role === 'admin') return withCors({ error: 'Admins can read this chat but not write in it' }, 403)
  if (!CHAT_STATUSES.includes(ride.status)) return withCors({ error: 'Chat is closed for this ride', code: 'CHAT_CLOSED' }, 409)
  return null
}

export function senderOf(actor: RideActor): ChatSender {
  return actor.role === 'driver' ? 'driver' : 'user'
}

/** Appends [msg] (keeping the last 500) and returns the ride's messages. */
export async function appendChatMessage(rideId: string, msg: Record<string, any>) {
  return await Ride.findByIdAndUpdate(
    rideId,
    { $push: { messages: { $each: [msg], $slice: -500 } } },
    { new: true }
  ).select('messages riderId driverId riderName driverName').lean() as any
}

/**
 * Chat is poll-based on both sides, so without this a message is only seen
 * if the other party happens to have the chat screen open.
 */
export function notifyChat(ride: any, rideId: string, sender: ChatSender, body: string) {
  if (sender === 'user') {
    pushToDriverAsync(ride.driverId, {
      title: ride.riderName || 'Rider',
      body,
      channelId: 'ride_chat',
      data: { type: 'ride_message', rideId: String(rideId), sender: 'user' },
    })
  } else {
    pushToUserAsync(ride.riderId, {
      title: ride.driverName || 'Driver',
      body,
      channelId: 'ride_chat',
      data: { type: 'ride_message', rideId: String(rideId), sender: 'driver' },
    })
  }
}

/**
 * Is [b] an MPEG-4 audio file (what both apps record: AAC in .m4a)? Judged by
 * its content — an 'ftyp' box at the start — never by its name or
 * Content-Type, so nothing else (HTML, SVG, a script) can be stored as one.
 */
export function isM4a(b: Buffer): boolean {
  if (b.length < 12 || b.subarray(4, 8).toString('latin1') !== 'ftyp') return false
  const size = b.readUInt32BE(0)
  return size >= 8 && size <= 256
}

/**
 * The length of an MPEG-4 file in ms, from its movie header ('mvhd': timescale
 * and duration), or null when there is none or it makes no sense. Android
 * writes the header at the end of the file, so the whole buffer is searched.
 */
export function m4aDurationMs(b: Buffer): number | null {
  let from = 0
  for (;;) {
    const i = b.indexOf('mvhd', from, 'latin1')
    if (i < 4) {
      if (i < 0) return null
      from = i + 4
      continue
    }
    const version = b[i + 4]
    let timescale: number, duration: number
    if (version === 0 && i + 24 <= b.length) {
      timescale = b.readUInt32BE(i + 16)
      duration = b.readUInt32BE(i + 20)
    } else if (version === 1 && i + 36 <= b.length) {
      timescale = b.readUInt32BE(i + 24)
      duration = Number(b.readBigUInt64BE(i + 28))
    } else {
      from = i + 4
      continue
    }
    if (!timescale || !Number.isFinite(duration)) return null
    return Math.round((duration * 1000) / timescale)
  }
}
