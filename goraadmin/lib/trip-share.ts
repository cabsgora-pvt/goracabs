import { connectDB } from '@/lib/mongodb'
import Ride from '@/models/Ride'
import User from '@/models/User'
import Settings from '@/models/Settings'
import SOSContact from '@/models/SOSContact'
import TripShareLog from '@/models/TripShareLog'
import { sendSms, maskPhoneForLog } from '@/lib/sms'
import { pushToUser } from '@/lib/push'
import { newShareToken } from '@/lib/ride-view'
import { normalizePhone } from '@/lib/phone'
import { autoShareMode, autoShareApplies, tripShareSmsChannel, tripShareMessage, type AutoShareMode } from '@/lib/ride-safety-rules'

// ─────────────────────────────────────────────────────────────────────────────
// Auto-share every ride with trusted contacts (like Uber's safety preferences).
//
// The rider's choice (User.autoShareRides, /api/user/auto-share): off (default)
// / every ride / only at night (10 PM–6 AM IST). When a ride with a driver
// STARTS (/rides/{id}/start → ongoing) and the choice matches the start time,
// the rider's own emergency contacts (SOSContact, addedBy 'user', at most 5)
// get the ride's public live link /track/<shareToken> — the same page the
// share button gives, which stops answering when the ride ends:
//   • SMS only with the ride-share DLT template (sms.<provider>.tripShareTemplateId
//     + its text tripShareTemplateText), never the OTP or SOS template; with
//     none set no SMS is sent;
//   • a push to each contact whose phone is a Gora rider account (tap opens
//     the link in the rider app).
// Once per ride (Ride.autoShare is claimed first). Every attempt is logged to
// TripShareLog (phones masked) and summed up on Ride.autoShare; manual = no SMS
// went out, so the rider app offers a one-tap "Share with <contacts>" banner.
//
// Not sent: reviewer demo accounts; and outside production nothing at all —
// logged as stubbed — so a local test can never text or push a real person
// (the one exception, as for SOS: an SMS provider URL on this machine).
// ─────────────────────────────────────────────────────────────────────────────

export const TRIP_SHARE_MAX_CONTACTS = 5

/** The public live link of a share token. */
export function trackUrl(token: string): string {
  const base = (process.env.PUBLIC_BASE_URL || 'https://goracabs.com').replace(/\/$/, '')
  return `${base}/track/${encodeURIComponent(token)}`
}

/** Is the ride-share SMS set up (its own template)? For the rider app's settings. */
export async function tripShareSmsReady(): Promise<boolean> {
  await connectDB()
  const s: any = await Settings.findOne({ key: 'global' }).select('sms').lean()
  return tripShareSmsChannel(s?.sms).ok
}

export type TripShareResult = {
  skipped?: string
  mode?: AutoShareMode
  contacts?: number
  smsSent?: number
  pushSent?: number
  manual?: boolean
  stubbed?: boolean
}

