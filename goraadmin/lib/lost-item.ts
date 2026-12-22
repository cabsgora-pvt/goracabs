// ─────────────────────────────────────────────────────────────────────────────
// "Lost an item?" — a rider reports something left in the captain's vehicle.
//
// Rules (reportLostItem / answerLostItem):
//   • only the ride's own rider reports, only for a COMPLETED taxi / rental /
//     outstation ride (rides the rider travelled in — not parcels or hire a
//     driver), up to LOST_ITEM.WINDOW_DAYS (7) days after it ended;
//   • what was lost is required, at most LOST_ITEM.MAX_DESCRIPTION (300)
//     characters, with at most one photo the rider uploaded (private file);
//   • one OPEN lost-item ticket per ride: SupportTicket.openKey
//     'lost_item:<rideId>' is unique, so a double tap or two phones cannot
//     open two (the second answers with the first, `created: false`); once
//     support resolves / closes it, a new report can be made;
//   • only the ride's driver (the ticket's driverId) answers: "found" or
//     "not_found", with an optional note, while the ticket is open. The answer
//     is stored on the ticket (lostItem.answer / note / answeredAt) and added
//     to its messages (sender 'driver'); repeating the same answer changes
//     nothing.
// Each side is told with a push { type: 'lost_item', rideId, ticketId } and a
// personal entry in their Notifications feed (PushNotification source
// 'lost_item'). No phone number is shared: rider and captain talk through the
// ticket, and support (who see both) arranges the return.
// ─────────────────────────────────────────────────────────────────────────────
import mongoose from 'mongoose'
import Ride from '@/models/Ride'
import User from '@/models/User'
import SupportTicket from '@/models/SupportTicket'
import PushNotification from '@/models/PushNotification'
import { cleanTicketAttachments } from '@/lib/support-attachments'
import { pushToDriverAsync, pushToUserAsync } from '@/lib/push'
import { driverLangOf, dt } from '@/lib/driver-i18n'

export const LOST_ITEM = {
  CATEGORY: 'lost_item',
  /** Days after the ride ended that a report is accepted. */
  WINDOW_DAYS: 7,
  MAX_DESCRIPTION: 300,
  MAX_NOTE: 300,
  /** Services the rider travelled in the captain's vehicle. */
  SERVICES: ['taxi', 'rental', 'outstation'] as string[],
}
export const LOST_OPEN_STATUSES = ['open', 'in_progress']
export const LOST_ANSWERS = ['found', 'not_found']
const DAY = 86_400_000

export const lostOpenKey = (rideId: any) => `lost_item:${String(rideId)}`

export type LostRefusal = { ok: false; status: number; code: string; error: string }
const refuse = (status: number, code: string, error: string): LostRefusal => ({ ok: false, status, code, error })

type Msg = { title: string; body: string; data: Record<string, string>; channelId: string }
export type LostPush = { rider: (userId: any, msg: Msg) => void; driver: (driverId: any, msg: Msg) => void }
const LIVE_PUSH: LostPush = { rider: pushToUserAsync, driver: pushToDriverAsync }

/** The last moment a report is accepted (ride end + 7 days); null when the end is unknown. */
export function lostItemWindowEndsAt(ride: any): Date | null {
  const end = ride?.completedAt ? new Date(ride.completedAt).getTime() : NaN
  return Number.isFinite(end) ? new Date(end + LOST_ITEM.WINDOW_DAYS * DAY) : null
}

/** Whether this ride can get a lost-item report now (ignoring an open one). */
export function lostItemEligibility(ride: any, now: Date = new Date()): { ok: true } | LostRefusal {
  if (!ride) return refuse(404, 'RIDE_NOT_FOUND', 'Ride not found')
  if (ride.status !== 'completed') return refuse(409, 'LOST_NOT_COMPLETED', 'You can report a lost item once the ride is completed.')
  if (!LOST_ITEM.SERVICES.includes(String(ride.service || 'taxi'))) {
    return refuse(409, 'LOST_NOT_AVAILABLE', 'Lost items can be reported for rides you travelled in.')
  }
  if (!ride.driverId) return refuse(409, 'LOST_NO_DRIVER', 'This ride has no captain to ask.')
  const ends = lostItemWindowEndsAt(ride)
  if (!ends || now.getTime() > ends.getTime()) {
    return refuse(409, 'LOST_WINDOW_PASSED', `Lost items can be reported up to ${LOST_ITEM.WINDOW_DAYS} days after the ride. Please contact support.`)
  }
  return { ok: true }
}

