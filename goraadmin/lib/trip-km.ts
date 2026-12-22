import Ride from '@/models/Ride'
import { distanceKm } from './geo'
import { tripStepKm, maxTripKm, GAP_MS } from './round-trip'

// ─────────────────────────────────────────────────────────────────────────────
// Round trip km counter (batch C3; filtered 2026-12-22). /api/auth/driver/
// location calls trackRoundTripKm after it STORED a new fix — at most one per
// GEO_GUARD.STORE_EVERY_MS per driver, teleports (> 200 km/h) and, while
// drivers.blockMockLocation is on, fake-GPS fixes already refused — for the
// driver's ONGOING outstation round trip that has an included km (booked with
// a signed quote that carried one). The end of the trip bills the whole km
// above it (lib/round-trip roundTripExtra, lib/settlement completeRide).
//
// The km come from the server's own stored fixes, never from a number the
// app sends. Each fix goes through stepTripKm (pure), which keeps a per-ride
// record (Ride.rtKm) an admin can check in a dispute:
//
//   • the path is measured between ACCEPTED points (the "anchor"), not
//     between every fix, so GPS noise around a parked car does not add up;
//   • a fix less than max(JITTER_M, its accuracy) from the anchor is
//     stationary jitter: not counted, the anchor stays;
//   • a fix the app marked as mocked, or with accuracy worse than
//     MAX_ACCURACY_M (when the app sends one), is dropped;
//   • a fix that implies more than MAX_SEGMENT_KMPH from the anchor is
//     dropped (a GPS jump / fake GPS the store guard let through); after
//     JUMP_RUN such fixes in a row that agree with each other, the count
//     starts again from them (the jump itself is never counted);
//   • a fix is counted only once the NEXT fix confirms it: a single point
//     out and straight back (the next fix nearer the anchor than to it) is a
//     spike and is dropped;
//   • when the car stays within STAY_RADIUS_M for STAY_MS (parked: a halt, a
//     night stop), whatever was counted inside that circle is taken back and
//     nothing more is counted there until it leaves the circle;
//   • a gap over GAP_MS between two fixes counts its straight line ×1.2, and
//     the total is capped at MAX_TRIP_KMPH × the hours since the start — both
//     as before.
// The km charged (Ride.rtGpsKm) is the filtered total, and never more than
// what the old counter would have shown for the same fixes (rawKm: every
// stored fix, straight lines, ×1.2 over gaps, the same cap). So the bill can
// only stay the same or go down compared with the old counter.
//
// The record also notes the first time the car came back near the pickup
// after being far away (backAt, kmAtBack): if the captain forgot to end the
// ride, the km after that are visible to the admin, who can waive them
// (POST /api/rides/{id}/admin { action: 'waive_extra_km' }). A note only: it
// never changes the charge by itself (a multi-day trip may pass home).
// ─────────────────────────────────────────────────────────────────────────────

export const TRIP_KM = {
  /** A segment faster than this from the last accepted point is a jump. */
  MAX_SEGMENT_KMPH: 150,
  /** A fix whose accuracy (metres, when the app sends one) is worse is dropped. */
  MAX_ACCURACY_M: 50,
  /** Moves under max(this, the fix's accuracy) from the anchor are jitter. */
  JITTER_M: 30,
  /** Staying inside this circle … */
  STAY_RADIUS_M: 250,
  /** … for this long = parked: its km are taken back. */
  STAY_MS: 5 * 60_000,
  /** This many fixes in a row dropped as too fast, consistent with each other: start again from them. */
  JUMP_RUN: 3,
  /** A gap between two fixes longer than this is listed (bigGaps). */
  BIG_GAP_MS: 15 * 60_000,
  MAX_BIG_GAPS: 20,
  /** "Back near the pickup": within this … */
  BACK_NEAR_KM: 1.5,
  /** … after having been at least this far from it. */
  BACK_AWAY_KM: 10,
}

export const DROP_REASONS = ['speed', 'accuracy', 'jitter', 'spike', 'parked', 'mock', 'order', 'cap'] as const
export type DropReason = typeof DROP_REASONS[number]

type Pt = { lat: number; lng: number; at: number }
type Bucket = { n: number; km: number }

