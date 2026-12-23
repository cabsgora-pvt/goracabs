export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { maybeAutoSwitchZone } from '@/lib/zone-auto'
import { trackZoneDwell, zoneAskMinutes } from '@/lib/zone-switch'
import { cachedGlobalSettings, restoreAutoOffline } from '@/lib/dispatch'
import { withCors, corsOptions } from '@/lib/cors'
import { sweepDueNotifications } from '@/lib/notifications'
import { sweepOverdueFaceVerification } from '@/lib/face-sweep'
import { isTeleport, tooSoonToStore, GEO_GUARD } from '@/lib/geo-guard'
import { mockLocationRefusal } from '@/lib/mock-location'
import { trackRoundTripKm, noteRoundTripRefused } from '@/lib/trip-km'
import { trackStopNear } from '@/lib/stop-wait'

export async function OPTIONS() { return corsOptions() }

export async function POST(req: NextRequest) {
  try {
    // A signed-in driver whose session is still the live one (a sign-in on
    // another phone ends this one: SESSION_REVOKED).
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    const payload = auth.payload as any

    const body: any = await req.json().catch(() => ({}))
    const { lat, lng, heading } = body || {}
    // A real fix only: numbers in range, not the 0,0 an app sends with no GPS.
    const la = Number(lat), ln = Number(lng)
    if (lat == null || lng == null || !Number.isFinite(la) || !Number.isFinite(ln)
        || Math.abs(la) > 90 || Math.abs(ln) > 180 || (la === 0 && ln === 0)) {
      return withCors({ error: 'Invalid location', code: 'INVALID_LOCATION' }, 400)
    }
    await connectDB()
    sweepDueNotifications()   // scheduled admin notifications that are due
    // C7: a fix the phone marked as fake GPS is counted and, while
    // drivers.blockMockLocation is on, refused and not stored.
    const mock = await mockLocationRefusal(payload.id, body)
    if (mock) {
      // Counted on an ongoing round trip's km record (lib/trip-km).
      await noteRoundTripRefused(String(payload.id), 'mock').catch(() => {})
      return withCors(mock, 403)
    }

    const prev: any = await Driver.findById(payload.id).select('currentLat currentLng locationUpdatedAt zoneAuto zoneId zoneName zoneAutoCandidate zoneDwell zoneSwitchAsk zoneSwitchDeclined').lean()
    if (!prev) return withCors({ error: 'Driver not found' }, 404)
    // At most one stored fix per driver per STORE_EVERY_MS: extra pings are
    // acknowledged and dropped (they also cannot be used to step the speed check).
    if (tooSoonToStore(prev)) return withCors({ success: true, throttled: true })
    // Teleport guard: a move faster than MAX_KMPH from the last stored fix (every
    // move, with a minimum elapsed time — no 1 km free step any more) is refused
    // and NOT stored (spoofed GPS / a bad fix would otherwise move the driver
    // into another city's dispatch pool or zone).
    if (isTeleport(prev, la, ln)) {
      await noteRoundTripRefused(String(payload.id), 'jump').catch(() => {})
      return withCors({ error: 'Location jump ignored', code: 'LOCATION_JUMP', ignored: true }, 422)
    }

    const update: any = { locationUpdatedAt: new Date(), currentLat: la, currentLng: ln }
    const h = Number(heading)
    if (heading != null && Number.isFinite(h)) update.currentHeading = ((h % 360) + 360) % 360

    // Atomic on the throttle too, so two parallel pings cannot both be stored.
    const stored = await Driver.updateOne(
      { _id: payload.id, $or: [{ locationUpdatedAt: null }, { locationUpdatedAt: { $lte: new Date(Date.now() - GEO_GUARD.STORE_EVERY_MS) } }, { locationUpdatedAt: { $gt: new Date() } }] },
      { $set: update },
    )
    if (!stored.matchedCount) return withCors({ success: true, throttled: true })
    // Set offline by the stale-online sweep (no location for 15 min): this
    // ping brings them back (lib/dispatch STALE_ONLINE).
    const backOnline = await restoreAutoOffline(String(payload.id)).catch(() => false)
    // B9: waiting at a stop of a multi-stop ride — still near it? (lib/stop-wait)
    await trackStopNear(String(payload.id), la, ln, new Date(update.locationUpdatedAt)).catch(e => console.error('[location] stop near', e?.message || e))
    // Drivers on automatic zone follow their position (see lib/zone-auto):
    // switched only after fixes inside the new zone spanning >= 5 min (lib/zone-auto).
    await maybeAutoSwitchZone(String(payload.id), la, ln, prev).catch(() => null)
    // An ongoing outstation round trip counts its km from these stored fixes
    // (lib/trip-km; billed above the included km at the end, batch C3). The
    // fix's accuracy (metres, optional `accuracy` — apps that send it) and the
    // phone's fake-GPS flag (stored while blockMockLocation is off) filter it.
    const acc = Number(body?.accuracy)
    await trackRoundTripKm(String(payload.id), prev, la, ln, new Date(update.locationUpdatedAt), {
      acc: body?.accuracy != null && Number.isFinite(acc) && acc >= 0 ? acc : null,
      mocked: body?.mocked === true,
    }).catch(e => console.error('[location] round trip km', e?.message || e))
    // Everyone else: a long stay in another zone → the app asks "Switch?"
    // (lib/zone-switch; the admin's wait, driverApp.zoneSwitchAskMin).
    const asked = await trackZoneDwell(String(payload.id), la, ln, prev, zoneAskMinutes(await cachedGlobalSettings())).catch(() => null)
    // The foreground service keeps pinging this even if the driver force-quit
    // the app right after a verification prompt appeared — this is what
    // catches that silence instead of leaving the check pending forever.
    await sweepOverdueFaceVerification(String(payload.id))
    return withCors({ success: true, ...(asked ? { zoneAsk: true } : {}), ...(backOnline ? { backOnline: true } : {}) })
  } catch (e: any) {
    console.error('[api/auth/driver/location]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
