// ─────────────────────────────────────────────────────────────────────────────
// Booked-for-later ride reminders.
//
// About RIDE_REMINDER.LEAD_MIN (30) minutes before pickup of a ride booked for
// later (scheduledAt: taxi / rental later; departureAt: outstation; hireStartAt:
// hire a driver — the due time is lib/dispatch rideDueAt):
//   • the rider gets "Your ride is at 7:30 PM", with the captain's name and
//     vehicle when one is assigned, else that we are arranging one;
//   • the ASSIGNED captain gets "Pickup at 7:30 PM — <area>", but only one
//     who accepted before that window opened (a captain who accepts inside
//     it has just seen the ride).
// Both pushes carry { type: 'ride_reminder', rideId } and open the ride in the
// apps.
//
// Skipped: cancelled / completed / already started rides (only pending and
// accepted are reminded), demo rides (isDemo), rides booked less than
// MIN_BOOKED_AHEAD_MIN ahead of their pickup, and a pickup closer than
// MIN_LEFT_MIN (the sweep was down; "in 2 minutes" is noise).
//
// Once per ride per party: Ride.reminderRiderAt / reminderDriverAt are CLAIMED
// with one atomic findOneAndUpdate (filter: the field still null) before the
// push is sent, so concurrent cron runs cannot both send. A push that then
// fails is not retried (FCM is best-effort anyway).
//
// Runs from POST /api/cron/dispatch (every ~15 s), step `rideReminders`.
// To change the lead time, change RIDE_REMINDER.LEAD_MIN (and keep
// MIN_BOOKED_AHEAD_MIN a little above it).
// ─────────────────────────────────────────────────────────────────────────────
import Ride from '@/models/Ride'
import Driver from '@/models/Driver'
import { rideDueAt } from '@/lib/dispatch'
import { pushToDriverAsync, pushToUserAsync } from '@/lib/push'
import { driverMsg, type DriverTextKey } from '@/lib/driver-i18n'
import { riderMsg, type RiderPushText } from '@/lib/rider-i18n'

export const RIDE_REMINDER = {
  /** Minutes before pickup the reminders go out. */
  LEAD_MIN: 30,
  /** A ride booked less than this many minutes ahead of its pickup gets none. */
  MIN_BOOKED_AHEAD_MIN: 35,
  /** None when the pickup is closer than this (the window was missed). */
  MIN_LEFT_MIN: 5,
  /** Candidate rides read per sweep. */
  BATCH: 200,
}

const MIN = 60_000
const REMINDED_STATUSES = ['pending', 'accepted']

type Msg = { title: string; body: string; data: Record<string, string>; channelId: string }
export type ReminderPush = {
  rider: (userId: any, msg: Msg) => void
  driver: (driverId: any, msg: Msg) => void
}
const LIVE_PUSH: ReminderPush = { rider: pushToUserAsync, driver: pushToDriverAsync }

const ms = (v: any): number => (v ? new Date(v).getTime() : NaN)
const hasSchedule = (r: any) => ['scheduledAt', 'departureAt', 'hireStartAt'].some(k => Number.isFinite(ms(r?.[k])))

/**
 * Which reminders a ride is due for right now (pure: the sweep's rule).
 * `rider` / `driver` are true only when that party's push should go now.
 */
export function reminderDue(ride: any, now: Date = new Date()): { rider: boolean; driver: boolean; dueAt: Date } {
  const dueAt = rideDueAt(ride)
  const none = { rider: false, driver: false, dueAt }
  if (!ride || !REMINDED_STATUSES.includes(ride.status) || ride.isDemo === true || !hasSchedule(ride)) return none
  const due = dueAt.getTime(), t = now.getTime()
  const created = Number.isFinite(ms(ride.createdAt)) ? ms(ride.createdAt) : t
  if (due - created < RIDE_REMINDER.MIN_BOOKED_AHEAD_MIN * MIN) return none
  if (due < t + RIDE_REMINDER.MIN_LEFT_MIN * MIN || due > t + RIDE_REMINDER.LEAD_MIN * MIN) return none
  const windowOpen = due - RIDE_REMINDER.LEAD_MIN * MIN
  const accepted = ms(ride.acceptedAt)
  return {
    dueAt,
    rider: !!ride.riderId && !ride.reminderRiderAt,
    driver: ride.status === 'accepted' && !!ride.driverId && !ride.reminderDriverAt &&
      // Accepted before the window opened (unknown: an old ride, reminded).
      (!Number.isFinite(accepted) || accepted <= windowOpen),
  }
}

/** "7:30 PM" in India time. */
export function reminderTime(d: Date): string {
  return new Intl.DateTimeFormat('en-US', { hour: 'numeric', minute: '2-digit', hour12: true, timeZone: 'Asia/Kolkata' })
    .format(d).replace(/\s+/g, ' ')
}

/** The pickup's area: the address's first part (two when the first is a
 *  house number or very short), at most 40 characters. */
export function pickupArea(address: any): string {
  const parts = String(address || '').split(',').map(s => s.trim()).filter(Boolean)
  if (!parts.length) return ''
  let a = parts[0]
  if ((a.length < 6 || /^[\d\s/-]+$/.test(a)) && parts[1]) a = `${a}, ${parts[1]}`
  return a.length > 40 ? `${a.slice(0, 39).trimEnd()}…` : a
}

