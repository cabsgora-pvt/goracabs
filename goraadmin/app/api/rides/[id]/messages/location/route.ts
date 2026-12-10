export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import { withCors, corsOptions } from '@/lib/cors'
import { limitHit } from '@/lib/rate-limit'
import Ride from '@/models/Ride'
import { RideActor } from '@/lib/ride-view'
import {
  CHAT_RATE, LIVE_LOCATION_MS, LOCATION_PUSH, LOCATION_RATE, LOCATION_STATUSES,
  appendChatMessage, chatView, chatWriteRefusal, loadChatRide, locationText, notifyChat, readPoint,
} from '@/lib/ride-chat'

export async function OPTIONS() {
  return corsOptions()
}

// The rider's LIVE LOCATION in the ride chat, so a driver who went to the
// wrong place can find them. Rider only, and for the pickup only (the ride
// accepted or the driver arrived): it stops when the ride starts, when the
// rider stops it, or after 30 min. It is a chat message (kind 'location'); it
// does not move the booked pickup point or change the fare.
//
// POST   { lat, lng, accuracy? } → a new share: a message in the chat (and a
//        push to the driver). A share still live is ended first.
//        → { success, messages, share: { id, liveUntil } }
// PATCH  { id, lat, lng, accuracy? } → the share's newest fix (sent by the app
//        every ~10 s while it is open). → { success, live, locAt, liveUntil }
//        409 LOCATION_ENDED once it has stopped, LOCATION_CLOSED after pickup.
// DELETE → stops the rider's share. → { success, messages }

const PICKUP_ONLY = 'Live location is for the pickup only — your ride has started.'

async function riderChat(req: NextRequest, id: string):
  Promise<{ res: Response; ride?: undefined; actor?: undefined } | { res?: undefined; ride: any; actor: RideActor }> {
  await connectDB()
  const r = await loadChatRide(req, id)
  if (r.res) return { res: r.res }
  if (r.actor.role === 'driver') {
    return { res: withCors({ error: 'Only the rider can share their live location', code: 'RIDER_ONLY' }, 403) }
  }
  return { ride: r.ride, actor: r.actor }
}

/** Ends every share of the rider's still running in this ride. */
async function endShares(rideId: string) {
  await Ride.updateOne(
    { _id: rideId },
    { $set: { 'messages.$[m].ended': true } },
    { arrayFilters: [{ 'm.kind': 'location', 'm.sender': 'user', 'm.ended': { $ne: true } }] },
  )
}

export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const body = await req.json().catch(() => ({}))
    const r = await riderChat(req, params.id)
    if (r.res) return r.res
    const refused = chatWriteRefusal(r.ride, r.actor)
    if (refused) return refused
    if (!LOCATION_STATUSES.includes(r.ride.status)) {
      return withCors({ error: PICKUP_ONLY, code: 'LOCATION_CLOSED' }, 409)
    }
    const point = readPoint(body)
    if (!point) return withCors({ error: 'Your location is not available', code: 'BAD_LOCATION' }, 400)
    // It is a chat message: the chat's own limit.
    if (!(await limitHit(`chat:user:${r.actor.id}`, CHAT_RATE.LIMIT, CHAT_RATE.WINDOW_MS))) {
      return withCors({ error: 'You are sending messages too fast. Please wait a moment.', code: 'RATE_LIMITED' }, 429)
    }
    await endShares(params.id)
    const now = new Date()
    const id = new mongoose.Types.ObjectId()
    const liveUntil = new Date(now.getTime() + LIVE_LOCATION_MS)
    const msg = {
      _id: id, sender: 'user', kind: 'location', text: locationText(point.lat, point.lng),
      ...point, locAt: now, liveUntil, createdAt: now,
    }
    const ride = await appendChatMessage(params.id, msg)
    if (!ride) return withCors({ error: 'Ride not found' }, 404)
    notifyChat(ride, params.id, 'user', LOCATION_PUSH)
    return withCors({ success: true, messages: chatView(ride.messages, ride.status), share: { id: String(id), liveUntil } })
  } catch (error: any) {
    console.error('[api/rides/[id]/messages/location]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}

export async function PATCH(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const body = await req.json().catch(() => ({}))
    const r = await riderChat(req, params.id)
    if (r.res) return r.res
    if (r.actor.role === 'admin') return withCors({ error: 'Admins can read this chat but not write in it' }, 403)
    const point = readPoint(body)
    if (!point) return withCors({ error: 'Your location is not available', code: 'BAD_LOCATION' }, 400)
    if (!mongoose.isValidObjectId(body?.id)) return withCors({ error: 'Which live location?', code: 'LOCATION_ENDED' }, 409)
    if (!LOCATION_STATUSES.includes(r.ride.status)) {
      return withCors({ error: PICKUP_ONLY, code: 'LOCATION_CLOSED' }, 409)
    }
    if (!(await limitHit(`chat-loc:${r.actor.id}`, LOCATION_RATE.LIMIT, LOCATION_RATE.WINDOW_MS))) {
      return withCors({ error: 'Too many location updates', code: 'RATE_LIMITED' }, 429)
    }
    const now = new Date()
    // One write that checks it all at once: still the pickup, and this share
    // still running (not stopped, not replaced, not past its time).
    const res = await Ride.updateOne(
      {
        _id: params.id,
        status: { $in: LOCATION_STATUSES },
        messages: {
          $elemMatch: {
            _id: new mongoose.Types.ObjectId(String(body.id)), kind: 'location', sender: 'user',
            ended: { $ne: true }, liveUntil: { $gt: now },
          },
        },
      },
      {
        $set: {
          'messages.$.lat': point.lat,
          'messages.$.lng': point.lng,
          'messages.$.accuracy': point.accuracy ?? null,
          'messages.$.locAt': now,
          'messages.$.text': locationText(point.lat, point.lng),
        },
      },
    )
    if (!res.matchedCount) {
      const ride: any = await Ride.findById(params.id).select('status').lean()
      if (ride && !LOCATION_STATUSES.includes(ride.status)) return withCors({ error: PICKUP_ONLY, code: 'LOCATION_CLOSED' }, 409)
      return withCors({ error: 'This live location has ended', code: 'LOCATION_ENDED' }, 409)
    }
    const m = (r.ride.messages || []).find((x: any) => String(x._id) === String(body.id))
    return withCors({ success: true, live: true, locAt: now, liveUntil: m?.liveUntil ?? null })
  } catch (error: any) {
    console.error('[api/rides/[id]/messages/location]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const r = await riderChat(req, params.id)
    if (r.res) return r.res
    if (r.actor.role === 'admin') return withCors({ error: 'Admins can read this chat but not write in it' }, 403)
    await endShares(params.id)
    const ride: any = await Ride.findById(params.id).select('messages status').lean()
    return withCors({ success: true, messages: chatView(ride?.messages, ride?.status) })
  } catch (error: any) {
    console.error('[api/rides/[id]/messages/location]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
