// LOCAL ONLY — Go Home mode (lib/go-home) and the monthly earnings statement
// (lib/earnings-statement). No server needed: the TypeScript is loaded straight
// from lib/ through sucrase, against the LOCAL Mongo of .env.local. Throwaway
// drivers (phones 90078xxxxx) and their rides / ledger rows / passes; every row
// it creates is removed at the end (and any leftover at the start).
//
//   node scripts/test-go-home-statement.js              all sections
//   ONLY=fit,ladder node scripts/test-go-home-statement.js   some of: fit config uses ladder statement
//   MUTATE=1 node scripts/test-go-home-statement.js     break each key rule once, check a test fails, restore
//   WRITE_FIXTURE=1 node scripts/test-go-home-statement.js   also writes the reconciliation fixture the
//                                                         driver app's test reads (gora_driver/test/fixtures)
const fs = require('fs'), path = require('path'), Module = require('module')
const { spawnSync } = require('child_process')
const ROOT = path.join(__dirname, '..')
const env = fs.readFileSync(path.join(ROOT, '.env.local'), 'utf8')
const envVal = k => (env.split(/\r?\n/).find(l => l.startsWith(k + '=')) || '').slice(k.length + 1).trim().replace(/^["']|["']$/g, '')
process.env.MONGODB_URI = envVal('MONGODB_URI') || 'mongodb://localhost:27017/goraadmin'
if (!/^mongodb:\/\/(localhost|127\.0\.0\.1)/.test(process.env.MONGODB_URI)) { console.error('Refusing to run against a non-local MongoDB'); process.exit(2) }
delete process.env.ETA_MATRIX_DISPATCH   // never a paid Distance Matrix call from a test

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  // [name, file, from, to]
  ['fit rule: any progress fits', 'lib/go-home.ts', 'fits: progressKm >= needKm,', 'fits: progressKm >= 0,'],
  ['kind rule: scheduled rides match', 'lib/go-home.ts', 'GO_HOME.SERVICES.includes(key) && !scheduled &&', 'GO_HOME.SERVICES.includes(key) &&'],
  ['arrival does not end the mode', 'lib/go-home.ts', ') <= GO_HOME.ARRIVE_KM) {', ') <= -1) {'],
  ['daily limit not enforced', 'lib/go-home.ts', "'goHomeUses.count': { $lt: cfg.usesPerDay }", "'goHomeUses.count': { $lt: 99 }"],
  ['ladder ignores Go Home', 'lib/dispatch.ts', ' && goHomeAllows(d, ride, goHome, scheduled, now))', ')'],
  ['accept / feed ignore Go Home', 'lib/dispatch.ts', '  if (driver.goHome?.active) {\n    const gh = goHomeConfigFrom', '  if (false) {\n    const gh = goHomeConfigFrom'],
  ['statement months in UTC, not IST', 'lib/earnings-statement.ts', "const start = new Date(Date.parse(range.from + 'T00:00:00Z') - IST_MS)", "const start = new Date(Date.parse(range.from + 'T00:00:00Z'))"],
  ['net ignores Captain Pass', 'lib/earnings-statement.ts', 'netEarnings: t.earning + t.incentive - passTotal,', 'netEarnings: t.earning + t.incentive,'],
  ['withdrawals ignore returned holds', 'lib/earnings-statement.ts', '.reduce((s, l) => s + l.debit - l.credit, 0)', '.reduce((s, l) => s + l.debit, 0)'],
]
if (process.env.MUTATE === '1') {
  let caught = 0
  for (const [name, file, from, to] of MUTATIONS) {
    const p = path.join(ROOT, file)
    const src = fs.readFileSync(p, 'utf8')
    const n = src.split(from).length - 1
    if (n !== 1) { console.log(`SKIP  ${name}: pattern found ${n} times`); continue }
    fs.writeFileSync(p, src.replace(from, to))
    let r
    try {
      r = spawnSync(process.execPath, [__filename], { env: { ...process.env, MUTATE: '', WRITE_FIXTURE: '' }, encoding: 'utf8', timeout: 180_000 })
    } finally { fs.writeFileSync(p, src) }
    const failed = r.status !== 0
    if (failed) caught++
    const firstFail = (r.stdout || '').split('\n').find(l => l.startsWith('FAIL')) || (r.stderr || '').split('\n')[0] || ''
    console.log(`${failed ? 'CAUGHT' : 'MISSED'}  ${name}${failed ? '  -- ' + firstFail.slice(0, 140) : ''}`)
  }
  console.log(`\n${caught}/${MUTATIONS.length} mutations caught`)
  process.exit(caught === MUTATIONS.length ? 0 : 1)
}

// ── TypeScript loader (sucrase + the @/ alias) ───────────────────────────────
const resolve0 = Module._resolveFilename
Module._resolveFilename = function (req, parent, ...rest) {
  if (req.startsWith('@/')) req = path.join(ROOT, req.slice(2))
  return resolve0.call(this, req, parent, ...rest)
}
require(path.join(ROOT, 'node_modules/sucrase/dist/register')).registerTS()
const mongoose = require(path.join(ROOT, 'node_modules/mongoose'))
const { connectDB } = require(path.join(ROOT, 'lib/mongodb.ts'))
const GH = require(path.join(ROOT, 'lib/go-home.ts'))
const dispatch = require(path.join(ROOT, 'lib/dispatch.ts'))
const { istRange } = require(path.join(ROOT, 'lib/driver-earnings.ts'))
const ST = require(path.join(ROOT, 'lib/earnings-statement.ts'))
const Driver = require(path.join(ROOT, 'models/Driver.ts')).default
const Ride = require(path.join(ROOT, 'models/Ride.ts')).default
const Transaction = require(path.join(ROOT, 'models/Transaction.ts')).default
const DriverSubscription = require(path.join(ROOT, 'models/DriverSubscription.ts')).default
const Settings = require(path.join(ROOT, 'models/Settings.ts')).default

const ONLY = (process.env.ONLY || '').split(',').filter(Boolean)
const on = s => !ONLY.length || ONLY.includes(s)
let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 300) } catch { return String(o) } }
const { ObjectId } = mongoose.Types
const PHONE = '90078'
const TAG = 'GH-STATEMENT-TEST'