/** Free text from the app: control characters out, trimmed; null = too long. */
export function cleanLostText(raw: any, max: number): string | null {
  const s = String(raw ?? '').replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '').replace(/\r\n?/g, '\n').trim()
  return s.length > max ? null : s
}

/** reported → found / not_found once the captain answers. */
export function lostItemStatus(t: any): 'reported' | 'found' | 'not_found' {
  const a = t?.lostItem?.answer
  return a === 'found' || a === 'not_found' ? a : 'reported'
}

/**
 * The lost-item ticket as an app sees it. The rider gets the photo (their own
 * upload); the captain gets the rider's first name instead — the photo is a
 * private file only its owner and admins can open. No phone numbers either way.
 */
export function lostItemView(t: any, side: 'rider' | 'driver') {
  const li = t?.lostItem || {}
  const first = (t?.messages || []).find((m: any) => m?.sender === 'user')
  return {
    ticketId: String(t._id),
    rideId: t.rideId ? String(t.rideId) : null,
    status: lostItemStatus(t),
    ticketStatus: t.status || 'open',
    open: LOST_OPEN_STATUSES.includes(t.status || 'open'),
    description: String(li.description || first?.message || ''),
    reportedAt: li.reportedAt || t.createdAt || null,
    answer: li.answer || null,
    note: String(li.note || ''),
    answeredAt: li.answeredAt || null,
    ...(side === 'rider'
      ? { photo: li.photo || null }
      : { riderName: String(t.userName || '').trim().split(/\s+/)[0] || 'Rider' }),
  }
}

/** The ride's lost-item ticket for one side: the open one, else the latest. */
export async function findLostItem(rideId: any, who: { riderId?: any; driverId?: any }): Promise<any | null> {
  if (!mongoose.isValidObjectId(String(rideId))) return null
  const q: any = { rideId, category: LOST_ITEM.CATEGORY }
  if (who.riderId) q.userId = who.riderId
  else if (who.driverId) q.driverId = who.driverId
  else return null
  const rows: any[] = await SupportTicket.find(q).sort({ createdAt: -1 }).limit(10).lean()
  return rows.find(r => LOST_OPEN_STATUSES.includes(r.status)) || rows[0] || null
}

const dayLabel = (d: any) => new Date(d || Date.now()).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', timeZone: 'Asia/Kolkata' })
const clip = (s: string, n: number) => (s.length > n ? `${s.slice(0, n - 1).trimEnd()}…` : s)

/** A personal Notifications-feed entry plus a push. Best-effort. */
async function tell(side: 'rider' | 'driver', to: any, title: string, body: string, t: any, push: LostPush) {
  const data = { type: 'lost_item', rideId: String(t.rideId), ticketId: String(t._id) }
  try {
    await PushNotification.create({
      title, message: body, target: 'specific', targetUserId: String(to),
      source: 'lost_item', ticketId: String(t._id), rideId: String(t.rideId),
      status: 'sent', sentAt: new Date(), deliveredCount: 1,
    })
  } catch (e) { console.error('[lost-item] feed entry failed', e) }
  try { push[side](to, { title, body, data, channelId: 'ride_updates' }) } catch (e) { console.error('[lost-item] push failed', e) }
}

/**
 * The rider reports a lost item. created=false: an open report already exists
 * for this ride (returned as is; nothing new is sent).
 */
