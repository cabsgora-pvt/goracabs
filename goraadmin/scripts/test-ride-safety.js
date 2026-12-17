// LOCAL ONLY — unit tests of the rider-safety rules (lib/ride-safety-rules.ts):
// RideCheck long stop / deviation / cooldown / scope, the answer window, the
// IST night window, the auto-share choice and the ride-share SMS template.
// Pure functions: no server, no database.
//
//   node scripts/test-ride-safety.js            run the tests
//   MUTATE=1 node scripts/test-ride-safety.js   break each rule in the source,
//                                               check the tests catch it, restore
require('sucrase/register/ts')
const fs = require('fs'), path = require('path')
const { execFileSync } = require('child_process')
const SRC = path.join(__dirname, '..', 'lib', 'ride-safety-rules.ts')

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  ['long stop: one minute late', 'return p.stoppedMs >= p.stopMinutes * 60_000', 'return p.stoppedMs >= p.stopMinutes * 60_000 + 60_000'],
  ['long stop: near the drop counts', 'if (!(p.distM > RIDE_CHECK.NEAR_TARGET_M)) return false', 'if (false) return false'],
  ['long stop: waiting at a stop counts', '  if (p.waitingAtStop) return false\n', ''],
  ['deviation: threshold doubled', 'distM - minM > RIDE_CHECK.DEVIATION_M', 'distM - minM > RIDE_CHECK.DEVIATION_M * 2'],
  ['night: wrong window', 'return m >= 22 * 60 || m < 6 * 60', 'return m >= 22 * 60 && m < 6 * 60'],
  ['cooldown ignored', 'ms(now) - last >= RIDE_CHECK.COOLDOWN_MIN * 60_000', 'ms(now) - last >= 0'],
  ['open check does not block', '  if (list.some(isCheckOpen)) return false\n', ''],
  ['same stop asked twice', 'scope.longStop && !t.stopAsked', 'scope.longStop'],
  ['rental gets checks', "if (svc === 'taxi') return { longStop: true, deviation: true }", "if (svc === 'taxi' || svc === 'rental') return { longStop: true, deviation: true }"],
  ['answer window 1 min', 'ms(now) - at >= RIDE_CHECK.ANSWER_WAIT_MIN * 60_000', 'ms(now) - at >= 60_000'],
  ['share SMS with the OTP template', "templateId === String(c.templateId || '').trim() || ", ''],
]
if (process.env.MUTATE === '1') {
  const orig = fs.readFileSync(SRC, 'utf8')
  const restore = () => fs.writeFileSync(SRC, orig)
  process.on('SIGINT', () => { restore(); process.exit(130) })
  let caught = 0, missed = []
  try {
    for (const [name, from, to] of MUTATIONS) {
      const n = orig.split(from).length - 1
      if (n !== 1) { console.log(`SKIP  ${name}: pattern found ${n} times`); missed.push(name); continue }
      fs.writeFileSync(SRC, orig.replace(from, to))
      let failed = false
      try { execFileSync(process.execPath, [__filename], { env: { ...process.env, MUTATE: '' }, stdio: 'pipe' }) } catch { failed = true }
      restore()
      console.log(`${failed ? 'CAUGHT' : 'MISSED'}  ${name}`)
      if (failed) caught++; else missed.push(name)
    }
  } finally { restore() }
  console.log(`\nmutations caught ${caught}/${MUTATIONS.length}${missed.length ? ' — missed: ' + missed.join('; ') : ''}`)
  process.exit(missed.length ? 1 : 0)
}

// ── tests ────────────────────────────────────────────────────────────────────
const R = require(SRC)
let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const MIN = 60_000

// A point `m` metres north of (lat, lng).
const north = (p, m) => ({ lat: p.lat + m / 111_195, lng: p.lng })
const DROP = { lat: 26.2389, lng: 73.0243 }               // Jodhpur
const taxi = (extra = {}) => ({ status: 'ongoing', service: 'taxi', driverId: 'd1', dropLat: DROP.lat, dropLng: DROP.lng, ...extra })