// Ahmedabad-ish points. 0.01° lng ≈ 1.02 km at this latitude.
const LAT = 23.03
const P = lng => ({ lat: LAT, lng })
const HOME = P(72.68)                       // the driver's place, ~10.8 km east
const PICKUP = P(72.58)
const EAST_DROP = P(72.66)                  // ~2 km from HOME: a big step towards it
const WEST_DROP = P(72.50)                  // away from HOME
const cfgOn = { enabled: true, usesPerDay: 2, maxHours: 2 }

async function cleanup() {
  const ds = await Driver.find({ phone: { $regex: '^' + PHONE } }).select('_id').lean()
  const ids = ds.map(d => d._id)
  if (ids.length) {
    await Ride.deleteMany({ driverId: { $in: ids } })
    await Transaction.deleteMany({ driverId: { $in: ids } })
    await DriverSubscription.deleteMany({ driverId: { $in: ids } })
  }
  await Ride.deleteMany({ riderName: TAG })
  await Driver.deleteMany({ phone: { $regex: '^' + PHONE } })
}

function testFit() {
  const from = P(72.575)
  const before = GH.goHomeFit(HOME, from, HOME).beforeKm
  check('fit: drop 2 km from home, driver ~10.8 km away → fits', GH.goHomeFit(HOME, from, EAST_DROP).fits)
  check('fit: drop away from home → no', !GH.goHomeFit(HOME, from, WEST_DROP).fits)
  // needKm = max(1.5, 25 % of ~10.76) ≈ 2.69: a drop just under / over that step.
  const need = Math.max(GH.GO_HOME.MIN_PROGRESS_KM, before * GH.GO_HOME.MIN_PROGRESS_PCT / 100)
  const kmPerDeg = before / (HOME.lng - from.lng)
  const justIn = P(from.lng + (need + 0.1) / kmPerDeg), justOut = P(from.lng + (need - 0.1) / kmPerDeg)
  check('fit: a step just over the 25 % bar fits', GH.goHomeFit(HOME, from, justIn).fits, S(GH.goHomeFit(HOME, from, justIn)))
  check('fit: a step just under it does not', !GH.goHomeFit(HOME, from, justOut).fits, S(GH.goHomeFit(HOME, from, justOut)))
  // Near home the 1.5 km floor rules: 3 km out, a 1.2 km step is not enough.
  const near = P(72.68 - 3 / kmPerDeg)
  check('fit: 3 km out, a 1.2 km step is under the 1.5 km floor', !GH.goHomeFit(HOME, near, P(near.lng + 1.2 / kmPerDeg)).fits)
  check('fit: 3 km out, a 2 km step fits', GH.goHomeFit(HOME, near, P(near.lng + 2 / kmPerDeg)).fits)
  check('fit: a drop far past home is not "towards" it', !GH.goHomeFit(HOME, from, P(72.68 + 12 / kmPerDeg)).fits)

  check('kind: instant taxi', GH.goHomeRideKind({ service: 'taxi' }, false))
  check('kind: instant parcel', GH.goHomeRideKind({ service: 'delivery' }, false))
  check('kind: no service = taxi', GH.goHomeRideKind({}, false))
  check('kind: not outstation / rental / hire', ['outstation', 'rental', 'hire_driver'].every(s => !GH.goHomeRideKind({ service: s }, false)))
  check('kind: not a ride booked for later', !GH.goHomeRideKind({ service: 'taxi' }, true))
  check('kind: not a round trip', !GH.goHomeRideKind({ service: 'taxi', tripType: 'round_trip' }, false))

  const now = new Date()
  const mode = (extra = {}) => ({ active: true, lat: HOME.lat, lng: HOME.lng, startedAt: new Date(now - 60_000), expiresAt: new Date(+now + 3600e3), ...extra })
  const driverAt = (lng, g = mode()) => ({ _id: new ObjectId(), currentLat: LAT, currentLng: lng, goHome: g })
  check('live: on, in time, away from home', GH.goHomeLive(driverAt(72.575), cfgOn, now).live)
  check('live: not active → off', !GH.goHomeLive(driverAt(72.575, { active: false }), cfgOn, now).live)
  check('live: past its time → expired', GH.goHomeLive(driverAt(72.575, mode({ expiresAt: new Date(now - 1) })), cfgOn, now).end === 'expired')
  check('live: within 1 km of home → arrived', GH.goHomeLive(driverAt(72.672), cfgOn, now).end === 'arrived')
  check('live: admin turned it off → disabled', GH.goHomeLive(driverAt(72.575), { ...cfgOn, enabled: false }, now).end === 'disabled')

  const ride = (drop, extra = {}) => ({ service: 'taxi', pickupLat: PICKUP.lat, pickupLng: PICKUP.lng, dropLat: drop.lat, dropLng: drop.lng, ...extra })
  const d = driverAt(72.575)
  check('allows: towards home', GH.goHomeAllows(d, ride(EAST_DROP), cfgOn, false, now))
  check('allows: not away from home', !GH.goHomeAllows(d, ride(WEST_DROP), cfgOn, false, now))
  check('allows: not a ride without a drop', !GH.goHomeAllows(d, { service: 'taxi', pickupLat: LAT, pickupLng: 72.58 }, cfgOn, false, now))
  check('allows: not a rental even towards home', !GH.goHomeAllows(d, ride(EAST_DROP, { service: 'rental' }), cfgOn, false, now))
  check('allows: mode off → every ride', GH.goHomeAllows(driverAt(72.575, { active: false }), ride(WEST_DROP, { service: 'rental' }), cfgOn, true, now))
  check('allows: mode expired → every ride', GH.goHomeAllows(driverAt(72.575, mode({ expiresAt: new Date(now - 1) })), ride(WEST_DROP), cfgOn, false, now))
}