/** The rider's reminder. `driver`: the assigned captain (name, vehicle). */
// English title / body as before; pushToUser sends them in the rider's app
// language (lib/rider-i18n, B25). Time, name and vehicle as they are.
export function riderReminderText(ride: any, driver: any | null) {
  const time = reminderTime(rideDueAt(ride))
  const svc = String(ride?.service || 'taxi')
  const title: RiderPushText = svc === 'delivery' ? { key: 'reminder.titleParcel', params: { time } }
    : svc === 'hire_driver' ? { key: 'reminder.titleHire', params: { time } }
    : { key: 'reminder.titleRide', params: { time } }
  const name = String(driver?.name || ride?.driverName || '').trim()
  if (ride?.status === 'accepted' && name) {
    const vehicle = svc === 'hire_driver' ? ''
      : [driver?.vehicleModel, driver?.vehicleNumber || driver?.vehicleRegistrationNumber].map(v => String(v || '').trim()).filter(Boolean).join(' ')
    return riderMsg(title, { key: 'reminder.bodyAssigned', params: { name: `${name}${vehicle ? ` · ${vehicle}` : ''}` } })
  }
  return riderMsg(title, { key: 'reminder.bodyArranging' })
}

/** The assigned captain's reminder ("ride", never "trip", in driver English). */
// English title / body as before; pushToDriver sends them in the captain's
// app language (lib/driver-i18n). Area and rider name as stored.
export function driverReminderText(ride: any, now: Date = new Date()) {
  const due = rideDueAt(ride)
  const area = pickupArea(ride?.pickupAddress)
  const mins = Math.max(1, Math.round((due.getTime() - now.getTime()) / MIN))
  const rider = String(ride?.riderName || '').trim().split(/\s+/)[0]
  const parcel = String(ride?.service) === 'delivery'
  const time = reminderTime(due)
  const body: DriverTextKey = parcel
    ? (rider ? 'reminder.bodyParcel' : 'reminder.bodyParcelNoName')
    : (rider ? 'reminder.bodyRide' : 'reminder.bodyRideNoName')
  return driverMsg(
    area ? { key: 'reminder.titleArea', params: { time, area } } : { key: 'reminder.title', params: { time } },
    { key: body, params: { rider, min: mins } },
  )
}

const FIELDS = 'riderId riderName driverId driverName status service isDemo pickupAddress createdAt acceptedAt scheduledAt departureAt hireStartAt reminderRiderAt reminderDriverAt'

/**
 * Sends the reminders that are due. Returns how many pushes went out.
 * `push` is swapped in tests.
 */
export async function sweepRideReminders(now: Date = new Date(), push: ReminderPush = LIVE_PUSH): Promise<number> {
  const win = { $gte: new Date(now.getTime() + RIDE_REMINDER.MIN_LEFT_MIN * MIN), $lte: new Date(now.getTime() + RIDE_REMINDER.LEAD_MIN * MIN) }
  const rows: any[] = await Ride.find({
    status: { $in: REMINDED_STATUSES },
    isDemo: { $ne: true },
    $or: [{ scheduledAt: win }, { departureAt: win }, { hireStartAt: win }],
    $and: [{ $or: [{ reminderRiderAt: null }, { reminderDriverAt: null, driverId: { $ne: null } }] }],
  }).select(FIELDS).limit(RIDE_REMINDER.BATCH).lean()

  let sent = 0
  for (const r of rows) {
    const due = reminderDue(r, now)
    const rideId = String(r._id)
    const data = { type: 'ride_reminder', rideId }
    if (due.rider) {
      try {
        // Claim first: exactly one sweep wins, whatever runs at the same time.
        const claimed: any = await Ride.findOneAndUpdate(
          { _id: r._id, reminderRiderAt: null, status: { $in: REMINDED_STATUSES } },
          { $set: { reminderRiderAt: now } },
          { returnDocument: 'after' },
        ).select(FIELDS).lean()
        if (claimed) {
          const driver = claimed.status === 'accepted' && claimed.driverId
            ? await Driver.findById(claimed.driverId).select('name vehicleModel vehicleNumber vehicleRegistrationNumber').lean().catch(() => null)
            : null
          push.rider(claimed.riderId, { ...riderReminderText(claimed, driver), data, channelId: 'ride_updates' })
          sent++
        }
      } catch (e) { console.error('[ride-reminders] rider', rideId, e) }
    }
    if (due.driver) {
      try {
        const claimed: any = await Ride.findOneAndUpdate(
          { _id: r._id, reminderDriverAt: null, status: 'accepted', driverId: r.driverId },
          { $set: { reminderDriverAt: now, reminderDriverId: String(r.driverId) } },
          { returnDocument: 'after' },
        ).select(FIELDS).lean()
        if (claimed) {
          push.driver(claimed.driverId, { ...driverReminderText(claimed, now), data, channelId: 'ride_updates' })
          sent++
        }
      } catch (e) { console.error('[ride-reminders] driver', rideId, e) }
    }
  }
  return sent
}
