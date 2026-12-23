// The rider's "captain accepted" push (POST /rides/:id/accept).
//
// In the rider's app language (lib/rider-i18n, B25). B26: a booking accepted
// more than SCHEDULED_ACCEPT_PUSH_MIN before it is due says when the captain
// will come ("Captain Ramesh will pick you up at 7:30 PM"), not an ETA from
// where the captain is today; data.type stays 'ride_accepted' (rider apps
// open the ride on it) and data.scheduledAt is the due time (ISO).
import { rideDueAt, isScheduledRide } from './dispatch'
import { reminderTime } from './ride-reminders'
import { riderMsg } from './rider-i18n'

export const SCHEDULED_ACCEPT_PUSH_MIN = 60

/** "7:30 PM" in India time, with the date ("24 Dec, 7:30 PM") when it is not today there. */
export function pickupWhen(due: Date, now: Date = new Date()): string {
  const day = (d: Date) => new Intl.DateTimeFormat('en-GB', { day: 'numeric', month: 'short', timeZone: 'Asia/Kolkata' }).format(d)
  return day(due) === day(now) ? reminderTime(due) : `${day(due)}, ${reminderTime(due)}`
}

export function riderAcceptedMsg(ride: any, driverName: any, predictedEtaMin: number | null, now: Date = new Date()) {
  const due = rideDueAt(ride)
  const name = String(driverName || '').trim()
  if (isScheduledRide(ride) && due.getTime() - now.getTime() > SCHEDULED_ACCEPT_PUSH_MIN * 60_000) {
    const time = pickupWhen(due, now)
    return riderMsg(
      { key: 'accept.scheduledTitle' },
      name ? { key: 'accept.scheduledBody', params: { name, time } } : { key: 'accept.scheduledBodyNoName', params: { time } },
      { channelId: 'ride_updates', data: { type: 'ride_accepted', rideId: String(ride._id), scheduledAt: due.toISOString() } as Record<string, string> },
    )
  }
  // As before (English unchanged): "<name> arrives in about N min" / "<name> has accepted your ride".
  const who = name || { key: 'yourCaptain' as const }
  return riderMsg(
    { key: 'accept.title' },
    predictedEtaMin != null ? { key: 'accept.bodyEta', params: { name: who, min: predictedEtaMin } } : { key: 'accept.body', params: { name: who } },
    {
      channelId: 'ride_updates',
      data: {
        type: 'ride_accepted',
        rideId: String(ride._id),
        ...(predictedEtaMin != null ? { etaMin: String(predictedEtaMin) } : {}),
      } as Record<string, string>,
    },
  )
}