function testConfig() {
  const c0 = GH.goHomeConfigFrom({})
  check('config: defaults on, 2 uses, 2 h', c0.enabled && c0.usesPerDay === 2 && c0.maxHours === 2, S(c0))
  check('config: 0 uses = off', !GH.goHomeConfigFrom({ driverApp: { goHome: { usesPerDay: 0 } } }).enabled)
  check('config: switch off = off', !GH.goHomeConfigFrom({ driverApp: { goHome: { enabled: false, usesPerDay: 3 } } }).enabled)
  const c1 = GH.goHomeConfigFrom({ driverApp: { goHome: { usesPerDay: 50, maxHours: 99 } } })
  check('config: clamped to 10 uses / 12 h', c1.usesPerDay === 10 && c1.maxHours === 12, S(c1))
  const bad = v => GH.cleanGoHomeSettings({ driverApp: { goHome: v } })
  check('settings save: 11 uses refused', !!bad({ usesPerDay: 11 }))
  check('settings save: 1.5 uses refused', !!bad({ usesPerDay: 1.5 }))
  check('settings save: 0.25 h refused', !!bad({ maxHours: 0.25 }))
  check('settings save: 1.75 h refused (half hours)', !!bad({ maxHours: 1.75 }))
  check('settings save: "yes" for on refused', !!bad({ enabled: 'yes' }))
  const ok = { driverApp: { goHome: { enabled: true, usesPerDay: '3', maxHours: '1.5', junk: 1 } } }
  check('settings save: good values kept as numbers, junk dropped', GH.cleanGoHomeSettings(ok) === null && S(ok.driverApp.goHome) === S({ enabled: true, usesPerDay: 3, maxHours: 1.5 }), S(ok))
  check('settings save: other sections untouched', GH.cleanGoHomeSettings({ general: { x: 1 } }) === null)

  const now = new Date('2026-12-17T06:00:00Z')
  const months = ST.statementMonths(now)
  check('statement: 12 months, newest first', months.length === 12 && months[0] === '2026-12' && months[11] === '2026-01', S(months))
  const dec = ST.statementRange('2026-12', now)
  check('statement: this month runs to today (IST)', dec.from === '2026-12-01' && dec.to === '2026-12-17', S(dec))
  check('statement: a whole past month', S(ST.statementRange('2026-02', now)) === S({ month: '2026-02', from: '2026-02-01', to: '2026-02-28' }))
  check('statement: 13 months back refused', !!ST.statementRange('2025-12', now).error)
  check('statement: next month refused', !!ST.statementRange('2027-01', now).error)
  check('statement: junk refused', !!ST.statementRange('2026-13', now).error && !!ST.statementRange('nov', now).error)
  // IST late evening on the 31st is already the next month.
  check('statement: IST month at 23:45 UTC on Nov 30 is December', ST.istMonth(new Date('2026-11-30T19:00:00Z')) === '2026-12')
}