// isLongStop
check('long stop at exactly N min, 600 m out', R.isLongStop({ stoppedMs: 8 * MIN, distM: 600, stopMinutes: 8 }))
check('no long stop at N min − 1 s', !R.isLongStop({ stoppedMs: 8 * MIN - 1000, distM: 600, stopMinutes: 8 }))
check('no long stop within 500 m of the target', !R.isLongStop({ stoppedMs: 30 * MIN, distM: 499, stopMinutes: 8 }))
check('no long stop while waiting at a booked stop', !R.isLongStop({ stoppedMs: 30 * MIN, distM: 5000, stopMinutes: 8, waitingAtStop: true }))
check('admin minutes respected (3)', R.isLongStop({ stoppedMs: 3 * MIN, distM: 5000, stopMinutes: 3 }))

// isDeviation
check('deviation at closest + 2001 m', R.isDeviation(5001, 3000))
check('no deviation at closest + 2000 m', !R.isDeviation(5000, 3000))
check('no deviation without a closest distance', !R.isDeviation(5000, undefined))

// stopMinutesFrom
check('stop minutes default 8', R.stopMinutesFrom(undefined) === 8 && R.stopMinutesFrom('') === 8)
check('stop minutes clamped 3–30', R.stopMinutesFrom(1) === 3 && R.stopMinutesFrom(99) === 30 && R.stopMinutesFrom(12) === 12)

// scope
check('taxi: both checks', JSON.stringify(R.rideCheckScope(taxi())) === JSON.stringify({ longStop: true, deviation: true }))
check('not ongoing: none', R.rideCheckScope(taxi({ status: 'arrived' })) === null)
check('demo: none', R.rideCheckScope(taxi({ isDemo: true })) === null)
check('rental / hire / parcel: none', ['rental', 'hire_driver', 'delivery'].every(s => R.rideCheckScope(taxi({ service: s })) === null))
check('outstation one-way en route: deviation only', JSON.stringify(R.rideCheckScope(taxi({ service: 'outstation', tripType: 'one_way', outstationPhase: 'enroute' }))) === JSON.stringify({ longStop: false, deviation: true }))
check('outstation round trip: none', R.rideCheckScope(taxi({ service: 'outstation', tripType: 'round_trip' })) === null)
check('outstation with waypoints: none', R.rideCheckScope(taxi({ service: 'outstation', multiStops: [{ lat: 1, lng: 1 }] })) === null)
check('no drop: none', R.rideCheckScope(taxi({ dropLat: 0, dropLng: 0 })) === null)

// target
const stopA = north(DROP, 3000)
check('target = next undone stop', R.rideTarget(taxi({ stops: [{ lat: stopA.lat, lng: stopA.lng, done: false }], currentStopIndex: 0 })).key === 'stop:0')
check('target = drop after the stops', R.rideTarget(taxi({ stops: [{ lat: stopA.lat, lng: stopA.lng, done: true }], currentStopIndex: 1 })).key === 'drop')

// cooldown / spam guard
const now = Date.parse('2026-12-17T10:00:00Z')
check('first check allowed', R.canRaiseCheck([], null, now))
check('blocked while one waits for the rider', !R.canRaiseCheck([{ at: new Date(now - 60 * MIN) }], null, now))
check('blocked 14 min after the last', !R.canRaiseCheck([{ at: new Date(now - 14 * MIN), riderAnswer: 'ok' }], null, now))
check('allowed 15 min after the last', R.canRaiseCheck([{ at: new Date(now - 15 * MIN), riderAnswer: 'ok' }], null, now))
check('lastCheckAt counts too', !R.canRaiseCheck([], new Date(now - 5 * MIN), now))
check('an escalated check does not block', R.canRaiseCheck([{ at: new Date(now - 20 * MIN), reviewAt: new Date(now - 15 * MIN) }], null, now))
check('at most 3 a ride', !R.canRaiseCheck([1, 2, 3].map(i => ({ at: new Date(now - i * 60 * MIN), riderAnswer: 'ok' })), null, now))

