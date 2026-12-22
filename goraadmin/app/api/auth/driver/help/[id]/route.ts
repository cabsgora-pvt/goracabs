export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import HelpRequest from '@/models/HelpRequest'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { pushToDriverAsync } from '@/lib/push'
import { crowKm } from '@/lib/eta'
import { helpSettings, completeHelp, helpView, notifyNearby } from '@/lib/driver-help'
import { driverMsg, helpTypeRef } from '@/lib/driver-i18n'

export async function OPTIONS() { return corsOptions() }

// Batch D15. POST { action } on one help request (lib/driver-help):
//   accept   a nearby captain takes it (open → accepted; not your own; within range)
//   decline  hide it from me
//   withdraw the helper backs out (accepted → open again, others are told)
//   cancel   the asker calls it off (open / accepted → cancelled; no fee)
//   done     the ASKER confirms they were helped (accepted → done; the fee moves)
export async function POST(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    if (!mongoose.isValidObjectId(params.id)) return withCors({ error: 'Request not found' }, 404)
    await connectDB()
    const me = String(auth.id)
    const meId = new mongoose.Types.ObjectId(me)
    const action = String((await req.json().catch(() => ({})))?.action || '')
    const now = new Date()
    const h0: any = await HelpRequest.findById(params.id).lean()
    if (!h0) return withCors({ error: 'Request not found' }, 404)

    if (action === 'accept') {
      if (String(h0.driverId) === me) return withCors({ error: 'This is your own request', code: 'OWN_REQUEST' }, 409)
      const d: any = await Driver.findById(me).select('name phone status isOnline currentLat currentLng isDemo').lean()
      if (!d || d.status !== 'approved') return withCors({ error: 'Your account is not approved yet', code: 'NOT_APPROVED' }, 403)
      if ((d.isDemo === true) !== (h0.isDemo === true)) return withCors({ error: 'Request not found' }, 404)
      const busy = await HelpRequest.exists({ helperId: meId, status: 'accepted' })
      if (busy) return withCors({ error: 'You are already helping a captain. Finish that first.', code: 'ALREADY_HELPING' }, 409)
      const s = await helpSettings()
      if (d.currentLat != null && typeof h0.lat === 'number' && crowKm({ lat: d.currentLat, lng: d.currentLng }, { lat: h0.lat, lng: h0.lng }) > s.radiusKm * 1.5) {
        return withCors({ error: 'You are too far from this captain to help.', code: 'TOO_FAR' }, 409)
      }
      const h: any = await HelpRequest.findOneAndUpdate(
        { _id: h0._id, status: 'open', expiresAt: { $gt: now } },
        { $set: { status: 'accepted', helperId: meId, helperName: d.name || '', helperPhone: d.phone || '', acceptedAt: now } },
        { returnDocument: 'after' },
      ).lean()
      if (!h) return withCors({ error: 'Another captain is already helping, or the request was closed.', code: 'HELP_TAKEN' }, 409)
      const name = String(d.name || '').trim()
      pushToDriverAsync(h.driverId, driverMsg(
        { key: 'help.accepted.title' },
        name ? { key: 'help.accepted.body', params: { name, type: helpTypeRef(h.type) } } : { key: 'help.accepted.bodyNoName', params: { type: helpTypeRef(h.type) } },
        { channelId: 'ride_updates', data: { type: 'help_accepted', helpId: String(h._id) } },
      ))
      return withCors({ success: true, request: helpView(h, me) })
    }

    if (action === 'decline') {
      await HelpRequest.updateOne({ _id: h0._id }, { $addToSet: { declinedBy: me } })
      return withCors({ success: true })
    }

    if (action === 'withdraw') {
      const h: any = await HelpRequest.findOneAndUpdate(
        { _id: h0._id, status: 'accepted', helperId: meId },
        { $set: { status: 'open', expiresAt: new Date(now.getTime() + 30 * 60_000) }, $unset: { helperId: 1, helperName: 1, helperPhone: 1, acceptedAt: 1 }, $addToSet: { declinedBy: me } },
        { returnDocument: 'after' },
      ).lean()
      if (!h) return withCors({ error: 'You are not helping on this request', code: 'NOT_HELPER' }, 409)
      pushToDriverAsync(h.driverId, driverMsg(
        { key: 'help.withdrawn.title' }, { key: 'help.withdrawn.body' },
        { channelId: 'ride_updates', data: { type: 'help_withdrawn', helpId: String(h._id) } },
      ))
      // Ask the other captains nearby again (not the one who withdrew).
      notifyNearby(h, (await helpSettings()).radiusKm).catch(() => 0)
      return withCors({ success: true })
    }

    if (action === 'cancel') {
      const h: any = await HelpRequest.findOneAndUpdate(
        { _id: h0._id, driverId: meId, status: { $in: ['open', 'accepted'] } },
        { $set: { status: 'cancelled', cancelledAt: now, cancelledBy: 'asker' } },
        { returnDocument: 'before' },
      ).lean()
      if (!h) return withCors({ error: 'This request is already closed', code: 'HELP_CLOSED' }, 409)
      if (h.status === 'accepted' && h.helperId) {
        pushToDriverAsync(h.helperId, driverMsg(
          { key: 'help.cancelled.title' },
          { key: 'help.cancelled.body', params: { name: h.askerName || { key: 'help.theCaptain' } } },
          { channelId: 'ride_updates', data: { type: 'help_cancelled', helpId: String(h._id) } },
        ))
      }
      return withCors({ success: true })
    }

    if (action === 'done') {
      const h = await completeHelp(h0._id, { driverId: meId }, now)
      if (!h) return withCors({ error: 'No captain has accepted this request yet', code: 'NOT_ACCEPTED' }, 409)
      return withCors({ success: true, request: helpView(h, me) })
    }

    return withCors({ error: 'Unknown action' }, 400)
  } catch (e: any) {
    console.error('[api/auth/driver/help/[id]]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