const baseDriver = (n, extra = {}) => ({
  name: 'GH Test ' + n, phone: PHONE + String(n).padStart(5, '0'), status: 'approved', isOnline: true,
  selectedVehicleTypeName: 'GH Test Cab', vehicleType: 'GH Test Cab', currentLat: LAT, currentLng: 72.575,
  locationUpdatedAt: new Date(), walletBalance: 5000, gender: 'male', acceptsTaxi: true, acceptsDelivery: true,
  subscriptionActive: true, subscriptionExpiresAt: new Date(Date.now() + 86400e3), ...extra,
})

async function testUses() {
  const d = await Driver.create(baseDriver(1))
  const now = new Date()
  const dest = { lat: HOME.lat, lng: HOME.lng, address: 'Home' }
  const r1 = await GH.startGoHome(d._id, dest, cfgOn, P(72.575), now)
  check('uses: first start works', r1.ok && r1.driver.goHome.active && r1.driver.goHomeUses.count === 1, S(r1))
  check('uses: ends after the time limit', r1.ok && +new Date(r1.driver.goHome.expiresAt) === +now + 2 * 3600e3)
  const r2 = await GH.startGoHome(d._id, dest, cfgOn, null, now)
  check('uses: a second start while on is refused (no use spent)', !r2.ok && r2.code === 'GO_HOME_ACTIVE')
  check('uses: ended by the driver', await GH.endGoHome(d._id, 'driver', now))
  const r3 = await GH.startGoHome(d._id, dest, cfgOn, null, now)
  check('uses: second use of the day works', r3.ok && r3.driver.goHomeUses.count === 2, S(r3))
  await GH.endGoHome(d._id, 'driver', now)
  const r4 = await GH.startGoHome(d._id, dest, cfgOn, null, now)
  check('uses: third use refused (2 a day)', !r4.ok && r4.code === 'GO_HOME_LIMIT', S(r4))
  const tomorrow = new Date(now.getTime() + 86400e3)
  const r5 = await GH.startGoHome(d._id, dest, cfgOn, null, tomorrow)
  check('uses: next IST day starts again at 1', r5.ok && r5.driver.goHomeUses.count === 1, S(r5 && r5.driver && r5.driver.goHomeUses))
  await GH.endGoHome(d._id, 'driver', tomorrow)
  // Two taps at once spend one use.
  const d2 = await Driver.create(baseDriver(2))
  const both = await Promise.all([GH.startGoHome(d2._id, dest, cfgOn, null, now), GH.startGoHome(d2._id, dest, cfgOn, null, now)])
  const after = await Driver.findById(d2._id).lean()
  check('uses: two taps at once spend one use', both.filter(x => x.ok).length === 1 && after.goHomeUses.count === 1, S(after.goHomeUses))
  check('uses: off by admin → refused', (await GH.startGoHome(d2._id, dest, { ...cfgOn, enabled: false }, null, now)).code === 'GO_HOME_OFF')

  // Auto-off: a ride completed since it started, dropping near home.
  const d3 = await Driver.create(baseDriver(3))
  const s3 = await GH.startGoHome(d3._id, dest, cfgOn, null, new Date(Date.now() - 60_000))
  let lean3 = await Driver.findById(d3._id).lean()
  let st = await GH.settleGoHome(lean3, cfgOn, new Date())
  check('settle: still on with no ride done', s3.ok && st.live, S(st))
  await Ride.collection.insertOne({ riderName: TAG, driverId: d3._id, status: 'completed', service: 'taxi', completedAt: new Date(), pickupLat: LAT, pickupLng: 72.58, dropLat: LAT, dropLng: 72.67 })
  lean3 = await Driver.findById(d3._id).lean()
  st = await GH.settleGoHome(lean3, cfgOn, new Date())
  const stored3 = await Driver.findById(d3._id).lean()
  check('settle: a ride dropped them near home → off', !st.live && st.end === 'completed_near' && !stored3.goHome.active && stored3.goHome.endReason === 'completed_near', S(stored3.goHome))
  // Expiry is written back too.
  const d4 = await Driver.create(baseDriver(4))
  await GH.startGoHome(d4._id, dest, { ...cfgOn, maxHours: 0.5 }, null, new Date(Date.now() - 3600e3))
  const st4 = await GH.settleGoHome(await Driver.findById(d4._id).lean(), cfgOn, new Date())
  const stored4 = await Driver.findById(d4._id).lean()
  check('settle: past its time → off (expired)', !st4.live && stored4.goHome.endReason === 'expired' && !stored4.goHome.active, S(stored4.goHome))
  const view = GH.goHomeView(stored4, cfgOn, new Date())
  check('view: says how it ended and the uses left', view.active === false && view.lastEnd.reason === 'expired' && view.usesLeft === 1, S(view))
}