export type TripKmState = {
  v: 1
  /** Fixes processed (also the version the conditional write checks). */
  n: number
  /** Fixes accepted as points of the path. */
  acceptedPoints: number
  /** The old counter for the same fixes (every fix, straight lines, ×1.2 over gaps, capped). */
  rawKm: number
  /** The filtered km (capped). */
  km: number
  /** km already counted on the ride before this record existed (in both totals). */
  carriedKm: number
  dropped: Record<DropReason, Bucket>
  /** Gaps over GAP_MS between two fixes (the ×1.2 rule). */
  gaps: number
  bigGaps: { from: number; to: number; km: number }[]
  firstAt: number | null
  lastAt: number | null
  maxFromPickupKm: number
  backAt: number | null
  kmAtBack: number | null
  last: Pt | null
  anchor: Pt | null
  pending: (Pt & { gap: number }) | null
  stay: { lat: number; lng: number; since: number; km: number; parked: boolean } | null
  /** Fixes dropped as too fast from the anchor but consistent with each other. */
  jump: (Pt & { count: number }) | null
}

export type TripFix = { lat: number; lng: number; at: number; acc?: number | null; mocked?: boolean }
export type TripCtx = { startedAt: number; pickup?: { lat: number; lng: number } | null }

const r6 = (n: number) => Math.round((Number(n) || 0) * 1e6) / 1e6
const km = (a: { lat: number; lng: number }, b: { lat: number; lng: number }) => distanceKm(a, b)

export function newTripKm(carriedKm = 0): TripKmState {
  const c = Math.max(0, Number(carriedKm) || 0)
  return {
    v: 1, n: 0, acceptedPoints: 0, rawKm: c, km: c, carriedKm: c,
    dropped: Object.fromEntries(DROP_REASONS.map(k => [k, { n: 0, km: 0 }])) as Record<DropReason, Bucket>,
    gaps: 0, bigGaps: [], firstAt: null, lastAt: null,
    maxFromPickupKm: 0, backAt: null, kmAtBack: null,
    last: null, anchor: null, pending: null, stay: null, jump: null,
  }
}

/** The km the ride is charged for: the filtered total, never above the old counter. */
export function chargedTripKm(s: TripKmState | null | undefined): number {
  if (!s) return 0
  return r6(Math.max(0, Math.min(Number(s.km) || 0, Number(s.rawKm) || 0)))
}

function clone(s: TripKmState): TripKmState {
  const d: any = { ...newTripKm(0), ...s }
  d.dropped = Object.fromEntries(DROP_REASONS.map(k => [k, { n: Number(s?.dropped?.[k]?.n) || 0, km: Number(s?.dropped?.[k]?.km) || 0 }]))
  d.bigGaps = Array.isArray(s?.bigGaps) ? s.bigGaps.map(g => ({ ...g })) : []
  for (const k of ['last', 'anchor', 'pending', 'stay', 'jump'] as const) d[k] = (s as any)?.[k] ? { ...(s as any)[k] } : null
  return d
}

/**
 * One stored fix through the filter (pure). Returns the new state; the input
 * is not changed. `fix.at` and ctx.startedAt are epoch ms.
 */