export async function autoShareRide(rideId: any, now: Date = new Date()): Promise<TripShareResult> {
  await connectDB()
  const ride: any = await Ride.findById(rideId).select('riderId riderName status isDemo shareToken autoShare startedAt').lean()
  if (!ride || ride.status !== 'ongoing' || ride.autoShare || !ride.riderId) return { skipped: 'not_applicable' }
  const user: any = await User.findById(ride.riderId).select('name autoShareRides isDemo').lean()
  const mode = autoShareMode(user?.autoShareRides)
  if (!autoShareApplies(mode, ride.startedAt || now)) return { skipped: mode === 'off' ? 'off' : 'not_night', mode }

  // Claim it: one share per ride, however often /start is repeated.
  const claimed = await Ride.findOneAndUpdate({ _id: ride._id, autoShare: null }, { $set: { autoShare: { at: now, mode } } }).select('_id').lean()
  if (!claimed) return { skipped: 'already', mode }

  const finish = async (out: TripShareResult & { recipients?: any[] }) => {
    await Ride.updateOne({ _id: ride._id }, { $set: { autoShare: {
      at: now, mode, contacts: out.contacts || 0, sms: out.smsSent || 0, push: out.pushSent || 0,
      manual: !!out.manual, ...(out.skipped ? { skipped: out.skipped } : {}),
    } } }).catch(() => {})
    await TripShareLog.create({
      rideId: ride._id, riderId: ride.riderId, mode, recipients: out.recipients || [],
      smsSent: out.smsSent || 0, pushSent: out.pushSent || 0, stubbed: !!out.stubbed, skipped: out.skipped, at: now,
    }).catch((e: any) => console.error('[trip-share] log failed', e))
    console.log(`[trip-share] ride=${String(ride._id)} mode=${mode} contacts=${out.contacts || 0} sms=${out.smsSent || 0} push=${out.pushSent || 0}${out.skipped ? ` skipped=${out.skipped}` : ''}${out.stubbed ? ' (stubbed)' : ''}`)
    const { recipients: _r, ...rest } = out
    return { mode, ...rest }
  }

  if (ride.isDemo === true || user?.isDemo === true) return finish({ skipped: 'demo', contacts: 0 })

  const rows: any[] = await SOSContact.find({ addedBy: 'user', ownerId: String(ride.riderId), isActive: true })
    .sort({ createdAt: 1 }).limit(TRIP_SHARE_MAX_CONTACTS).select('phone').lean()
  const phones = Array.from(new Set(rows.map(c => normalizePhone(c.phone)).filter((p): p is string => !!p)))
  if (!phones.length) return finish({ skipped: 'no_contacts', contacts: 0 })

  // The ride's share token (made at accept, or here).
  let token: string = ride.shareToken
  if (!token) {
    await Ride.updateOne({ _id: ride._id, shareToken: null }, { $set: { shareToken: newShareToken() } })
    token = ((await Ride.findById(ride._id).select('shareToken').lean()) as any)?.shareToken
  }
  if (!token) return finish({ skipped: 'no_token', contacts: phones.length, manual: true })
  const link = trackUrl(token)
  const name = String(user?.name || ride.riderName || '').trim()

  const prod = process.env.NODE_ENV === 'production'
  const s: any = await Settings.findOne({ key: 'global' }).select('sms').lean()
  const channel = tripShareSmsChannel(s?.sms)
  const recipients: any[] = []
  let stubbed = false
  let skipped: string | undefined

  // SMS — only with the ride-share template.
  if (!channel.ok) {
    skipped = channel.reason
    for (const p of phones) recipients.push({ kind: 'sms', phone: maskPhoneForLog(p), ok: false, result: 'not sent: no ride-share SMS template (Settings → SMS)' })
  } else if (!prod && !channel.loopback) {
    stubbed = true
    for (const p of phones) recipients.push({ kind: 'sms', phone: maskPhoneForLog(p), ok: false, result: 'stubbed (not production)' })
  } else {
    const msg = tripShareMessage(channel.template, { name, link })
    const sent = await Promise.all(phones.map(p => sendSms(p, msg, channel.templateId ? { templateId: channel.templateId } : {})
      .catch((e: any) => ({ success: false, message: e?.message || 'failed' }))))
    phones.forEach((p, i) => recipients.push({ kind: 'sms', phone: maskPhoneForLog(p), ok: !!sent[i].success, result: String(sent[i].message || '').slice(0, 200) }))
  }

  // Push — contacts who are Gora riders themselves.
  const accounts: any[] = await User.find({ phone: { $in: phones }, _id: { $ne: ride.riderId }, status: 'active', isDemo: { $ne: true } })
    .select('_id phone fcmToken').lean()
  const first = name.split(/\s+/)[0] || 'Your contact'
  for (const a of accounts) {
    const base = { kind: 'push', phone: maskPhoneForLog(a.phone), userId: String(a._id) }
    if (!a.fcmToken) { recipients.push({ ...base, ok: false, result: 'no device' }); continue }
    if (!prod) { stubbed = true; recipients.push({ ...base, ok: false, result: 'stubbed (not production)' }); continue }
    const r = await pushToUser(a._id, {
      title: `${first} started a Gora ride`,
      body: 'Tap to follow the ride live.',
      channelId: 'ride_updates',
      data: { type: 'trip_share', url: link },
    }).catch(() => 'skipped' as const)
    recipients.push({ ...base, ok: r === 'sent', result: String(r) })
  }

  const smsSent = recipients.filter(r => r.kind === 'sms' && r.ok).length
  const pushSent = recipients.filter(r => r.kind === 'push' && r.ok).length
  if (!smsSent && !skipped) skipped = stubbed ? 'not_production' : 'all_failed'
  return finish({ contacts: phones.length, smsSent, pushSent, manual: smsSent === 0, stubbed, skipped: smsSent ? undefined : skipped, recipients })
}

/** Fire-and-forget from /rides/{id}/start (the start answer never waits on SMS). */
export function autoShareRideAsync(rideId: any): void {
  void autoShareRide(rideId).catch(e => console.error('[trip-share] failed', e))
}