async function testLadder() {
  const now = new Date()
  const withMode = await Driver.create(baseDriver(11))
  const plain = await Driver.create(baseDriver(12, { currentLng: 72.576 }))
  await GH.startGoHome(withMode._id, { lat: HOME.lat, lng: HOME.lng, address: 'Home' }, cfgOn, null, now)
  const ride = (drop, extra = {}) => ({
    _id: new ObjectId(), riderName: TAG, status: 'pending', service: 'taxi', vehicleType: 'GH Test Cab', paymentMode: 'online',
    pickupLat: PICKUP.lat, pickupLng: PICKUP.lng, dropLat: drop.lat, dropLng: drop.lng, createdAt: now, rejectedBy: [], ...extra,
  })
  const ids = async r => new Set((await dispatch.candidatesFor(r)).map(c => String(c.id)))
  const east = await ids(ride(EAST_DROP))
  check('ladder: a ride towards home is offered to the Go Home driver', east.has(String(withMode._id)), S([...east]))
  check('ladder: … and to the other driver', east.has(String(plain._id)))
  const west = await ids(ride(WEST_DROP))
  check('ladder: a ride away from home skips the Go Home driver', !west.has(String(withMode._id)), S([...west]))
  check('ladder: … the other driver still gets it', west.has(String(plain._id)), S([...west]))
  const rental = await ids(ride(EAST_DROP, { service: 'rental' }))
  check('ladder: a rental is not offered while Go Home is on', !rental.has(String(withMode._id)))

  // The one rule for the pending feed and accept.
  const settings = await dispatch.cachedGlobalSettings()
  const mode = await Driver.findById(withMode._id).lean()
  const other = await Driver.findById(plain._id).lean()
  const base = await dispatch.driverEligibleFor(other, ride(WEST_DROP), { settings, now })
  check('accept: baseline — the other driver may take the westward ride', base === null, S(base))
  const no = await dispatch.driverEligibleFor(mode, ride(WEST_DROP), { settings, now })
  check('accept: refused away from home (GO_HOME_MISMATCH)', no && no.code === 'GO_HOME_MISMATCH' && no.status === 403, S(no))
  const yes = await dispatch.driverEligibleFor(mode, ride(EAST_DROP), { settings, now })
  check('accept: allowed towards home', yes === null, S(yes))
  const sched = await dispatch.driverEligibleFor(mode, ride(EAST_DROP, { createdAt: now, scheduledAt: new Date(+now + 20 * 60_000) }), { settings, now })
  check('accept: a taxi booked for later is held back', sched && sched.code === 'GO_HOME_MISMATCH', S(sched))
  const off = await dispatch.driverEligibleFor({ ...mode, goHome: { ...mode.goHome, active: false } }, ride(WEST_DROP), { settings, now })
  check('accept: once turned off, every ride again', off === null, S(off))
  const offBySettings = await dispatch.driverEligibleFor(mode, ride(WEST_DROP), { settings: { ...(settings || {}), driverApp: { ...((settings || {}).driverApp || {}), goHome: { enabled: false } } }, now })
  check('accept: admin switch off frees the driver at once', offBySettings === null, S(offBySettings))
}