export function stepTripKm(state: TripKmState, fix: TripFix, ctx: TripCtx): TripKmState {
  const s = clone(state)
  const at = Number(fix.at)
  const P: Pt = { lat: Number(fix.lat), lng: Number(fix.lng), at }
  const drop = (why: DropReason, k: number) => { s.dropped[why].n++; s.dropped[why].km = r6(s.dropped[why].km + Math.max(0, k)) }
  const capAt = (t: number) => maxTripKm(t - ctx.startedAt)
  // Adds `k` to the filtered total within the cap; returns what was added.
  const add = (k: number, t: number): number => {
    const room = Math.max(0, capAt(t) - s.km)
    const k1 = Math.min(Math.max(0, k), room)
    s.km = r6(s.km + k1)
    if (k - k1 > 1e-9) drop('cap', k - k1)
    return k1
  }
  // A point of the path (or a jitter fix, k = 0) inside / outside the stay circle.
  const stayTouch = (p: Pt, k: number) => {
    if (!s.stay || km(s.stay, p) * 1000 > TRIP_KM.STAY_RADIUS_M) {
      s.stay = { lat: p.lat, lng: p.lng, since: p.at, km: 0, parked: false }
      if (k > 0) add(k, p.at)
      return
    }
    if (s.stay.parked) { if (k > 0) drop('parked', k); return }
    if (k > 0) s.stay.km = r6(s.stay.km + add(k, p.at))
    if (p.at - s.stay.since >= TRIP_KM.STAY_MS) {
      s.stay.parked = true
      if (s.stay.km > 0) { s.km = r6(Math.max(0, s.km - s.stay.km)); drop('parked', s.stay.km) }
      s.stay.km = 0
    }
  }
  const accept = (p: Pt & { gap: number }) => {
    const seg = tripStepKm(km(s.anchor as Pt, p), p.gap)
    s.anchor = { lat: p.lat, lng: p.lng, at: p.at }
    s.pending = null
    s.acceptedPoints++
    stayTouch(s.anchor, seg)
    if (ctx.pickup) {
      const d = km(ctx.pickup, s.anchor)
      if (d > s.maxFromPickupKm) s.maxFromPickupKm = r6(d)
      if (s.backAt == null && s.maxFromPickupKm >= TRIP_KM.BACK_AWAY_KM && d <= TRIP_KM.BACK_NEAR_KM) {
        s.backAt = p.at
        s.kmAtBack = chargedTripKm(s)
      }
    }
  }

  s.n++
  if (!Number.isFinite(at) || !Number.isFinite(P.lat) || !Number.isFinite(P.lng) || (s.last && at <= s.last.at)) { drop('order', 0); return s }
  const rawStep = s.last ? km(s.last, P) : 0
  const gap = s.last ? at - s.last.at : 0
  if (s.last) {
    s.rawKm = r6(Math.min(capAt(at), s.rawKm + tripStepKm(rawStep, gap)))
    if (gap > GAP_MS) s.gaps++
    if (gap > TRIP_KM.BIG_GAP_MS && s.bigGaps.length < TRIP_KM.MAX_BIG_GAPS) s.bigGaps.push({ from: s.last.at, to: at, km: r6(rawStep) })
  }
  s.last = P
  if (s.firstAt == null) s.firstAt = at
  s.lastAt = at

  if (fix.mocked === true) { drop('mock', rawStep); return s }
  const acc = fix.acc != null && Number.isFinite(Number(fix.acc)) && Number(fix.acc) >= 0 ? Number(fix.acc) : null
  if (acc != null && acc > TRIP_KM.MAX_ACCURACY_M) { drop('accuracy', rawStep); return s }

  if (!s.anchor) {
    s.anchor = P
    s.acceptedPoints++
    stayTouch(P, 0)
    return s
  }
  // The point waiting for confirmation: this fix confirms it, unless it is
  // nearer the anchor than to that point (out and straight back = a spike).
  if (s.pending) {
    if (km(s.anchor, P) < km(s.pending, P)) { drop('spike', km(s.anchor, s.pending)); s.pending = null }
    else accept(s.pending)
  }
  const d = km(s.anchor, P)
  if (d * 1000 < Math.max(TRIP_KM.JITTER_M, acc || 0)) { drop('jitter', rawStep); stayTouch(P, 0); return s }
  const hours = (at - s.anchor.at) / 3_600_000
  if (!(hours > 0) || d / hours > TRIP_KM.MAX_SEGMENT_KMPH) {
    drop('speed', rawStep)
    // JUMP_RUN fixes in a row too fast from the anchor, but believable from
    // each other: the anchor itself was the bad point (or the GPS came back
    // somewhere else). Start again from here; the jump is never counted.
    const j = s.jump
    const jh = j ? (at - j.at) / 3_600_000 : 0
    s.jump = j && jh > 0 && km(j, P) / jh <= TRIP_KM.MAX_SEGMENT_KMPH ? { ...P, count: j.count + 1 } : { ...P, count: 1 }
    if (s.jump.count >= TRIP_KM.JUMP_RUN) {
      s.anchor = P
      s.pending = null
      s.jump = null
      s.stay = null
      stayTouch(P, 0)
    }
    return s
  }
  s.jump = null
  s.pending = { ...P, gap }
  return s
}

type Prev = { currentLat?: number | null; currentLng?: number | null; locationUpdatedAt?: Date | string | null }
export type FixExtras = { acc?: number | null; mocked?: boolean }