// answer window
check('review after 5 min unanswered', R.checkNeedsReview({ at: new Date(now - 5 * MIN) }, now))
check('no review at 4:59', !R.checkNeedsReview({ at: new Date(now - 5 * MIN + 1000) }, now))
check('no review once answered', !R.checkNeedsReview({ at: new Date(now - 30 * MIN), riderAnswer: 'ok' }, now))
check('no review twice', !R.checkNeedsReview({ at: new Date(now - 30 * MIN), reviewAt: new Date(now) }, now))

// pending question per side
const withChecks = taxi({ rideChecks: [{ _id: 'c1', kind: 'long_stop', at: new Date(now), riderAnswer: 'ok' }] })
check('rider answered: no rider question', R.pendingCheckFor(withChecks, 'rider') === null)
check('driver not answered: driver question', R.pendingCheckFor(withChecks, 'driver')?.id === 'c1')
check('ride over: no question', R.pendingCheckFor({ ...withChecks, status: 'completed' }, 'driver') === null)

// stepRideCheck — a ride simulated sample by sample (one every 15 s)
function simulate(ride, path, opts = {}) {
  let track = null, checks = [], t0 = now, out = []
  path.forEach((p, i) => {
    const t = t0 + i * 15_000
    const s = R.stepRideCheck({ ride: { ...ride, rideChecks: checks }, track, fix: { ...p, at: t }, now: t, stopMinutes: opts.stopMinutes || 8, checks })
    track = s.track
    if (s.incident) { checks = [...checks, { _id: 'c' + checks.length, kind: s.incident.kind, at: new Date(t), riderAnswer: opts.answer || undefined }]; out.push({ i, ...s.incident }) }
  })
  return out
}
const far = north(DROP, 6000)
// Standing still 6 km from the drop for 10 min (41 samples): one long stop at 8 min.
const still = simulate(taxi(), Array.from({ length: 41 }, () => far))
check('long stop raised once, at 8 min', still.length === 1 && still[0].kind === 'long_stop' && still[0].i === 32 && still[0].stoppedMin === 8, JSON.stringify(still))
// Same, but answered OK: not asked again for the same stop, even past the cooldown (32 min).
const still2 = simulate(taxi(), Array.from({ length: 130 }, () => far), { answer: 'ok' })
check('same stop never asked twice', still2.length === 1, JSON.stringify(still2))
// Creeping 100 m in 10 min (within 150 m) still counts as stopped.
const creep = simulate(taxi(), Array.from({ length: 41 }, (_, i) => north(far, i * 2.5)))
check('creeping within 150 m is a stop', creep.length === 1 && creep[0].kind === 'long_stop', JSON.stringify(creep))
// Moving 200 m every minute: never a long stop.
const moving = simulate(taxi(), Array.from({ length: 60 }, (_, i) => north(far, -Math.floor(i / 4) * 200 + 0)))
check('a moving car is not stopped', moving.length === 0, JSON.stringify(moving))
// Stopped 450 m from the drop: no check.
check('stop near the drop: no check', simulate(taxi(), Array.from({ length: 50 }, () => north(DROP, 450))).length === 0)
// Rental standing still: no check.
check('rental: no check', simulate(taxi({ service: 'rental' }), Array.from({ length: 50 }, () => far)).length === 0)
// Waiting at a booked stop: no check.
check('waiting at a stop: no check', simulate(taxi({ isWaitingAtStop: true }), Array.from({ length: 50 }, () => far)).length === 0)
// Driving toward the drop to 1 km, then away to 3.2 km: one deviation (+2.2 km).
const toward = Array.from({ length: 21 }, (_, i) => north(DROP, 6000 - i * 250))      // 6 km → 1 km
const away = Array.from({ length: 12 }, (_, i) => north(DROP, 1000 + (i + 1) * 200))  // 1.2 km → 3.4 km
const dev = simulate(taxi(), [...toward, ...away])
check('deviation raised once past +2 km', dev.length === 1 && dev[0].kind === 'deviation' && dev[0].extraKm > 2 && dev[0].extraKm < 2.4, JSON.stringify(dev))
// Outstation one-way: deviation yes, long stop no.
check('outstation: no long stop', simulate(taxi({ service: 'outstation', tripType: 'one_way', outstationPhase: 'enroute' }), Array.from({ length: 50 }, () => far)).length === 0)
check('outstation: deviation', simulate(taxi({ service: 'outstation', tripType: 'one_way', outstationPhase: 'enroute' }), [...toward, ...away]).length === 1)
// A stale fix (older than 2 min) is ignored.
const stale = R.stepRideCheck({ ride: taxi(), track: { target: 'drop', minM: 100, aLat: far.lat, aLng: far.lng, aAt: new Date(now - 30 * MIN) }, fix: { ...far, at: now - 3 * MIN }, now, stopMinutes: 8 })
check('stale fix ignored', !stale.incident && !stale.changed)
// A new target (stop reached) starts over.
const re = R.stepRideCheck({ ride: taxi({ stops: [{ lat: stopA.lat, lng: stopA.lng, done: true }], currentStopIndex: 1 }), track: { target: 'stop:0', minM: 50, aLat: far.lat, aLng: far.lng, aAt: new Date(now - 30 * MIN) }, fix: { ...far, at: now }, now, stopMinutes: 8 })
check('new target resets the track', re.changed && !re.incident && re.track.target === 'drop' && Math.abs(re.track.minM - 6000) < 5)