// ── Statement fixture: November 2026 (IST), asked on 17 Dec 2026 ─────────────
async function testStatement() {
  const d = await Driver.create(baseDriver(21, { name: 'GH Statement Captain', serialNo: 4321, vehicleRegistrationNumber: 'gj01ab1234', zoneName: 'Ahmedabad' }))
  const id = d._id
  const ride = (completedAt, f) => ({ riderName: TAG, driverId: id, status: 'completed', completedAt: new Date(completedAt), createdAt: new Date(completedAt), service: 'taxi', paymentMode: 'cash', tip: 0, autoToll: 0, parkingCharge: 0, tollCharge: 0, distance: 5, duration: 15, ...f })
  await Ride.collection.insertMany([
    // 00:15 IST on 1 Nov (still 31 Oct in UTC): November.
    ride('2026-10-31T18:45:00Z', { driverEarning: 180, commissionAmount: 20, distance: 5.2, duration: 14 }),
    // fare 250 − 25 commission + 30 tip + 15 toll + 40 parking = 310
    ride('2026-11-10T09:00:00Z', { paymentMode: 'online', driverEarning: 310, commissionAmount: 25, tip: 30, autoToll: 15, parkingCharge: 40 }),
    ride('2026-11-15T12:00:00Z', { service: 'delivery', paymentMode: 'wallet', driverEarning: 90, commissionAmount: 10 }),
    ride('2026-11-20T05:00:00Z', { service: 'outstation', driverEarning: 1800, commissionAmount: 200, tollCharge: 120, distance: 140, duration: 180 }),
    // 23:30 IST on 30 Nov: November.
    ride('2026-11-30T18:00:00Z', { driverEarning: 100, commissionAmount: 12 }),
    // 00:30 IST on 1 Dec: December, not November.
    ride('2026-11-30T19:00:00Z', { driverEarning: 999, commissionAmount: 99 }),
    // Cancelled: never counted.
    { ...ride('2026-11-12T10:00:00Z', { driverEarning: 50, commissionAmount: 5 }), status: 'cancelled' },
  ])
  const tx = (at, type, amount) => ({ driverId: id, type, amount, description: TAG, createdAt: new Date(at), updatedAt: new Date(at) })
  await Transaction.collection.insertMany([
    tx('2026-11-15T10:00:00Z', 'incentive', 200),
    tx('2026-11-30T19:30:00Z', 'incentive', 100),          // 1 Dec IST
    tx('2026-11-10T09:01:00Z', 'ride_earning', 310),
    tx('2026-10-31T18:46:00Z', 'commission', -20),         // 1 Nov IST
    tx('2026-11-12T08:00:00Z', 'withdrawal_hold', -500),
    tx('2026-11-13T08:00:00Z', 'withdrawal_released', 500), // rejected: given back
    tx('2026-11-25T08:00:00Z', 'withdrawal_hold', -300),
    tx('2026-11-05T08:00:00Z', 'subscription', -235),
    tx('2026-10-31T18:00:00Z', 'recharge', 1000),          // 31 Oct IST
  ])
  await DriverSubscription.collection.insertMany([
    { driverId: id, planName: 'Weekly Pass', price: 199, gstAmount: 36, total: 235, paidVia: 'wallet', durationDays: 7, createdAt: new Date('2026-11-05T08:00:00Z') },
    { driverId: id, planName: 'Weekly Pass', price: 199, gstAmount: 36, total: 235, paidVia: 'wallet', durationDays: 7, createdAt: new Date('2026-12-02T08:00:00Z') },
  ])

  const now = new Date('2026-12-17T06:00:00Z')
  const s = await ST.buildStatement(await Driver.findById(id).lean(), '2026-11', now)
  // What the Earnings screen's Month view asks for the same month.
  const e = await istRange(String(id), '2026-11-01', '2026-11-30')
  const sm = s.summary, et = e.totals

  // (1) The statement is the Earnings screen's numbers.
  for (const [a, b] of [['rides', 'rides'], ['rideEarnings', 'earning'], ['cash', 'cash'], ['online', 'online'], ['commission', 'commission'], ['tips', 'tips'], ['incentives', 'incentive'], ['distanceKm', 'distanceKm']]) {
    check(`reconcile: statement ${a} = Earnings screen ${b}`, sm[a] === et[b], `${sm[a]} vs ${et[b]}`)
  }
  check('reconcile: total = Earnings screen earning + incentive', sm.totalEarnings === et.earning + et.incentive)
  check('reconcile: the day rows are the Earnings screen chart', s.days.length === e.days.length && s.days.every((x, i) => x.date === e.days[i].date && x.earnings === e.days[i].earning && x.rides === e.days[i].rides && x.incentive === e.days[i].incentive))

  // (2) The right rides / rows, hand-counted from the fixture above.
  check('figures: 5 rides (IST month edges, no cancelled one)', sm.rides === 5, S(sm))
  check('figures: ride earnings 2480', sm.rideEarnings === 2480)
  check('figures: commission 267, tips 30, tolls 15, parking 40', sm.commission === 267 && sm.tips === 30 && sm.tolls === 15 && sm.parking === 40, S(sm))
  check('figures: billed 2747 = fares 2662 + tips + tolls + parking', sm.grossFares === 2747 && sm.fares === 2662)
  check('figures: billed − commission = ride earnings', sm.grossFares - sm.commission === sm.rideEarnings)
  check('figures: cash 2080 + online 400 = ride earnings', sm.cash === 2080 && sm.online === 400 && sm.cash + sm.online === sm.rideEarnings)
  check('figures: incentives 200 (1 Dec IST one left out)', sm.incentives === 200)
  check('figures: Captain Pass 235 (one in November)', sm.captainPass === 235 && s.captainPasses.length === 1 && s.captainPasses[0].gst === 36)
  check('figures: net = 2480 + 200 − 235 = 2445', sm.totalEarnings === 2680 && sm.netEarnings === 2445, S(sm))
  check('figures: outstation tolls in hand 120, not in earnings', sm.outstationTolls === 120)
  const svc = Object.fromEntries(s.services.map(x => [x.service, x]))
  check('services: taxi 3 / parcel 1 / outstation 1, in that order', s.services.map(x => `${x.service}:${x.rides}`).join(',') === 'taxi:3,delivery:1,outstation:1', S(s.services))
  check('services: add up to the totals', s.services.reduce((a, x) => a + x.earnings, 0) === sm.rideEarnings && s.services.reduce((a, x) => a + x.commission, 0) === sm.commission && s.services.reduce((a, x) => a + x.grossFares, 0) === sm.grossFares)
  check('services: taxi earnings 590, billed 647', svc.taxi && svc.taxi.earnings === 590 && svc.taxi.grossFares === 647, S(svc.taxi))
  check('wallet: credits 1010, debits 1055', s.wallet.credits === 1010 && s.wallet.debits === 1055 && s.wallet.net === -45, S(s.wallet))
  check('wallet: withdrawals 300 (500 requested and given back, 300 kept)', s.wallet.withdrawals === 300, S(s.wallet))
  check('wallet: the 31 Oct IST recharge is not in November', !s.wallet.lines.some(l => l.type === 'recharge'))
  const day = k => s.days.find(x => x.date === k)
  check('days: 1 Nov has the 00:15 IST ride; 30 Nov the 23:30 one', day('2026-11-01').rides === 1 && day('2026-11-01').earnings === 180 && day('2026-11-30').earnings === 100)
  check('days: 15 Nov has the incentive', day('2026-11-15').incentive === 200 && day('2026-11-15').earnings === 90)
  check('days: all 30 days of November', s.days.length === 30 && s.from === '2026-11-01' && s.to === '2026-11-30')
  check('captain: name, GC id, plate upper-cased', s.captain.name === 'GH Statement Captain' && s.captain.captainId === 'GC-004321' && s.captain.vehicleNumber === 'GJ01AB1234', S(s.captain))
  // December so far: the 1 Dec IST ride and incentive.
  const dec = await ST.buildStatement(await Driver.findById(id).lean(), '2026-12', now)
  check('december: the 00:30 IST ride and the 1 Dec incentive', dec.summary.rides === 1 && dec.summary.rideEarnings === 999 && dec.summary.incentives === 100 && dec.to === '2026-12-17', S(dec.summary))

  if (process.env.WRITE_FIXTURE === '1') {
    const out = path.join(ROOT, '..', 'gora_driver', 'test', 'fixtures', 'earnings_statement_reconcile.json')
    fs.mkdirSync(path.dirname(out), { recursive: true })
    const clean = JSON.parse(JSON.stringify({ now: now.toISOString(), month: '2026-11', earnings: { range: e }, statement: s }))
    // Throwaway ids only — no real rider / driver data in the fixture.
    for (const r of clean.earnings.range.rides) { delete r.riderPhone; delete r.driverPhone }
    fs.writeFileSync(out, JSON.stringify(clean, null, 1) + '\n')
    console.log('wrote', path.relative(path.join(ROOT, '..'), out))
  }
}

;(async () => {
  try {
    if (on('fit')) testFit()
    if (on('config')) testConfig()
    if (on('uses') || on('ladder') || on('statement')) {
      await connectDB()
      await cleanup()
      // Settings this run depends on: the admin's Go Home switches are read
      // from Settings{key:'global'}; it must not have the feature off here.
      const g = await Settings.findOne({ key: 'global' }).select('driverApp').lean()
      if (g && g.driverApp && g.driverApp.goHome) console.log('note: local settings.driverApp.goHome =', S(g.driverApp.goHome))
      try {
        if (on('uses')) await testUses()
        if (on('ladder')) await testLadder()
        if (on('statement')) await testStatement()
      } finally { await cleanup() }
    }
  } catch (e) {
    fail++
    console.log('FAIL  crashed: ' + (e && e.stack || e))
  }
  console.log(`\n${pass} passed, ${fail} failed`)
  await mongoose.disconnect().catch(() => {})
  process.exit(fail ? 1 : 0)
})()