/**
 * Counts one stored fix on the driver's ongoing round trip (if any). `prev`
 * is the driver's previous stored fix: on the first fix of a trip it seeds
 * the record when it was stored after the start (as the old counter did).
 * Optimistic: the write is conditioned on the record's version, retried.
 */
export async function trackRoundTripKm(driverId: string, prev: Prev | null | undefined, lat: number, lng: number, now: Date = new Date(), extras: FixExtras = {}): Promise<void> {
  for (let attempt = 0; attempt < 4; attempt++) {
    const ride: any = await Ride.findOne({
      driverId, status: 'ongoing', service: 'outstation', tripType: 'round_trip', rtIncludedKm: { $gt: 0 },
    }).select('_id startedAt pickupLat pickupLng rtGpsKm rtKm').lean()
    if (!ride?.startedAt) return
    const startedAt = new Date(ride.startedAt).getTime()
    if (!Number.isFinite(startedAt) || now.getTime() < startedAt) return
    const ctx: TripCtx = {
      startedAt,
      pickup: Number.isFinite(Number(ride.pickupLat)) && Number.isFinite(Number(ride.pickupLng)) ? { lat: Number(ride.pickupLat), lng: Number(ride.pickupLng) } : null,
    }
    const fresh = !ride.rtKm
    let state: TripKmState = fresh ? newTripKm(Number(ride.rtGpsKm) || 0) : ride.rtKm
    if (fresh && prev && prev.currentLat != null && prev.currentLng != null && prev.locationUpdatedAt) {
      const pAt = new Date(prev.locationUpdatedAt).getTime()
      if (Number.isFinite(pAt) && pAt >= startedAt && pAt < now.getTime()) {
        state = stepTripKm(state, { lat: Number(prev.currentLat), lng: Number(prev.currentLng), at: pAt }, ctx)
      }
    }
    const next = stepTripKm(state, { lat, lng, at: now.getTime(), acc: extras.acc ?? null, mocked: extras.mocked === true }, ctx)
    const res = await Ride.collection.updateOne(
      { _id: ride._id, status: 'ongoing', ...(fresh ? { rtKm: { $exists: false } } : { 'rtKm.n': ride.rtKm.n }) },
      { $set: { rtKm: next, rtGpsKm: chargedTripKm(next), rtGpsAt: now } },
    )
    if (res.matchedCount) return
  }
  console.warn('[trip-km] gave up after 4 tries', driverId)
}

/** A fix the location route refused (jump / fake GPS): counted on the ongoing round trip. */
export async function noteRoundTripRefused(driverId: string, why: 'jump' | 'mock'): Promise<void> {
  await Ride.updateOne(
    { driverId, status: 'ongoing', service: 'outstation', tripType: 'round_trip', rtIncludedKm: { $gt: 0 } },
    { $inc: { [`rtKmRefused.${why}`]: 1 } },
  )
}

/** The record as the admin ride page shows it (no positions). */
export function tripKmView(ride: any): any | null {
  const s: TripKmState | undefined = ride?.rtKm
  if (!s) return null
  return {
    rawKm: r6(s.rawKm), acceptedKm: r6(s.km), chargedKm: chargedTripKm(s), carriedKm: r6(s.carriedKm),
    // Jitter is noise around the car, not distance: listed, not in the total.
    droppedKm: r6(DROP_REASONS.filter(k => k !== 'jitter').reduce((t, k) => t + (Number(s.dropped?.[k]?.km) || 0), 0)),
    dropped: s.dropped, points: s.n, acceptedPoints: s.acceptedPoints, gaps: s.gaps,
    bigGaps: (s.bigGaps || []).map(g => ({ from: new Date(g.from), to: new Date(g.to), km: g.km })),
    firstAt: s.firstAt ? new Date(s.firstAt) : null, lastAt: s.lastAt ? new Date(s.lastAt) : null,
    maxFromPickupKm: s.maxFromPickupKm,
    backAt: s.backAt ? new Date(s.backAt) : null, kmAtBack: s.kmAtBack,
    kmAfterBack: s.backAt && s.kmAtBack != null ? r6(Math.max(0, chargedTripKm(s) - s.kmAtBack)) : null,
    pendingPoint: !!s.pending,
    refused: ride.rtKmRefused || null,
  }
}