// night window (IST = UTC+5:30)
const ist = (h, m) => Date.UTC(2026, 11, 17, h, m) - 330 * MIN
check('21:59 IST is not night', !R.isNightIST(ist(21, 59)))
check('22:00 IST is night', R.isNightIST(ist(22, 0)))
check('02:30 IST is night', R.isNightIST(ist(2, 30)))
check('05:59 IST is night', R.isNightIST(ist(5, 59)))
check('06:00 IST is not night', !R.isNightIST(ist(6, 0)))
check('noon IST is not night', !R.isNightIST(ist(12, 0)))

// auto-share choice
check('off shares nothing', !R.autoShareApplies('off', ist(23, 0)) && !R.autoShareApplies(undefined, ist(23, 0)))
check('always shares at noon', R.autoShareApplies('always', ist(12, 0)))
check('night shares at 23:00, not at noon', R.autoShareApplies('night', ist(23, 0)) && !R.autoShareApplies('night', ist(12, 0)))
check('unknown mode → off', R.autoShareMode('sometimes') === 'off' && R.autoShareMode('night') === 'night')

// ride-share SMS
const link = 'https://goracabs.com/track/abcdefghijklmnopqrstuvwxyz012345'
check('template vars filled in order', R.tripShareMessage('', { name: 'Asha Verma', link }) === `GORA: Asha is on a Gora ride. Follow it live: ${link} - Gora Cabs`)
check('{#url#} and named placeholders', R.tripShareMessage('{name}: {#url#}', { name: 'Ravi', link }) === `Ravi: ${link}`)
check('no template id: not configured', R.tripShareSmsChannel({ provider: 'smsindori', smsindori: { templateId: 'OTP1' } }).ok === false)
check('OTP template id refused', R.tripShareSmsChannel({ provider: 'smsindori', smsindori: { templateId: 'T1', tripShareTemplateId: 'T1' } }).ok === false)
check('SOS template id refused', R.tripShareSmsChannel({ provider: 'msg91', msg91: { templateId: 'T1', sosTemplateId: 'S1', tripShareTemplateId: 'S1' } }).ok === false)
const okCh = R.tripShareSmsChannel({ provider: 'smsindori', smsindori: { templateId: 'T1', sosTemplateId: 'S1', tripShareTemplateId: 'R1' } })
check('own template id: configured', okCh.ok === true && okCh.templateId === 'R1' && okCh.loopback === false)
check('twilio needs no template', R.tripShareSmsChannel({ provider: 'twilio' }).ok === true)

console.log(`\n${pass} passed, ${fail} failed`)
process.exit(fail ? 1 : 0)