export async function reportLostItem(
  input: { rideId: any; riderId: any; description: any; photo?: any },
  now: Date = new Date(),
  push: LostPush = LIVE_PUSH,
): Promise<{ ok: true; created: boolean; ticket: any } | LostRefusal> {
  if (!mongoose.isValidObjectId(String(input.rideId))) return refuse(404, 'RIDE_NOT_FOUND', 'Ride not found')
  // Only the ride's own rider: anyone else's ride reads as not found.
  const ride: any = await Ride.findOne({ _id: input.rideId, riderId: input.riderId })
    .select('status service driverId riderName completedAt createdAt').lean()
  if (!ride) return refuse(404, 'RIDE_NOT_FOUND', 'Ride not found')
  const elig = lostItemEligibility(ride, now)
  if (!elig.ok) return elig

  const description = cleanLostText(input.description, LOST_ITEM.MAX_DESCRIPTION)
  if (description === null) return refuse(400, 'LOST_DESCRIPTION_TOO_LONG', `Please describe the item in at most ${LOST_ITEM.MAX_DESCRIPTION} characters.`)
  if (description.length < 2) return refuse(400, 'LOST_DESCRIPTION_REQUIRED', 'Please say what you lost.')

  const open: any = await SupportTicket.findOne({ rideId: ride._id, category: LOST_ITEM.CATEGORY, status: { $in: LOST_OPEN_STATUSES } }).lean()
  if (open) return { ok: true, created: false, ticket: open }

  let photo: string | undefined
  if (input.photo != null && String(input.photo).trim()) {
    const att = await cleanTicketAttachments([input.photo], { type: 'rider', id: String(input.riderId) })
    if ('error' in att) return refuse(400, 'LOST_BAD_PHOTO', 'Attach a photo uploaded from the app.')
    photo = att.urls[0]
  }

  const u: any = await User.findById(input.riderId).select('name').lean().catch(() => null)
  let ticket: any
  try {
    const doc = await SupportTicket.create({
      userId: input.riderId,
      driverId: ride.driverId,
      role: 'user',
      userName: u?.name || ride.riderName || 'Rider',
      subject: `Lost item · ${clip(description.replace(/\s+/g, ' '), 80)}`,
      category: LOST_ITEM.CATEGORY,
      rideId: ride._id,
      priority: 'medium',
      status: 'open',
      messages: [{ sender: 'user', message: description, sentAt: now }],
      ...(photo ? { attachments: [photo] } : {}),
      lostItem: { description, reportedAt: now, ...(photo ? { photo } : {}) },
      openKey: lostOpenKey(ride._id),
    })
    ticket = doc.toObject()
  } catch (e: any) {
    // Lost the race to another report of the same ride: that one stands.
    if (e?.code === 11000) {
      const other: any = await SupportTicket.findOne({ openKey: lostOpenKey(ride._id) }).lean()
      if (other) return { ok: true, created: false, ticket: other }
    }
    throw e
  }

  // In the captain's app language (lib/driver-i18n); the rider's words as written.
  const lang = await driverLangOf(ride.driverId)
  await tell('driver', ride.driverId,
    dt(lang, 'lost.title'),
    dt(lang, 'lost.body', { date: dayLabel(ride.completedAt), item: clip(description.replace(/\s+/g, ' '), 90) }),
    ticket, push)
  return { ok: true, created: true, ticket }
}

/**
 * The ride's driver answers: found / not_found (+ optional note).
 * changed=false: the same answer and note were already given.
 */
export async function answerLostItem(
  input: { rideId: any; driverId: any; answer: any; note?: any },
  now: Date = new Date(),
  push: LostPush = LIVE_PUSH,
): Promise<{ ok: true; changed: boolean; ticket: any } | LostRefusal> {
  const answer = String(input.answer || '')
  if (!LOST_ANSWERS.includes(answer)) return refuse(400, 'LOST_BAD_ANSWER', 'Answer "found" or "not_found".')
  const note = cleanLostText(input.note, LOST_ITEM.MAX_NOTE)
  if (note === null) return refuse(400, 'LOST_NOTE_TOO_LONG', `Please keep the note under ${LOST_ITEM.MAX_NOTE} characters.`)

  // Only the driver the report was sent to.
  const t: any = await findLostItem(input.rideId, { driverId: input.driverId })
  if (!t) return refuse(404, 'LOST_NOT_FOUND', 'No lost item report for this ride')
  if (!LOST_OPEN_STATUSES.includes(t.status)) return refuse(409, 'LOST_REPORT_CLOSED', 'This report is closed. Contact support if you need help.')
  if (t.lostItem?.answer === answer && String(t.lostItem?.note || '') === note) return { ok: true, changed: false, ticket: t }

  const said = answer === 'found' ? 'I found it in my vehicle.' : 'It is not in my vehicle.'
  const updated: any = await SupportTicket.findOneAndUpdate(
    { _id: t._id, driverId: input.driverId, category: LOST_ITEM.CATEGORY, status: { $in: LOST_OPEN_STATUSES } },
    {
      $set: { 'lostItem.answer': answer, 'lostItem.note': note, 'lostItem.answeredAt': now },
      $push: { messages: { sender: 'driver', message: note ? `${said}\nNote: ${note}` : said, sentAt: now } },
    },
    { returnDocument: 'after' },
  ).lean()
  if (!updated) return refuse(409, 'LOST_REPORT_CLOSED', 'This report is closed. Contact support if you need help.')

  const noteLine = note ? ` Captain's note: "${clip(note.replace(/\s+/g, ' '), 100)}"` : ''
  if (updated.userId) {
    await tell('rider', updated.userId,
      answer === 'found' ? 'Your captain found your item' : 'Your captain did not find your item',
      answer === 'found'
        ? `Our support team will help you get it back.${noteLine}`
        : `It is not in their vehicle. Our support team will follow up on your ticket.${noteLine}`,
      updated, push)
  }
  return { ok: true, changed: true, ticket: updated }
}
