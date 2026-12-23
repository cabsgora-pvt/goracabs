// LOCAL ONLY — analysis-3 fix round 2026-12-23 (B1–B27):
//   B1   vehicle documents / ticket screenshots sent as FULL upload URLs
//   B2   /complete refuses a parcel / rental / hire whose own end step has not run
//   B3–B5 driver account-request, fcm-token, sos-contacts: live session (tokenVersion)
//   B4   register/bank: live account, locked once submitted / approved
//   B6   register/submit keeps an approved captain approved
//   B7   wallet block in the dispatch filter + going online (LOW_WALLET)
//   B8   restoreAutoOffline runs the go-online checks; CANCEL_LIMIT in the accept rule
//   B9   stops: one waiting stop at a time; the wait bill ends when the captain left
//   B10  extra-km waive refused while a prepaid shortfall is unpaid
//   B12  driver history / ride detail carry the cancellation fee split
//   B13  incentives count in the period of the ride's completion
//   B14  pending feed: far-off bookings cannot push open requests out
//   B15  arrived: no ETA learning from bookings / back-to-back rides
//   B16  redispatch clears afterRideId
//   B17  track by raw ride id: reduced data, never for new rider apps
//   B18  ride GET refuses a logged-out admin token
//   B19  "Login as zone admin" ends with the super admin's session
//   B20  request-payment only for online rides (or a prepaid shortfall)
//   B21  Captain Pass bought via Razorpay: same plan rule as the webhook
//   B22  hire end: amountDue nets the coupon
//   B23  wallet balances snapped to whole paise
//   B24  a lapsed female offer moves on (the ladder is not closed)
//   B25  rider pushes in the rider's language (fcm-token language)
//   B26  push for a booking accepted more than 60 min ahead
//   B27  dispatch reads only drivers in a box around the pickup
//
// Talks to the LOCAL dev server (`npx next dev -p 3200`, BASE below) for the
// routes and to the LOCAL Mongo of .env.local for fixtures and checks; the
// lib parts run in-process (sucrase). Refuses a non-local Mongo or server.
// No SMS, no FCM (FCM env removed), Razorpay never called. Throwaway rows:
// drivers / users with phones 90122400xx and everything of theirs, rides named
// An31223*, document type an31223_rc, incentive rules / plans named An31223*,
// a zone admin and two admins with an31223 e-mails, rate-limit buckets of this
// run's ids and test IP; all removed at the end (and at the start), and the
// collection counts compared before / after.
//
//   node scripts/test-an3-1223.js
//   SECTIONS=stop,wallet node scripts/test-an3-1223.js   only some sections
//   MUTATE=1 node scripts/test-an3-1223.js   break each fix once (the dev server
//                                           reloads it), check a test fails, restore
const fs = require('fs'), path = require('path'), crypto = require('crypto')
const { spawnSync } = require('child_process')
const Module = require('module')
const ROOT = path.join(__dirname, '..')
const BASE = process.env.BASE || 'http://127.0.0.1:3200'
if (!/^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(BASE)) { console.error('Refusing to run against a non-local server'); process.exit(2) }

const env = fs.readFileSync(path.join(ROOT, '.env.local'), 'utf8')
const envVal = k => (env.split(/\r?\n/).find(l => l.startsWith(k + '=')) || '').slice(k.length + 1).trim().replace(/^["']|["']$/g, '')
process.env.MONGODB_URI = envVal('MONGODB_URI') || 'mongodb://localhost:27017/goraadmin'
process.env.JWT_SECRET = envVal('JWT_SECRET')
if (!/^mongodb:\/\/(localhost|127\.0\.0\.1)[:/]/.test(process.env.MONGODB_URI)) { console.error('Refusing to run against a non-local MongoDB'); process.exit(2) }
if (!process.env.JWT_SECRET) { console.error('No JWT_SECRET in .env.local'); process.exit(2) }
for (const k of ['FCM_PROJECT_ID', 'FCM_CLIENT_EMAIL', 'FCM_PRIVATE_KEY', 'ETA_MATRIX_DISPATCH']) delete process.env[k]
process.env.RAZORPAY_API_BASE = 'http://127.0.0.1:9'   // never Razorpay, even if a stub is missed

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  // [name, file, from, to, section]
  ['B1 vehicle doc full URL not normalised', 'lib/vehicle-docs.ts', 'const path = uploadPath(url)', 'const path = url', 'b1'],
  ['B1 ticket screenshot full URL refused', 'lib/support-attachments.ts', "const url = uploadPath(String(v ?? '').trim()) || ''", "const url = String(v ?? '').trim()", 'b1'],
  ['B2 unfinished job completes', 'lib/settlement.ts', 'if (unfinished) return { status: 409, body: unfinished }', '', 'b2'],
  ['B3/B5 driver session ignores tokenVersion', 'lib/auth.ts', "  if (a.status === 'deleted') return DENY.ACCOUNT_DELETED\n  if (!tvMatches(p, a.tv)) return DENY.SESSION_REVOKED\n  return { ok: true, id: String(p.id), payload: p, status: a.status, tv: a.tv }", "  if (a.status === 'deleted') return DENY.ACCOUNT_DELETED\n  return { ok: true, id: String(p.id), payload: p, status: a.status, tv: a.tv }", 'sess'],
  ['B4 bank step not locked', 'app/api/auth/driver/register/bank/route.ts', 'if (registrationLocked(current)) {', 'if (false) {', 'sess'],
  ['B6 submit resets an approved captain', 'app/api/auth/driver/register/submit/route.ts', "{ _id: payload.id, registrationStep: 'bank', status: { $in: ['pending', 'rejected'] } },", "{ _id: payload.id, registrationStep: 'bank' },", 'sess'],
  ['B7 dispatch filter without the wallet block', 'lib/dispatch.ts', 'if (da.walletBlockEnabled !== false && Number.isFinite(maxNeg)) floors.push(-maxNeg)', '', 'wallet'],
  ['B7 cash filter drops a missing balance', 'lib/dispatch.ts', '? { $or: [{ walletBalance: { $gte: floor } }, { walletBalance: null }] }', '? { walletBalance: { $gte: floor } }', 'wallet'],
  ['B7 LOW_WALLET without maxNegativeWallet', 'lib/driver-gates.ts', 'minWallet: -maxNeg, maxNegativeWallet: maxNeg,', 'minWallet: -maxNeg,', 'wallet'],
  ['B7 feed walletBlocked without numbers', 'app/api/rides/driver/pending/route.ts', '        maxNegativeWallet: maxNeg,\n', '', 'wallet'],
  ['B8 restore ignores the wallet', 'lib/dispatch.ts', '  if (await onlineWalletProblem(d)) return false\n  if (walletBlockProblem(d, await cachedGlobalSettings())) return false\n', '', 'wallet'],
  ['B8 restore brings a blocked captain online', 'lib/dispatch.ts', "_id: driverId, isOnline: false, status: 'approved',", '_id: driverId, isOnline: false,', 'wallet'],
  ['B8 accept rule ignores the cancel limit', 'lib/dispatch.ts', 'if (driver.isDemo !== true && driver.cancelBlockedDay && driver.cancelBlockedDay === istYmd(now.getTime())', 'if (false && driver.cancelBlockedDay === istYmd(now.getTime())', 'wallet'],
  ['B9 two stops waiting', 'app/api/rides/[id]/stop/route.ts', 'if (waitingIndex >= 0) {', 'if (false) {', 'stop'],
  ['B9 near resume cut too', 'lib/stop-wait.ts', 'if (Math.min(...fixDistancesM) <= STOP_NEAR_M) return nowMs', '', 'stop'],
  ['B9 far resume billed to the tap', 'lib/stop-wait.ts', 'return Math.max(started, Math.min(nowMs, lastNear + STOP_NEAR_PING_MS))', 'return nowMs', 'stop'],
  ['B9 pings do not track the stop', 'app/api/auth/driver/location/route.ts', 'await trackStopNear(String(payload.id), la, ln, new Date(update.locationUpdatedAt)).catch(', 'await Promise.resolve().catch(', 'stop'],
  ['B9 ping guard never matches (indexed path $ne null)', 'lib/stop-wait.ts', "[`stops.${i}.reachedAt`]: { $type: 'date' } },", '[`stops.${i}.reachedAt`]: { $ne: null } },', 'stop'],
  ['B9 far pings move lastNearAt', 'lib/stop-wait.ts', 'if (distanceKm({ lat, lng }, { lat: s.lat, lng: s.lng }) * 1000 > STOP_NEAR_M) return false', '', 'stop'],
  ['B10 waive during an unpaid shortfall', 'lib/ride-admin-refund.ts', "if (leased.prepaidShortfall && leased.paymentStatus !== 'paid') {", 'if (false) {', 'waive'],
  ['B12 history without the fee split', 'lib/driver-ride-fields.ts', "'cancellationFeeWallet', 'cancellationDriverCredit',", '', 'hist'],
  ['B13 incentive window open-ended', 'lib/incentives.ts', ' || new Date(ride.completedAt) >= to) return false', ') return false', 'inc'],
  ['B13 settlement pays for today', 'lib/settlement.ts', 'try { await payIncentivesAfterRide(r.driverId, r.completedAt ? new Date(r.completedAt) : new Date()) }', 'try { await payIncentivesAfterRide(r.driverId) }', 'inc'],
  ['B14 feed query without the due window', 'app/api/rides/driver/pending/route.ts', 'return { ...br, scheduledAt: notAfter, departureAt: notAfter, hireStartAt: notAfter }', 'return br', 'feed'],
  ['B15 arrived learns from bookings', 'app/api/rides/[id]/arrived/route.ts', 'if (existing.acceptedAt && !isScheduledRide(existing) && !existing.afterRideId) {', 'if (existing.acceptedAt) {', 'arrived'],
  ['B16 redispatch keeps afterRideId', 'lib/redispatch.ts', "  'afterRideId',\n", '', 'redispatch'],
  ['B17 raw id for a new rider app', 'app/api/rides/track/[id]/route.ts', "if (legacyId && ride.riderAppVersion) return withCors({ error: 'Ride not found' }, 404)", '', 'track'],
  ['B17 raw id shows the area', 'app/api/rides/track/[id]/route.ts', 'pickupAddress: cityOf(ride.pickupAddress),', 'pickupAddress: areaOf(ride.pickupAddress),', 'track'],
  ['B18 logged-out admin reads rides', 'app/api/rides/[id]/route.ts', 'if (isAdminPayload(asUser) && !(await requireAdmin(req))) asUser = null', '', 'admin'],
  ['B19 impersonation outlives the admin', 'lib/zone-admin.ts', 'if (payload.impersonatedBy && !(payload.impAdminId && await adminTokenLive(String(payload.impAdminId), payload.impAdminTv))) {', 'if (false) {', 'admin'],
  ['B20 cash ride asked to pay online', 'app/api/rides/[id]/request-payment/route.ts', "if (cur.paymentMode !== 'online' && !shortfallDue) {", 'if (false) {', 'pay'],
  ['B21 gateway pass refused for an inactive plan', 'app/api/auth/driver/subscription/buy/route.ts', 'if (!plan || (!paidViaGateway && !plan.isActive))', 'if (!plan || !plan.isActive)', 'pass'],
  ['B22 hire amountDue before the coupon', 'app/api/rides/[id]/hire/route.ts', "const amountDue = ride.hirePhase === 'completed' && ride.paymentMode === 'cash' ? cashDueFor(ride) : 0", "const amountDue = ride.hirePhase === 'completed' && ride.paymentMode === 'cash' ? Math.round(ride.totalFare || 0) : 0", 'hire'],
  ['B23 no paise snap', 'lib/paise.ts', 'if (r === value || id == null) return value', 'return value', 'paise'],
  ['B23 snap overwrites a newer balance', 'lib/paise.ts', 'const res = await Model.updateOne({ _id: id, [field]: value }, { $set: { [field]: r } })', 'const res = await Model.updateOne({ _id: id }, { $set: { [field]: r } })', 'paise'],
  ['B24 lapsed female offer closes the ladder', 'lib/dispatch.ts', '...lapsedOfferees(ride, now), ...(exclude || [])])', '...lapsedOfferees(ride, now)])', 'ladder'],
  ['B25 rider push not localised', 'lib/push.ts', 'if (msg.riderI18n) {', 'if (false) {', 'i18n'],
  ['B25 rider language never used', 'lib/rider-i18n.ts', "const tpl = (l && l !== 'en' && (e as any)[l]) || e.en", 'const tpl = e.en', 'i18n'],
  ['B25 language alone not saved', 'app/api/auth/user/fcm-token/route.ts', 'if (language) await User.updateOne({ _id: auth.id }, { $set: { appLanguage: language } })', '', 'i18n'],
  ['B25 language alone refused', 'app/api/auth/user/fcm-token/route.ts', 'if (token.length > 4096 || (!token && !hasLanguage))', 'if (token.length > 4096 || !token)', 'i18n'],
  ['B26 booking push says an ETA', 'lib/accept-push.ts', 'if (isScheduledRide(ride) && due.getTime() - now.getTime() > SCHEDULED_ACCEPT_PUSH_MIN * 60_000) {', 'if (false) {', 'i18n'],
  ['B27 box too small', 'lib/dispatch.ts', 'const d = (km * 1.05 + 0.5) / R', 'const d = (km * 0.5) / R', 'box'],
]
const sleep = ms => new Promise(r => setTimeout(r, ms))
if (process.env.MUTATE === '1') {
  (async () => {
    let bad = 0
    const only = (process.env.ONLY_MUT || '').split(',').filter(Boolean).map(Number)
    for (const [i, [name, rel, from0, to0, section]] of MUTATIONS.entries()) {
      if (only.length && !only.includes(i + 1)) continue
      const file = path.join(ROOT, rel)
      const orig = fs.readFileSync(file, 'utf8')
      // Files with CRLF line ends: the patterns are written with \n.
      const crlf = orig.includes('\r\n')
      const from = crlf ? from0.replace(/\r?\n/g, '\r\n') : from0
      const to = crlf ? to0.replace(/\r?\n/g, '\r\n') : to0
      const n = orig.split(from).length - 1
      if (n !== 1) { console.log(`SKIP?   ${i + 1}. ${name}: pattern found ${n} times`); bad++; continue }
      let r
      try {
        fs.writeFileSync(file, orig.replace(from, () => to))
        await sleep(3000)   // let the dev server see the change
        r = spawnSync(process.execPath, [__filename], { env: { ...process.env, MUTATE: '', SECTIONS: section }, encoding: 'utf8', timeout: 600_000 })
      } finally {
        fs.writeFileSync(file, orig)
        await sleep(3000)
      }
      const failed = r.status !== 0
      const firstFail = (r.stdout || '').split('\n').find(l => l.startsWith('FAIL')) || (r.stderr || '').split('\n')[0] || ''
      console.log(`${failed ? 'CAUGHT ' : 'MISSED '}  ${i + 1}. ${name}${failed ? `  (${firstFail.slice(6, 120)})` : ''}`)
      if (!failed) bad++
    }
    console.log(bad ? `\n${bad} mutation(s) not caught` : '\nevery mutation was caught')
    process.exit(bad ? 1 : 0)
  })()
  return
}

// ── TypeScript loader (in-process parts) ─────────────────────────────────────
require(path.join(ROOT, 'node_modules/sucrase/dist/register')).registerTS()
const origResolve = Module._resolveFilename
Module._resolveFilename = function (request, ...rest) {
  if (request.startsWith('@/')) request = path.join(ROOT, request.slice(2))
  return origResolve.call(this, request, ...rest)
}
const req = p => require(path.join(ROOT, p))
const mongoose = req('node_modules/mongoose')
const jwt = req('node_modules/jsonwebtoken')
const bcrypt = req('node_modules/bcryptjs')
const { connectDB } = req('lib/mongodb.ts')
const Driver = req('models/Driver.ts').default
const User = req('models/User.ts').default
const Ride = req('models/Ride.ts').default
const SupportTicket = req('models/SupportTicket.ts').default
const PushNotification = req('models/PushNotification.ts').default
const Upload = req('models/Upload.ts').default
const DocumentType = req('models/DocumentType.ts').default
const AdminAudit = req('models/AdminAudit.ts').default
const Admin = req('models/Admin.ts').default
const RateLimit = req('models/RateLimit.ts').default
const WalletTransaction = req('models/WalletTransaction.ts').default
const Transaction = req('models/Transaction.ts').default
const AccountRequest = req('models/AccountRequest.ts').default
const SOSContact = req('models/SOSContact.ts').default
const IncentiveRule = req('models/IncentiveRule.ts').default
const IncentivePayout = req('models/IncentivePayout.ts').default
const SubscriptionPlan = req('models/SubscriptionPlan.ts').default
const DriverSubscription = req('models/DriverSubscription.ts').default
const ZoneAdmin = req('models/ZoneAdmin.ts').default
const ZoneAdminActivity = req('models/ZoneAdminActivity.ts').default

let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const note = s => console.log(`NOTE  ${s}`)
const S = o => { try { return JSON.stringify(o).slice(0, 500) } catch { return String(o) } }
const { ObjectId } = mongoose.Types
const IST = 330 * 60_000, DAY = 86_400_000, MIN = 60_000
const PHONE = n => `90122400${String(n).padStart(2, '0')}`
const PHONE_RE = /^90122400\d\d$/
const TAG = 'An31223'
const TAG_RE = /^An31223/
const VT = 'An31223 Cab'
const DOCKEY = 'an31223_rc'
const ADMIN_EMAIL = 'an31223-test@local.invalid'
const ADMIN2_EMAIL = 'an31223-tv@local.invalid'
const ZA_EMAIL = 'an31223-zone@local.invalid'
const ADMIN_PWD = crypto.randomBytes(12).toString('hex')
const rnd = () => crypto.randomInt(1, 254)
const IP = `10.${rnd()}.${rnd()}.${rnd()}`
// Zones that exist only as ids on this test's drivers / rides, one per
// dispatch scenario so they never see each other's captains.
const Z = { main: String(new ObjectId()), feed: String(new ObjectId()), ladder: String(new ObjectId()), rd: String(new ObjectId()), inc1: String(new ObjectId()), inc2: String(new ObjectId()) }
const ZONES = Object.values(Z)
const day = n => new Date(Date.now() + IST + n * DAY).toISOString().slice(0, 10)
const dmy = s => s.split('-').reverse().join('-')
const RUN = (process.env.SECTIONS || '').split(',').filter(Boolean)
const on = s => !RUN.length || RUN.includes(s)

// ── HTTP ─────────────────────────────────────────────────────────────────────
const tok = (type, id, extra = {}) => jwt.sign({ id: String(id), type, tv: 0, ...extra }, process.env.JWT_SECRET, { expiresIn: 1800 })
async function http(method, url, token, body, headers = {}) {
  const res = await fetch(BASE + url, {
    method,
    headers: { 'content-type': 'application/json', 'x-forwarded-for': IP, ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  let j = {}; try { j = await res.json() } catch {}
  return { s: res.status, j }
}

// ── fixtures / cleanup ───────────────────────────────────────────────────────
const COLLS = ['drivers', 'users', 'rides', 'supporttickets', 'pushnotifications', 'uploads', 'documenttypes', 'adminaudits', 'admins', 'ratelimits',
  'wallettransactions', 'transactions', 'accountrequests', 'soscontacts', 'incentiverules', 'incentivepayouts', 'subscriptionplans',
  'driversubscriptions', 'zoneadmins', 'zoneadminactivities', 'faceverifications', 'tripsharelogs', 'fleetledgers']
async function counts() {
  const db = mongoose.connection.db
  const out = {}
  for (const c of COLLS) out[c] = await db.collection(c).countDocuments()
  return out
}
const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
async function cleanup() {
  const drivers = await Driver.find({ phone: PHONE_RE }).select('_id').lean()
  const users = await User.find({ phone: PHONE_RE }).select('_id').lean()
  const dids = drivers.map(d => d._id), uids = users.map(u => u._id)
  const ids = [...dids, ...uids].map(String)
  const rides = await Ride.find({ $or: [{ riderId: { $in: uids } }, { driverId: { $in: dids } }, { riderName: TAG_RE }, { zoneId: { $in: ZONES } }] }).select('_id').lean()
  const rids = rides.map(r => r._id)
  const tickets = await SupportTicket.find({ $or: [{ userId: { $in: uids } }, { driverId: { $in: dids } }, { rideId: { $in: rids } }] }).select('_id').lean()
  const tids = tickets.map(t => String(t._id))
  await SupportTicket.deleteMany({ _id: { $in: tids } })
  await PushNotification.deleteMany({ $or: [{ targetUserId: { $in: ids } }, { ticketId: { $in: tids } }] })
  await Upload.deleteMany({ ownerId: { $in: ids } })
  await WalletTransaction.deleteMany({ userId: { $in: uids } })
  await Transaction.deleteMany({ $or: [{ driverId: { $in: dids } }, { rideId: { $in: rids } }] })
  await AccountRequest.deleteMany({ userId: { $in: [...dids, ...uids] } })
  await SOSContact.deleteMany({ $or: [{ ownerId: { $in: ids } }, { name: TAG_RE }] })
  await IncentivePayout.deleteMany({ driverId: { $in: dids } })
  await IncentiveRule.deleteMany({ title: TAG_RE })
  await DriverSubscription.deleteMany({ driverId: { $in: dids } })
  await SubscriptionPlan.deleteMany({ name: TAG_RE })
  const db = mongoose.connection.db
  for (const c of ['faceverifications', 'tripsharelogs', 'fleetledgers']) {
    await db.collection(c).deleteMany({ $or: [{ driverId: { $in: dids } }, { rideId: { $in: rids } }, { rideId: { $in: rids.map(String) } }] }).catch(() => {})
  }
  const zas = await ZoneAdmin.find({ email: ZA_EMAIL }).select('_id').lean()
  if (zas.length) {
    await ZoneAdminActivity.deleteMany({ zoneAdminId: { $in: zas.map(z => z._id) } }).catch(() => {})
    await ZoneAdmin.deleteMany({ _id: { $in: zas.map(z => z._id) } })
  }
  const idAlt = [...ids, ...rids.map(String), ...tids]
  const rx = [...idAlt, esc(IP)].join('|')
  if (rx) {
    await RateLimit.deleteMany({ _id: { $regex: rx } }).catch(() => {})
    await AdminAudit.deleteMany({ $or: [{ path: { $regex: rx } }, { target: { $regex: rx } }] })
  }
  await Ride.deleteMany({ _id: { $in: rids } })
  await Ride.deleteMany({ $or: [{ riderName: TAG_RE }, { zoneId: { $in: ZONES } }] })
  await DocumentType.deleteMany({ key: DOCKEY })
  await Driver.deleteMany({ _id: { $in: dids } })
  await User.deleteMany({ _id: { $in: uids } })
  const admins = await Admin.find({ email: { $in: [ADMIN_EMAIL, ADMIN2_EMAIL] } }).select('_id').lean()
  if (admins.length) {
    await AdminAudit.deleteMany({ adminId: { $in: admins.map(a => a._id) } })
    await RateLimit.deleteMany({ _id: { $regex: admins.map(a => String(a._id)).join('|') } }).catch(() => {})
    await Admin.deleteMany({ _id: { $in: admins.map(a => a._id) } })
  }
}

const ORIGIN = { lat: 23.0225, lng: 72.5714 }
const offset = (p, eastM, northM = 0) => ({ lat: p.lat + northM / 111320, lng: p.lng + eastM / (111320 * Math.cos(p.lat * Math.PI / 180)) })
const baseDriver = (n, extra = {}) => ({
  name: `An31223 Captain ${n}`, phone: PHONE(n), status: 'approved', registrationStep: 'submitted',
  selectedVehicleTypeName: VT, vehicleType: VT, walletBalance: 5000, acceptsTaxi: true,
  subscriptionActive: true, subscriptionExpiresAt: new Date(Date.now() + 2 * DAY), subscriptionZoneId: '',
  zoneId: Z.main,
  ...extra,
})
const newDriver = (n, extra = {}) => Driver.create(baseDriver(n, extra))
const newUser = (n, extra = {}) => User.create({ name: `An31223 Rider ${n}`, phone: PHONE(n), ...extra })
const rideBase = (extra = {}) => ({
  riderName: TAG, vehicleType: VT, zoneId: Z.main, service: 'taxi', paymentMode: 'cash', fare: 200,
  pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 0.05, dropLng: ORIGIN.lng + 0.05,
  pickupAddress: 'An31223 pickup', dropAddress: 'An31223 drop',
  ...extra,
})
let adminDoc = null
const adminTok = () => jwt.sign({ id: String(adminDoc._id), email: adminDoc.email, role: 'admin', type: 'admin', tv: 0, n: crypto.randomBytes(4).toString('hex') }, process.env.JWT_SECRET, { expiresIn: 1800 })
const PWD = { 'x-admin-password': ADMIN_PWD }
const uploadName = (ext = 'jpg') => `${Date.now()}${crypto.randomInt(100, 999)}-${crypto.randomBytes(6).toString('hex')}.${ext}`
async function ownUpload(owner, mime = 'image/jpeg') {
  const name = uploadName()
  await Upload.create({ name, ownerType: 'driver', ownerId: String(owner._id), mime })
  return name
}

// ── B1 ───────────────────────────────────────────────────────────────────────
async function testB1() {
  const { checkVehicleDocs, requiredVehicleDocs } = req('lib/vehicle-docs.ts')
  const { cleanTicketAttachments } = req('lib/support-attachments.ts')
  await DocumentType.create({ key: DOCKEY, name: 'An31223 RC', category: 'vehicle', vehicleTypes: [VT], needsBack: true, needsNumber: true, isActive: true, required: true, order: 999 })
  const d = await newDriver(1), other = await newDriver(2)
  const required = await requiredVehicleDocs(VT)
  check('B1 setup: the vehicle type asks for this test\'s document', required.some(t => t.key === DOCKEY), S(required.map(t => t.key)))
  const posted = []
  for (const t of required) {
    const f = await ownUpload(d), b = await ownUpload(d)
    posted.push({ type: t.key, frontUrl: `http://127.0.0.1:3200/api/files/${f}`, backUrl: `https://goracabs.example/api/files/${b}`, number: 'AB1234', expiry: dmy(day(400)) })
  }
  const r = await checkVehicleDocs(posted, VT, String(d._id))
  check('B1 vehicle docs sent as full upload URLs → accepted', !!r.docs && r.docs.length === required.length, S(r))
  check('B1 stored as the relative /api/files/<name> path (no host kept)', !!r.docs && r.docs.every(x => /^\/api\/files\/[^/]+$/.test(x.frontUrl) && (x.backUrl == null || /^\/api\/files\/[^/]+$/.test(x.backUrl))), S(r.docs))
  const rel = posted.map(p => ({ ...p, frontUrl: new URL(p.frontUrl).pathname, backUrl: new URL(p.backUrl).pathname }))
  const r1 = await checkVehicleDocs(rel, VT, String(d._id))
  check('B1 relative paths still accepted (older apps)', !!r1.docs && r1.docs.length === required.length, S(r1))
  const foreign = await ownUpload(other)
  const r2 = await checkVehicleDocs(posted.map(p => p.type === DOCKEY ? { ...p, frontUrl: `http://127.0.0.1:3200/api/files/${foreign}` } : p), VT, String(d._id))
  check('B1 another captain\'s upload as a full URL → missing', !!r2.missing && r2.missing.some(m => m.type === DOCKEY), S(r2))
  const r3 = await checkVehicleDocs(posted.map(p => p.type === DOCKEY ? { ...p, frontUrl: 'https://evil.example/x.jpg' } : p), VT, String(d._id))
  check('B1 an outside link → missing', !!r3.missing && r3.missing.some(m => m.type === DOCKEY), S(r3))

  const shot = await ownUpload(d)
  const t1 = await cleanTicketAttachments([`https://goracabs.com/api/files/${shot}`], { type: 'driver', id: String(d._id) })
  check('B1 ticket screenshot as a full URL → kept as its path', !!t1.urls && t1.urls.length === 1 && t1.urls[0] === `/api/files/${shot}`, S(t1))
  const t2 = await cleanTicketAttachments([`https://goracabs.com/api/files/${foreign}`], { type: 'driver', id: String(d._id) })
  check('B1 ticket: a stranger\'s file as a full URL still refused', !!t2.error, S(t2))
}

// ── B2 ───────────────────────────────────────────────────────────────────────
async function testB2(adm) {
  const d = await newDriver(3), u = await newUser(53)
  const dt = tok('driver', d._id)
  const mk = extra => Ride.create(rideBase({ riderId: u._id, driverId: d._id, driverName: 'An31223 Captain 3', status: 'ongoing', startedAt: new Date(), acceptedAt: new Date(), ...extra }))
  const complete = (id, t = dt, h = {}) => http('POST', `/api/rides/${id}/complete`, t, {}, h)
  const wallet0 = (await Driver.findById(d._id).lean()).walletBalance
  for (const [label, extra, code] of [
    ['parcel in transit', { service: 'delivery', deliveryPhase: 'in_transit' }, 'DELIVERY_NOT_FINISHED'],
    ['parcel collected', { service: 'delivery', deliveryPhase: 'collected' }, 'DELIVERY_NOT_FINISHED'],
    ['rental running', { service: 'rental', rentalPhase: 'ongoing', packageHours: 2, packageKm: 20 }, 'RENTAL_NOT_ENDED'],
    ['hire running', { service: 'hire_driver', hirePhase: 'ongoing', hireTotalHours: 2 }, 'HIRE_NOT_ENDED'],
  ]) {
    const ride = await mk(extra)
    const r = await complete(ride._id)
    const after = await Ride.findById(ride._id).lean()
    check(`B2 ${label}: driver /complete → 409 ${code}, ride still ongoing, nothing settled`, r.s === 409 && r.j.code === code && after.status === 'ongoing' && after.paymentStatus !== 'paid', S(r))
  }
  check('B2 the refused completions moved no money (driver wallet unchanged)', (await Driver.findById(d._id).lean()).walletBalance === wallet0)
  const done = await mk({ service: 'delivery', deliveryPhase: 'delivered', deliveryFinalFare: 200 })
  let r = await complete(done._id)
  check('B2 parcel delivered → /complete 200 (as before)', r.s === 200 && (await Ride.findById(done._id).lean()).status === 'completed', S(r))
  const ret = await mk({ service: 'delivery', deliveryPhase: 'returned', deliveryFinalFare: 200 })
  r = await complete(ret._id)
  check('B2 parcel returned → /complete 200', r.s === 200, S(r))
  const ended = await mk({ service: 'rental', rentalPhase: 'completed', packageHours: 2, packageKm: 20 })
  r = await complete(ended._id)
  check('B2 rental ended → /complete 200', r.s === 200, S(r))
  const taxi = await mk({})
  r = await complete(taxi._id)
  check('B2 taxi → /complete 200 (unchanged)', r.s === 200, S(r))
  const forced = await mk({ service: 'rental', rentalPhase: 'ongoing', packageHours: 2, packageKm: 20 })
  r = await complete(forced._id, adm, { 'x-admin-override': '1' })
  check('B2 admin force-complete of a running rental → 200 (override kept)', r.s === 200 && (await Ride.findById(forced._id).lean()).status === 'completed', S(r))
}

// ── B3–B6 sessions / registration ────────────────────────────────────────────
const BANK = { accountHolderName: 'An31223 New', bankName: 'New Bank', accountNumber: '999988887777', ifscCode: 'NEWB0000001' }
async function completeDocs() {
  const types = await DocumentType.find({ isActive: true, required: { $ne: false } }).lean()
  return types.map(t => ({ type: t.key, name: t.name, number: 'AB1234', frontUrl: `/api/files/${uploadName()}`, backUrl: `/api/files/${uploadName()}`, expiryDate: day(400), status: 'verified' }))
}
async function testSessions() {
  const dTv = await newDriver(4, { tokenVersion: 1 })
  const dBlk = await newDriver(5, { status: 'blocked' })
  const dDel = await newDriver(6, { status: 'deleted', deletedAt: new Date() })
  const oldBank = { accountHolderName: 'An31223 Old', bankName: 'Old Bank', accountNumber: '111122223333', ifscCode: 'OLDB0000001', accountType: 'savings' }
  const dAppr = await newDriver(7, { bankDetails: oldBank })
  const dPend = await newDriver(8, { status: 'pending', registrationStep: 'bank' })
  const docs = await completeDocs()
  const dSub = await newDriver(9, { status: 'approved', registrationStep: 'bank', documents: docs })
  const dRej = await newDriver(10, { status: 'rejected', registrationStep: 'bank', documents: docs })
  const dSubPend = await newDriver(11, { status: 'pending', registrationStep: 'submitted', bankDetails: oldBank })
  const sos = await SOSContact.create({ name: 'An31223 Contact', phone: '9000000000', relation: 'friend', addedBy: 'driver', ownerId: String(dTv._id) })
  const ar = await AccountRequest.create({ userType: 'driver', userId: dTv._id, kind: 'delete', status: 'pending', reason: 'An31223' })

  // tokenVersion 1 on the account, the token from before (tv 0): signed out elsewhere.
  const t = tok('driver', dTv._id)
  for (const [name, m, url, body] of [
    ['account-request GET', 'GET', '/api/auth/driver/account-request'],
    ['account-request POST', 'POST', '/api/auth/driver/account-request', { kind: 'delete', reason: 'other' }],
    ['account-request DELETE', 'DELETE', `/api/auth/driver/account-request?id=${ar._id}`],
    ['fcm-token', 'POST', '/api/auth/driver/fcm-token', { token: 'an31223-revoked-token' }],
    ['sos-contacts GET', 'GET', '/api/auth/driver/sos-contacts'],
    ['sos-contacts POST', 'POST', '/api/auth/driver/sos-contacts', { name: 'An31223 X', phone: '9000000001' }],
    ['sos-contacts DELETE', 'DELETE', `/api/auth/driver/sos-contacts/${sos._id}`],
    ['register/bank', 'POST', '/api/auth/driver/register/bank', BANK],
    ['register/submit', 'POST', '/api/auth/driver/register/submit', {}],
  ]) {
    const r = await http(m, url, t, body)
    check(`B3–B6 signed out elsewhere: ${name} → 401 SESSION_REVOKED`, r.s === 401 && r.j.code === 'SESSION_REVOKED', S(r))
  }
  const dTvNow = await Driver.findById(dTv._id).lean()
  check('B3/B5 revoked token changed nothing (contact kept, request still pending, no token, no bank)',
    !!(await SOSContact.findById(sos._id).lean()) && (await AccountRequest.findById(ar._id).lean()).status === 'pending'
    && (await AccountRequest.countDocuments({ userId: dTv._id })) === 1 && !dTvNow.fcmToken && !dTvNow.bankDetails?.accountNumber, S(dTvNow))
  const t1 = tok('driver', dTv._id, { tv: 1 })
  let r = await http('GET', '/api/auth/driver/sos-contacts', t1)
  check('B5 the current session (tv 1) still reads its contacts', r.s === 200, S(r))

  // Blocked: may still ask for deletion, read requests and keep push; not register.
  const tb = tok('driver', dBlk._id)
  r = await http('GET', '/api/auth/driver/account-request', tb)
  check('B3 blocked captain: account-request GET → 200 (may still ask for deletion)', r.s === 200, S(r))
  r = await http('POST', '/api/auth/driver/fcm-token', tb, { token: 'an31223-blocked-token' })
  check('B5 blocked captain: fcm-token → 200, saved', r.s === 200 && (await Driver.findById(dBlk._id).lean()).fcmToken === 'an31223-blocked-token', S(r))
  r = await http('POST', '/api/auth/driver/register/bank', tb, BANK)
  check('B4 blocked captain: register/bank → 403 ACCOUNT_BLOCKED', r.s === 403 && r.j.code === 'ACCOUNT_BLOCKED', S(r))
  const tdel = tok('driver', dDel._id)
  r = await http('GET', '/api/auth/driver/account-request', tdel)
  check('B3 deleted account: account-request GET → 403 ACCOUNT_DELETED', r.s === 403 && r.j.code === 'ACCOUNT_DELETED', S(r))
  r = await http('POST', '/api/auth/driver/fcm-token', tdel, { token: 'an31223-deleted-token' })
  check('B5 deleted account: fcm-token → 403 ACCOUNT_DELETED, not saved', r.s === 403 && !(await Driver.findById(dDel._id).lean()).fcmToken, S(r))

  // B4: the bank step once the registration is submitted / approved.
  r = await http('POST', '/api/auth/driver/register/bank', tok('driver', dAppr._id), BANK)
  let a = await Driver.findById(dAppr._id).lean()
  check('B4 approved captain: register/bank → 409 REGISTRATION_LOCKED, bank details unchanged, still approved', r.s === 409 && r.j.code === 'REGISTRATION_LOCKED' && a.bankDetails?.accountNumber === oldBank.accountNumber && a.status === 'approved', S({ r, bank: a.bankDetails, status: a.status }))
  r = await http('POST', '/api/auth/driver/register/bank', tok('driver', dSubPend._id), BANK)
  a = await Driver.findById(dSubPend._id).lean()
  check('B4 submitted, waiting for review: register/bank → 409, bank unchanged', r.s === 409 && r.j.code === 'REGISTRATION_LOCKED' && a.bankDetails?.accountNumber === oldBank.accountNumber, S(r))
  r = await http('POST', '/api/auth/driver/register/bank', tok('driver', dPend._id), BANK)
  a = await Driver.findById(dPend._id).lean()
  check('B4 still registering (pending at the bank step): saved and submitted (as before)', r.s === 200 && a.bankDetails?.accountNumber === BANK.accountNumber && a.registrationStep === 'submitted' && a.status === 'pending', S({ r, a: { s: a.status, st: a.registrationStep } }))

  // B6: submit.
  r = await http('POST', '/api/auth/driver/register/submit', tok('driver', dSub._id), {})
  a = await Driver.findById(dSub._id).lean()
  check('B6 approved captain at the old bank step: submit → 200, stays approved, step submitted', r.s === 200 && a.status === 'approved' && a.registrationStep === 'submitted', S({ r, s: a.status, st: a.registrationStep }))
  r = await http('POST', '/api/auth/driver/register/submit', tok('driver', dRej._id), {})
  a = await Driver.findById(dRej._id).lean()
  check('B6 rejected captain resubmitting: back to pending (as before)', r.s === 200 && a.status === 'pending' && a.registrationStep === 'submitted', S({ r, s: a.status }))
}

// ── B7 / B8 wallet block, restore, cancel limit ─────────────────────────────
async function testWallet() {
  const dispatch = req('lib/dispatch.ts')
  const { walletFloorFor, driverFilterFor, restoreAutoOffline, driverEligibleFor, cachedGlobalSettings } = dispatch
  const { walletBlockProblem, warmServiceWalletMins, serviceWalletMin } = req('lib/driver-gates.ts')
  const { warmVehicleTiers } = req('lib/vehicle-tiers.ts')
  const ss = req('lib/safety-settings.ts')
  await warmServiceWalletMins(); await warmVehicleTiers(); await ss.safetySettings()
  const S0 = await cachedGlobalSettings()
  const da = S0?.driverApp || {}
  const maxNeg = Math.abs(Number(da.maxNegativeWallet ?? 500))
  if (da.walletBlockEnabled === false) { check('local settings: wallet block on (needed by these checks)', false, S(da)); return }
  if (serviceWalletMin('taxi') > 0) note(`taxi has a service wallet minimum (${serviceWalletMin('taxi')}): floors below include it`)
  const svc = serviceWalletMin('taxi')
  const onlineFloor = Math.max(-maxNeg, svc > 0 ? svc : -Infinity)
  check('B7 walletFloorFor: online ride → the wallet block (-maxNegativeWallet)', walletFloorFor({ service: 'taxi', paymentMode: 'online' }, S0) === onlineFloor)
  check('B7 walletFloorFor: cash ride → 0', walletFloorFor({ service: 'taxi', paymentMode: 'cash' }, S0) === Math.max(0, svc))
  if (!(svc > 0)) check('B7 walletFloorFor: block switched off, online ride → no floor', walletFloorFor({ service: 'taxi', paymentMode: 'online' }, { driverApp: { walletBlockEnabled: false } }) === null)
  check('B7 walletBlockProblem: block switched off → null', walletBlockProblem({ walletBalance: -10_000 }, { driverApp: { walletBlockEnabled: false } }) === null)

  const bals = [-(maxNeg + 100), -(maxNeg - 100), 0, null, 100]
  const ws = []
  for (const [i, b] of bals.entries()) {
    const w = await newDriver(12 + i, b == null ? {} : { walletBalance: b })
    if (b == null) await Driver.collection.updateOne({ _id: w._id }, { $unset: { walletBalance: 1 } })
    ws.push(w)
  }
  const pick = async ride => (await Driver.find({ $and: [driverFilterFor(ride, S0), { _id: { $in: ws.map(w => w._id) } }] }).select('_id').lean()).map(x => String(x._id)).sort()
  const want = idx => idx.map(i => String(ws[i]._id)).sort()
  const online = rideBase({ paymentMode: 'online' }), cash = rideBase({ paymentMode: 'cash' })
  if (!(svc > 0)) {
    check('B7 dispatch filter, online ride: captains below the wallet block left out', S(await pick(online)) === S(want([1, 2, 3, 4])), S({ got: await pick(online), want: want([1, 2, 3, 4]) }))
    check('B7 dispatch filter, cash ride: ≥ ₹0 or no balance stored', S(await pick(cash)) === S(want([2, 3, 4])), S({ got: await pick(cash), want: want([2, 3, 4]) }))
  }

  // The go-online refusal below the block (lib/driver-gates walletBlockProblem).
  const wb = walletBlockProblem({ walletBalance: -(maxNeg + 100.4), acceptsTaxi: true }, S0)
  check('B7 walletBlockProblem below the block: LOW_WALLET, walletBlocked, minWallet -500, maxNegativeWallet 500, walletBalance, amountNeeded 101',
    !!wb && wb.code === 'LOW_WALLET' && wb.walletBlocked === true && wb.minWallet === -maxNeg && wb.maxNegativeWallet === maxNeg
    && wb.walletBalance === -(maxNeg + 100) && wb.amountNeeded === 101 && wb.service === 'taxi', S(wb))
  check('B7 walletBlockProblem at exactly -500 → none', walletBlockProblem({ walletBalance: -maxNeg }, S0) === null)
  // Over HTTP: any negative balance is already refused by the per-service
  // minimum rule (onlineWalletProblem: a minimum of 0 still asks for >= 0),
  // which answers first; the wallet block sits behind it.
  const low = ws[0]
  let r = await http('POST', '/api/auth/driver/online', tok('driver', low._id), { isOnline: true, lat: ORIGIN.lat, lng: ORIGIN.lng })
  check('B7 going online below the wallet block → 409 LOW_WALLET, stays offline', r.s === 409 && r.j.code === 'LOW_WALLET' && !(await Driver.findById(low._id).lean()).isOnline, S(r))
  r = await http('POST', '/api/auth/driver/online', tok('driver', ws[4]._id), { isOnline: true, lat: ORIGIN.lat, lng: ORIGIN.lng })
  check('B7 positive balance → goes online (as before)', r.s === 200 && r.j.isOnline === true, S(r))
  await Driver.updateOne({ _id: ws[4]._id }, { $set: { isOnline: false } })
  // The feed of a captain below the block: the sentence as before + numbers.
  await Driver.updateOne({ _id: low._id }, { $set: { isOnline: true, currentLat: ORIGIN.lat, currentLng: ORIGIN.lng, locationUpdatedAt: new Date() } })
  r = await http('GET', '/api/rides/driver/pending', tok('driver', low._id))
  check('B7 feed below the block: walletBlocked, reason sentence unchanged, walletBalance + maxNegativeWallet numbers',
    r.s === 200 && r.j.walletBlocked === true && r.j.reason === `Low wallet balance (₹${-(maxNeg + 100)}). Please recharge to receive ride requests.`
    && r.j.walletBalance === -(maxNeg + 100) && r.j.maxNegativeWallet === maxNeg, S(r))
  await Driver.updateOne({ _id: low._id }, { $set: { isOnline: false } })

  // B8: back from the stale-online sweep only if they could go online now.
  const away = { isOnline: false, autoOfflineAt: new Date(Date.now() - MIN) }
  const r1 = await newDriver(17, { ...away, walletBalance: -(maxNeg + 100) })
  const r2 = await newDriver(18, { ...away })
  const r3 = await newDriver(19, { ...away, status: 'blocked' })
  check('B8 restoreAutoOffline: below the wallet block → stays offline', (await restoreAutoOffline(String(r1._id))) === false && !(await Driver.findById(r1._id).lean()).isOnline)
  check('B8 restoreAutoOffline: a blocked captain → stays offline', (await restoreAutoOffline(String(r3._id))) === false && !(await Driver.findById(r3._id).lean()).isOnline)
  check('B8 restoreAutoOffline: an ordinary captain → back online (as before)', (await restoreAutoOffline(String(r2._id))) === true && (await Driver.findById(r2._id).lean()).isOnline === true)
  await Driver.updateOne({ _id: r2._id }, { $set: { isOnline: false } })

  // B8: the accept rule knows today's cancel limit (the setting patched in-process only).
  const { istYmd } = req('lib/cancel-limit.ts')
  const real = await ss.safetySettings()
  const origSafety = ss.safetySettings
  ss.safetySettings = async () => ({ ...real, drivers: { ...real.drivers, maxCancelsPerDay: 3 } })
  try {
    const cd = (await newDriver(20, { isOnline: true, cancelBlockedDay: istYmd(), currentLat: ORIGIN.lat, currentLng: ORIGIN.lng, locationUpdatedAt: new Date() })).toObject()
    const ride = { ...rideBase(), _id: new ObjectId(), status: 'pending', createdAt: new Date() }
    const e = await driverEligibleFor(cd, ride, { settings: S0 })
    check('B8 accept rule: a captain at today\'s cancel limit → 403 CANCEL_LIMIT', !!e && e.code === 'CANCEL_LIMIT' && e.status === 403, S(e))
    const e2 = await driverEligibleFor({ ...cd, cancelBlockedDay: '2001-01-01' }, ride, { settings: S0 })
    check('B8 accept rule: an old cancel-limit day does not count', !e2 || e2.code !== 'CANCEL_LIMIT', S(e2))
  } finally { ss.safetySettings = origSafety }
  ss.safetySettings = origSafety
  const e3 = await driverEligibleFor((await Driver.findOne({ phone: PHONE(20) }).lean()), { ...rideBase(), _id: new ObjectId(), status: 'pending', createdAt: new Date() }, { settings: S0 })
  if (!((await ss.safetySettings()).drivers.maxCancelsPerDay > 0)) check('B8 accept rule: cancel limit switched off (0) → not refused for it', !e3 || e3.code !== 'CANCEL_LIMIT', S(e3))
}

// ── B9 stops ─────────────────────────────────────────────────────────────────
async function testStops() {
  const { faresPolicy } = req('lib/fares-policy.ts')
  const cap = (await faresPolicy()).stopWaitMaxMinutes
  const capped = m => (cap > 0 ? Math.min(cap, m) : m)
  const STOP0 = offset(ORIGIN, 3000), STOP1 = offset(ORIGIN, 6000)
  const twoStops = () => [{ address: 'An31223 S0', lat: STOP0.lat, lng: STOP0.lng }, { address: 'An31223 S1', lat: STOP1.lat, lng: STOP1.lng }]
  const d = await newDriver(21, { currentLat: STOP0.lat, currentLng: STOP0.lng, locationUpdatedAt: new Date(Date.now() - 10 * MIN) })
  const t = tok('driver', d._id)
  const ride = await Ride.create(rideBase({ driverId: d._id, status: 'ongoing', startedAt: new Date(), stops: twoStops() }))
  const stop = (id, tk, body) => http('POST', `/api/rides/${id}/stop`, tk, body)
  let r = await stop(ride._id, t, { action: 'reached', index: 0, ...offset(STOP0, 40) })
  let rr = await Ride.findById(ride._id).lean()
  check('B9 reached with a location: near tracked (nearTracked, lastNearAt)', r.s === 200 && rr.stops[0].nearTracked === true && !!rr.stops[0].lastNearAt, S({ r, s: rr.stops[0] }))
  r = await stop(ride._id, t, { action: 'reached', index: 1, ...offset(STOP1, 20) })
  rr = await Ride.findById(ride._id).lean()
  check('B9 a second stop while waiting at the first → 409 STOP_WAITING_ELSEWHERE { waitingIndex: 0 }, not recorded', r.s === 409 && r.j.code === 'STOP_WAITING_ELSEWHERE' && r.j.waitingIndex === 0 && !rr.stops[1].reachedAt, S(r))

  // Pings while waiting.
  const setWait = (id, i = 0) => Ride.updateOne({ _id: id }, { $set: { [`stops.${i}.waitStartedAt`]: new Date(Date.now() - 20 * MIN), [`stops.${i}.reachedAt`]: new Date(Date.now() - 20 * MIN), [`stops.${i}.lastNearAt`]: new Date(Date.now() - 15 * MIN) } })
  await setWait(ride._id)
  await Driver.updateOne({ _id: d._id }, { $set: { currentLat: STOP0.lat, currentLng: STOP0.lng, locationUpdatedAt: new Date(Date.now() - 10 * MIN) } })
  r = await http('POST', '/api/auth/driver/location', t, { ...offset(STOP0, 1000), heading: 90 })
  rr = await Ride.findById(ride._id).lean()
  check('B9 a ping 1 km from the stop does not move lastNearAt', r.s === 200 && !r.j.throttled && Date.now() - new Date(rr.stops[0].lastNearAt).getTime() > 14 * MIN, S({ r, at: rr.stops[0].lastNearAt }))
  await Driver.updateOne({ _id: d._id }, { $set: { currentLat: STOP0.lat, currentLng: STOP0.lng, locationUpdatedAt: new Date(Date.now() - 10 * MIN) } })
  r = await http('POST', '/api/auth/driver/location', t, { ...offset(STOP0, 60), heading: 90 })
  rr = await Ride.findById(ride._id).lean()
  check('B9 a ping within 250 m moves lastNearAt to now', r.s === 200 && !r.j.throttled && Date.now() - new Date(rr.stops[0].lastNearAt).getTime() < MIN, S({ r, at: rr.stops[0].lastNearAt }))

  // Left 15 min ago (5 min after reaching), taps resume 1 km away.
  await setWait(ride._id)
  const far = offset(STOP0, 1000)
  await Driver.updateOne({ _id: d._id }, { $set: { currentLat: far.lat, currentLng: far.lng, locationUpdatedAt: new Date() } })
  r = await stop(ride._id, t, { action: 'resume', index: 0, ...far })
  rr = await Ride.findById(ride._id).lean()
  const s0 = rr.stops[0]
  const endGap = s0.waitEndedAt ? new Date(s0.waitEndedAt).getTime() - new Date(s0.lastNearAt).getTime() : null
  check('B9 resumed 1 km away: billed only to when the captain left (5.25 min → 1 billable min), leftStopEarly',
    r.s === 200 && r.j.leftStopEarly === true && s0.leftStopEarly === true && s0.billedWaitMinutes === capped(1) && rr.waitingChargeTotal === capped(1) && endGap === 15_000 && s0.resumeDistanceM >= 900, S({ r, s0 }))

  // Control: stayed near the stop the whole time → billed to the tap, as before.
  const d2 = await newDriver(22, { currentLat: STOP0.lat, currentLng: STOP0.lng, locationUpdatedAt: new Date(Date.now() - 10 * MIN) })
  const t2 = tok('driver', d2._id)
  const ride2 = await Ride.create(rideBase({ driverId: d2._id, status: 'ongoing', startedAt: new Date(), stops: twoStops() }))
  r = await stop(ride2._id, t2, { action: 'reached', index: 0, ...offset(STOP0, 30) })
  await setWait(ride2._id)
  await Driver.updateOne({ _id: d2._id }, { $set: { currentLat: STOP0.lat, currentLng: STOP0.lng, locationUpdatedAt: new Date() } })
  r = await stop(ride2._id, t2, { action: 'resume', index: 0, ...offset(STOP0, 30) })
  rr = await Ride.findById(ride2._id).lean()
  const whole = b => [capped(15), capped(16)].includes(b)   // 20 min + the seconds this test takes, 5 free
  check('B9 resumed at the stop: the whole wait billed (20 min → 15–16), no leftStopEarly', r.s === 200 && !r.j.leftStopEarly && whole(rr.stops[0].billedWaitMinutes) && !rr.stops[0].leftStopEarly, S({ r, s: rr.stops[0] }))
  r = await stop(ride2._id, t2, { action: 'reached', index: 1, ...offset(STOP1, 30) })
  check('B9 the next stop once the first is resumed → 200', r.s === 200, S(r))

  // Older app: resume without a location and no fresh ping → as before.
  const d3 = await newDriver(23, { currentLat: STOP0.lat, currentLng: STOP0.lng, locationUpdatedAt: new Date(Date.now() - 10 * MIN) })
  const t3 = tok('driver', d3._id)
  const ride3 = await Ride.create(rideBase({ driverId: d3._id, status: 'ongoing', startedAt: new Date(), stops: twoStops() }))
  r = await stop(ride3._id, t3, { action: 'reached', index: 0, ...offset(STOP0, 30) })
  await setWait(ride3._id)
  await Driver.updateOne({ _id: d3._id }, { $set: { currentLat: far.lat, currentLng: far.lng, locationUpdatedAt: new Date(Date.now() - 10 * MIN) } })
  r = await stop(ride3._id, t3, { action: 'resume', index: 0 })
  rr = await Ride.findById(ride3._id).lean()
  check('B9 resume with no location and no fresh ping (older apps): billed as before', r.s === 200 && whole(rr.stops[0].billedWaitMinutes) && !rr.stops[0].leftStopEarly, S({ r, s: rr.stops[0] }))
}

// ── B10 waive during an unpaid shortfall ─────────────────────────────────────
async function testWaive(adm) {
  const u = await newUser(60, { walletBalance: 0 })
  const w = (await Ride.collection.insertOne({
    riderId: u._id, riderName: TAG, service: 'outstation', tripType: 'round_trip', status: 'completed', vehicleType: VT, zoneId: new ObjectId(Z.main),
    paymentMode: 'online', prepaidVia: 'online', prepaidRef: `order_an31223_${crypto.randomBytes(4).toString('hex')}`, prepaidAmount: 1200, prepaidCaptured: 1200,
    prepaidShortfall: true, paymentStatus: 'pending', amountDue: 300, fare: 1500, totalFare: 1500,
    rtIncludedKm: 100, rtGpsKm: 125, rtExtraKm: 25, rtExtraKmRate: 12, rtExtraKmCharge: 300,
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 1, dropLng: ORIGIN.lng, completedAt: new Date(), createdAt: new Date(), updatedAt: new Date(),
  })).insertedId
  const key = () => `ok${crypto.randomBytes(6).toString('hex')}`
  let r = await http('POST', `/api/rides/${w}/admin`, adm, { action: 'waive_extra_km', amount: 100, reason: 'An31223 test', key: key() }, PWD)
  let user = await User.findById(u._id).lean()
  check('B10 waive while the shortfall (incl. the extra km) is unpaid → 409 SHORTFALL_UNPAID, nothing credited', r.s === 409 && r.j.code === 'SHORTFALL_UNPAID' && (user.walletBalance || 0) === 0, S(r))
  await Ride.updateOne({ _id: w }, { $set: { paymentStatus: 'paid' } })
  r = await http('POST', `/api/rides/${w}/admin`, adm, { action: 'waive_extra_km', amount: 100, reason: 'An31223 test', key: key() }, PWD)
  user = await User.findById(u._id).lean()
  check('B10 the same waive once the shortfall is paid → 200, ₹100 to the wallet', r.s === 200 && user.walletBalance === 100, S(r))
}

// ── B12 history / detail ─────────────────────────────────────────────────────
async function testHistory() {
  const d = await newDriver(24), u = await newUser(61)
  const c = await Ride.create(rideBase({ riderId: u._id, driverId: d._id, status: 'cancelled', cancelledBy: 'rider', cancelledFromStatus: 'accepted', cancellationFee: 0, cancellationFeeWallet: 30, cancellationDriverCredit: 24, cancelledAt: new Date() }))
  const dt = tok('driver', d._id)
  let r = await http('GET', '/api/rides/driver/history?status=cancelled', dt)
  const row = (r.j.rides || []).find(x => String(x._id || x.id) === String(c._id))
  check('B12 driver history: the cancelled ride carries cancellationFeeWallet + cancellationDriverCredit', r.s === 200 && !!row && row.cancellationFeeWallet === 30 && row.cancellationDriverCredit === 24, S(row || r))
  r = await http('GET', `/api/rides/${c._id}`, dt)
  check('B12 driver ride detail: both fields shown to the ride\'s own driver', r.s === 200 && r.j.cancellationFeeWallet === 30 && r.j.cancellationDriverCredit === 24, S(r))
  r = await http('GET', `/api/rides/${c._id}`, tok('user', u._id))
  check('B12 rider ride detail: the captain\'s credit stays hidden', r.s === 200 && !('cancellationDriverCredit' in r.j) && r.j.cancellationFeeWallet === 30, S(r))
}

// ── B13 incentives ───────────────────────────────────────────────────────────
async function testIncentives() {
  const { periodStart, payIncentivesAfterRide } = req('lib/incentives.ts')
  const { collectCash } = req('lib/settlement.ts')
  const todayStart = periodStart('day', new Date())
  const ydayLate = new Date(todayStart.getTime() - 10 * MIN)       // yesterday 23:50 IST
  const rule1 = await IncentiveRule.create({ title: 'An31223 rule 1', metric: 'rides', target: 1, period: 'day', zoneId: Z.inc1, rewardAmount: 50, isActive: true })
  const i1 = await newDriver(25, { zoneId: Z.inc1, walletBalance: 1000 })
  const ride = await Ride.create(rideBase({ zoneId: Z.inc1, driverId: i1._id, status: 'completed', paymentMode: 'online', paymentStatus: 'pending', totalFare: 100, amountDue: 100, pendingCommission: 10, pendingDriverEarning: 90, commissionPercent: 10, completedAt: ydayLate }))
  const out = await collectCash(String(ride._id), String(i1._id))
  const pay = await IncentivePayout.findOne({ driverId: i1._id, ruleId: rule1._id }).lean()
  check('B13 ride completed 23:50 yesterday, paid today: the incentive counts in (and pays for) yesterday', out.status === 200 && !!pay && new Date(pay.periodStart).getTime() === periodStart('day', ydayLate).getTime() && pay.amount === 50, S({ out, pay }))

  const rule2 = await IncentiveRule.create({ title: 'An31223 rule 2', metric: 'rides', target: 2, period: 'day', zoneId: Z.inc2, rewardAmount: 50, isActive: true })
  const i2 = await newDriver(26, { zoneId: Z.inc2 })
  await Ride.create(rideBase({ zoneId: Z.inc2, driverId: i2._id, status: 'completed', paymentStatus: 'paid', completedAt: ydayLate }))
  await Ride.create(rideBase({ zoneId: Z.inc2, driverId: i2._id, status: 'completed', paymentStatus: 'paid', completedAt: new Date() }))
  const paid = await payIncentivesAfterRide(i2._id, ydayLate)
  check('B13 yesterday\'s period does not count today\'s ride (1 of 2 → nothing paid)', paid === 0 && !(await IncentivePayout.exists({ driverId: i2._id, ruleId: rule2._id })), S({ paid }))
}

// ── B14 feed ─────────────────────────────────────────────────────────────────
async function testFeed() {
  const f = await newDriver(27, { zoneId: Z.feed, isOnline: true, currentLat: ORIGIN.lat, currentLng: ORIGIN.lng, locationUpdatedAt: new Date() })
  const u = await newUser(67)
  const open = await Ride.create(rideBase({ zoneId: Z.feed, status: 'pending', riderId: u._id }))
  await Ride.collection.updateOne({ _id: open._id }, { $set: { createdAt: new Date(Date.now() - 60_000) } })
  // Raw insert (to set createdAt): Ride.zoneId is an ObjectId, as the model would store it.
  const later = Array.from({ length: 61 }, () => ({ ...rideBase(), zoneId: new ObjectId(Z.feed), riderId: u._id, status: 'pending', scheduledAt: new Date(Date.now() + 3 * DAY), createdAt: new Date(), updatedAt: new Date() }))
  const ins = await Ride.collection.insertMany(later)
  const laterIds = new Set(Object.values(ins.insertedIds).map(String))
  const r = await http('GET', '/api/rides/driver/pending', tok('driver', f._id))
  const ids = (r.j.rides || []).map(x => String(x._id || x.id))
  check('B14 feed: the open request is listed although 61 newer bookings are 3 days ahead', r.s === 200 && ids.includes(String(open._id)), S({ s: r.s, ids, j: r.j.rides ? undefined : r.j }))
  check('B14 feed: no booking that is not open yet', !ids.some(id => laterIds.has(id)))
  await Driver.updateOne({ _id: f._id }, { $set: { isOnline: false } })
}

// ── B15 arrived ──────────────────────────────────────────────────────────────
async function testArrived() {
  const a = await newDriver(28, { currentLat: ORIGIN.lat, currentLng: ORIGIN.lng, locationUpdatedAt: new Date() })
  const at = tok('driver', a._id)
  const mk = async (extra, created, accepted) => {
    const r = await Ride.create(rideBase({ driverId: a._id, status: 'accepted', acceptedAt: accepted, pickupCrowKm: 3, predictedEtaMin: 8, ...extra }))
    await Ride.collection.updateOne({ _id: r._id }, { $set: { createdAt: created } })
    return r
  }
  const arrive = id => http('POST', `/api/rides/${id}/arrived`, at, { lat: ORIGIN.lat, lng: ORIGIN.lng })
  const sch = await mk({ scheduledAt: new Date(Date.now() - 5 * MIN) }, new Date(Date.now() - 3 * 3600_000), new Date(Date.now() - 60 * MIN))
  let r = await arrive(sch._id)
  let rr = await Ride.findById(sch._id).lean()
  check('B15 booking accepted an hour ahead: arrived 200, no ETA sample (actualPickupMin / observedMinPerKm)', r.s === 200 && rr.status === 'arrived' && rr.actualPickupMin == null && rr.observedMinPerKm == null, S({ r, a: rr.actualPickupMin }))
  const b2b = await mk({ afterRideId: String(new ObjectId()) }, new Date(Date.now() - 12 * MIN), new Date(Date.now() - 10 * MIN))
  r = await arrive(b2b._id)
  rr = await Ride.findById(b2b._id).lean()
  check('B15 ride taken while finishing another trip: no ETA sample', r.s === 200 && rr.actualPickupMin == null, S({ r, a: rr.actualPickupMin }))
  const inst = await mk({}, new Date(Date.now() - 12 * MIN), new Date(Date.now() - 10 * MIN))
  r = await arrive(inst._id)
  rr = await Ride.findById(inst._id).lean()
  check('B15 instant ride: the sample is recorded (as before)', r.s === 200 && rr.actualPickupMin > 9 && rr.actualPickupMin < 11, S({ r, a: rr.actualPickupMin, o: rr.observedMinPerKm }))
}

// ── B16 redispatch ───────────────────────────────────────────────────────────
async function testRedispatch() {
  const { redispatchRide } = req('lib/redispatch.ts')
  const d = await newDriver(29, { zoneId: Z.rd }), u = await newUser(64)
  const r0 = await Ride.create(rideBase({ zoneId: Z.rd, riderId: u._id, driverId: d._id, driverName: 'An31223 Captain 29', status: 'accepted', acceptedAt: new Date(), afterRideId: String(new ObjectId()) }))
  const out = await redispatchRide(r0._id, d._id, { by: 'system', reason: 'An31223 test' })
  const after = await Ride.findById(r0._id).lean()
  check('B16 redispatch: back to pending without afterRideId (no "after current trip" for the next captain)', out.reassigned === true && after.status === 'pending' && after.afterRideId == null, S({ out: out.why, after: { s: after.status, a: after.afterRideId } }))
}

// ── B17 track ────────────────────────────────────────────────────────────────
async function testTrack() {
  const { newShareToken } = req('lib/ride-view.ts')
  const d = await newDriver(30, { currentLat: ORIGIN.lat, currentLng: ORIGIN.lng, locationUpdatedAt: new Date() })
  const base = { riderName: 'An31223 Fullname Rider', driverId: d._id, driverName: 'An31223 Captain', status: 'ongoing', pickupAddress: 'Shop 4, CG Road, Navrangpura, Ahmedabad, Gujarat', dropAddress: '12 Ring Road, Satellite, Ahmedabad, Gujarat', pickupLat: 23.03456, pickupLng: 72.56789 }
  const old = await Ride.create(rideBase({ ...base, shareToken: newShareToken() }))
  let r = await http('GET', `/api/rides/track/${old._id}`)
  check('B17 raw ride id (links from rider apps ≤ 1.5.0): no rider name, city only, coordinates to ~1 km',
    r.s === 200 && r.j.ride?.riderName === '' && r.j.ride?.pickupAddress === 'Ahmedabad, Gujarat' && r.j.ride?.pickupLat === 23.03 && r.j.ride?.pickupLng === 72.57 && r.j.ride?.active === true, S(r))
  r = await http('GET', `/api/rides/track/${old.shareToken}`)
  check('B17 share token: first name and area (unchanged)', r.s === 200 && r.j.ride?.riderName === 'An31223' && r.j.ride?.pickupAddress === 'Navrangpura, Ahmedabad, Gujarat' && r.j.ride?.pickupLat === 23.035, S(r))
  const neu = await Ride.create(rideBase({ ...base, shareToken: newShareToken(), riderAppVersion: '1.8.6' }))
  r = await http('GET', `/api/rides/track/${neu._id}`)
  check('B17 raw id of a ride booked from a current rider app (shares a token) → 404', r.s === 404, S(r))
  r = await http('GET', `/api/rides/track/${neu.shareToken}`)
  check('B17 …its share token still works', r.s === 200 && r.j.ride?.active === true, S(r))
}

// ── B18 / B19 admin sessions ─────────────────────────────────────────────────
async function testAdminSessions() {
  const a2 = await Admin.create({ email: ADMIN2_EMAIL, password: await bcrypt.hash(crypto.randomBytes(8).toString('hex'), 10), name: 'An31223 tv', role: 'admin', tokenVersion: 1 })
  const at = tv => jwt.sign({ id: String(a2._id), email: a2.email, role: 'admin', type: 'admin', tv, n: crypto.randomBytes(4).toString('hex') }, process.env.JWT_SECRET, { expiresIn: 1800 })
  const ride = await Ride.create(rideBase({ status: 'completed', completedAt: new Date() }))
  let r = await http('GET', `/api/rides/${ride._id}`, at(0))
  check('B18 ride GET with an admin token from before logout (tv 0, account tv 1) → 401', r.s === 401, S(r))
  r = await http('GET', `/api/rides/${ride._id}`, at(1))
  check('B18 ride GET with the current admin session → 200', r.s === 200 && String(r.j._id) === String(ride._id), S(r))

  const franchise = req('lib/franchise.ts')
  const origF = franchise.isFranchiseMode
  franchise.isFranchiseMode = async () => true   // in this process only
  try {
    const { guardZoneAdmin, signZoneAdminToken } = req('lib/zone-admin.ts')
    const { NextRequest } = req('node_modules/next/server.js')
    const za = await ZoneAdmin.create({ name: 'An31223 Zone Admin', email: ZA_EMAIL, password: await bcrypt.hash('x' + crypto.randomBytes(6).toString('hex'), 4) })
    const status = async token => {
      const out = await guardZoneAdmin(new NextRequest('http://127.0.0.1/api/zone-panel/an31223', { headers: { authorization: `Bearer ${token}` } }))
      return out.denied ? out.denied.status : 200
    }
    const id = String(za._id)
    check('B19 impersonation token from before (no super admin id) → 401', (await status(signZoneAdminToken(id, { impersonatedBy: 'An31223', tv: 0 }))) === 401)
    check('B19 impersonation by a super admin who logged out since (their tv moved on) → 401', (await status(signZoneAdminToken(id, { impersonatedBy: 'An31223', tv: 0, impAdminId: String(a2._id), impAdminTv: 0 }))) === 401)
    check('B19 impersonation while the super admin\'s session is live → passes the session check (403 no subscription here)', (await status(signZoneAdminToken(id, { impersonatedBy: 'An31223', tv: 0, impAdminId: String(a2._id), impAdminTv: 1 }))) === 403)
    check('B19 the zone admin\'s own token: unchanged (403 no subscription here)', (await status(signZoneAdminToken(id, { tv: 0 }))) === 403)
  } finally { franchise.isFranchiseMode = origF }
}

// ── B20 request-payment ──────────────────────────────────────────────────────
async function testRequestPayment() {
  const d = await newDriver(31), u = await newUser(65)
  const dt = tok('driver', d._id)
  const cash = await Ride.create(rideBase({ riderId: u._id, driverId: d._id, status: 'completed', paymentMode: 'cash', paymentStatus: 'pending', amountDue: 200, totalFare: 200, completedAt: new Date() }))
  let r = await http('POST', `/api/rides/${cash._id}/request-payment`, dt, {})
  let rr = await Ride.findById(cash._id).lean()
  check('B20 cash ride: request-payment → 409 NOT_ONLINE, ride not put to "awaiting payment"', r.s === 409 && r.j.code === 'NOT_ONLINE' && r.j.paymentMode === 'cash' && !rr.awaitingPayment, S(r))
  const wal = await Ride.create(rideBase({ riderId: u._id, driverId: d._id, status: 'ongoing', paymentMode: 'wallet', startedAt: new Date() }))
  r = await http('POST', `/api/rides/${wal._id}/request-payment`, dt, {})
  check('B20 wallet ride: → 409 NOT_ONLINE', r.s === 409 && r.j.code === 'NOT_ONLINE', S(r))
  const onl = await Ride.create(rideBase({ riderId: u._id, driverId: d._id, status: 'completed', paymentMode: 'online', paymentStatus: 'pending', amountDue: 200, totalFare: 200, completedAt: new Date() }))
  r = await http('POST', `/api/rides/${onl._id}/request-payment`, dt, {})
  rr = await Ride.findById(onl._id).lean()
  check('B20 online ride: → 200 awaiting payment (as before)', r.s === 200 && rr.awaitingPayment === true, S(r))
}

// ── B21 Captain Pass via Razorpay ────────────────────────────────────────────
async function testPass() {
  const plan = await SubscriptionPlan.create({ name: 'An31223 plan', price: 99, durationDays: 1, isActive: false })
  const d = await newDriver(32, { walletBalance: 5000, subscriptionActive: false, subscriptionExpiresAt: null })
  const dt = tok('driver', d._id)
  let r = await http('POST', '/api/auth/driver/subscription/buy', dt, { planId: String(plan._id) })
  check('B21 wallet purchase of a plan switched off → refused (404 Plan not available, or 409 PASS_OFF when the pass is off)', r.s === 404 || (r.s === 409 && r.j.code === 'PASS_OFF'), S(r))
  r = await http('POST', '/api/auth/driver/subscription/buy', dt, { planId: String(plan._id), orderId: 'order_an31223', paymentId: 'pay_an31223', signature: 'not-valid' })
  check('B21 a Razorpay payment for it goes on to the payment checks (as the webhook would), not 404 / PASS_OFF', r.s !== 404 && r.j.code !== 'PASS_OFF' && r.s >= 400, S(r))
  const dd = await Driver.findById(d._id).lean()
  check('B21 nothing applied, wallet untouched', dd.walletBalance === 5000 && !dd.subscriptionActive && !(await DriverSubscription.exists({ driverId: d._id })), S(dd.walletBalance))
}

// ── B22 hire end ─────────────────────────────────────────────────────────────
async function testHire() {
  const { cashDueFor } = req('lib/settlement.ts')
  const d = await newDriver(33), u = await newUser(66)
  const ride = await Ride.create(rideBase({ riderId: u._id, driverId: d._id, service: 'hire_driver', status: 'ongoing', hirePhase: 'ongoing', paymentMode: 'cash', fare: 500, couponDiscount: 50, couponCode: 'AN31223', hireStartedAt: new Date(Date.now() - 60 * MIN), startedAt: new Date(Date.now() - 60 * MIN), hireTotalHours: 2, hirePerHour: 250 }))
  const r = await http('POST', `/api/rides/${ride._id}/hire`, tok('driver', d._id), { action: 'end' })
  const rr = await Ride.findById(ride._id).lean()
  check('B22 hire end (cash, ₹50 coupon): amountDue = what /complete settles (cashDueFor) = fare − coupon',
    r.s === 200 && rr.hirePhase === 'completed' && r.j.amountDue === cashDueFor(rr) && r.j.amountDue === rr.totalFare - 50 && r.j.cashToCollect === r.j.amountDue, S({ j: r.j, total: rr.totalFare }))
}

// ── B23 paise ────────────────────────────────────────────────────────────────
async function testPaise() {
  const { snapPaise, paise, paiseInc } = req('lib/paise.ts')
  const { refundRidePayment } = req('lib/settlement.ts')
  check('B23 paise(): 30.049999999999997 → 30.05, junk → 0', paise(30.049999999999997) === 30.05 && paise('x') === 0 && paise(-0.1 - 0.2) === -0.3)
  check('B23 paiseInc rounds every amount', S(paiseInc({ walletBalance: 0.1 + 0.2, totalEarnings: -103.955 })) === S({ walletBalance: 0.3, totalEarnings: -103.96 }) || S(paiseInc({ walletBalance: 0.1 + 0.2, totalEarnings: -103.955 })) === S({ walletBalance: 0.3, totalEarnings: -103.95 }))
  const u = await newUser(70, { walletBalance: 134 })
  const after = await User.findByIdAndUpdate(u._id, { $inc: { walletBalance: -103.95 } }, { returnDocument: 'after' }).lean()
  check('B23 setup: 134 − 103.95 in Mongo is off whole paise', after.walletBalance !== 30.05, S(after.walletBalance))
  const v = await snapPaise(User, u._id, 'walletBalance', after.walletBalance)
  check('B23 snapPaise: stored and returned as 30.05', v === 30.05 && (await User.findById(u._id).lean()).walletBalance === 30.05, S(v))
  await User.updateOne({ _id: u._id }, { $set: { walletBalance: 77.5 } })
  const v2 = await snapPaise(User, u._id, 'walletBalance', after.walletBalance)
  check('B23 snapPaise with a stale value never overwrites a newer balance', (await User.findById(u._id).lean()).walletBalance === 77.5 && v2 === after.walletBalance, S(v2))
  const u2 = await newUser(71, { walletBalance: 0 })
  await refundRidePayment(u2._id, `pay_an31223_${crypto.randomBytes(4).toString('hex')}`, 0.1, 'An31223 test')
  await refundRidePayment(u2._id, `pay_an31223_${crypto.randomBytes(4).toString('hex')}`, 0.2, 'An31223 test')
  const b = (await User.findById(u2._id).lean()).walletBalance
  const last = await WalletTransaction.findOne({ userId: u2._id }).sort({ createdAt: -1, _id: -1 }).lean()
  check('B23 wallet credits ₹0.10 + ₹0.20 → ₹0.30 exactly (was 0.30000000000000004), ledger balanceAfter too', b === 0.3 && last?.balanceAfter === 0.3, S({ b, last: last?.balanceAfter }))
}

// ── B24 ladder ───────────────────────────────────────────────────────────────
async function testLadder() {
  const { offerNext } = req('lib/dispatch.ts')
  const near = (m) => ({ ...offset(ORIGIN, m), locationUpdatedAt: new Date() })
  const F = await newDriver(34, { zoneId: Z.ladder, gender: 'female', isOnline: true, ...(() => { const p = near(200); return { currentLat: p.lat, currentLng: p.lng, locationUpdatedAt: p.locationUpdatedAt } })() })
  const M = await newDriver(35, { zoneId: Z.ladder, gender: 'male', isOnline: true, ...(() => { const p = near(400); return { currentLat: p.lat, currentLng: p.lng, locationUpdatedAt: p.locationUpdatedAt } })() })
  // The expiry sweep claims a lapsed offer with a 5 s lease on offerExpiresAt
  // before calling offerNext — so the lapsed female captain still looks live.
  const ride = await Ride.create(rideBase({ zoneId: Z.ladder, status: 'pending', preferFemaleDriver: true, offeredTo: String(F._id), offeredAt: new Date(Date.now() - 20_000), offerExpiresAt: new Date(Date.now() + 5000), offerRound: 1, offeredHistory: [String(F._id)], dispatchActivatedAt: new Date() }))
  const next = await offerNext(String(ride._id), { offeredTo: String(F._id) })
  const after = await Ride.findById(ride._id).lean()
  check('B24 the female captain let her offer lapse: the ride is offered to the next captain, the ladder stays open', next === String(M._id) && String(after.offeredTo) === String(M._id) && after.offerRound === 2, S({ next, M: String(M._id), offeredTo: after.offeredTo, round: after.offerRound }))
}

// ── B25 / B26 rider language, scheduled accept push ──────────────────────────
async function testI18n() {
  const { localised } = req('lib/push.ts')
  const { riderMsg, RIDER_TEXTS, RIDER_LANGS } = req('lib/rider-i18n.ts')
  const { riderAcceptedMsg } = req('lib/accept-push.ts')
  const u = await newUser(72)
  const ut = tok('user', u._id)
  const tk = `an31223-fcm-${crypto.randomBytes(6).toString('hex')}`
  let r = await http('POST', '/api/auth/user/fcm-token', ut, { token: tk, platform: 'android', language: 'hi' })
  let uu = await User.findById(u._id).lean()
  check('B25 fcm-token {token, platform, language: hi} → 200 {language: hi}; token, platform, language stored', r.s === 200 && r.j.language === 'hi' && uu.fcmToken === tk && uu.fcmPlatform === 'android' && uu.appLanguage === 'hi', S({ r, uu: { t: uu.fcmToken, p: uu.fcmPlatform, l: uu.appLanguage } }))
  r = await http('POST', '/api/auth/user/fcm-token', ut, { language: 'gu' })
  uu = await User.findById(u._id).lean()
  check('B25 fcm-token {language} alone → 200; language changed, token and platform untouched', r.s === 200 && r.j.language === 'gu' && uu.appLanguage === 'gu' && uu.fcmToken === tk && uu.fcmPlatform === 'android', S(r))
  r = await http('POST', '/api/auth/user/fcm-token', ut, { language: 'xx' })
  uu = await User.findById(u._id).lean()
  check('B25 unknown language → 200 {language: null}, the stored one kept', r.s === 200 && r.j.language === null && uu.appLanguage === 'gu', S(r))
  r = await http('POST', '/api/auth/user/fcm-token', ut, {})
  check('B25 neither token nor language → 400 TOKEN_REQUIRED', r.s === 400 && r.j.code === 'TOKEN_REQUIRED', S(r))
  r = await http('POST', '/api/auth/user/fcm-token', ut, { token: tk + 'b' })
  uu = await User.findById(u._id).lean()
  check('B25 older app {token} only → 200, language kept', r.s === 200 && uu.fcmToken === tk + 'b' && uu.appLanguage === 'gu', S(r))

  const m = riderMsg({ key: 'arrived.title' }, { key: 'arrived.body', params: { name: 'Ramesh' } }, { channelId: 'ride_updates', data: { type: 'driver_arrived' } })
  const hi = localised(m, 'hi'), en = localised(m, null)
  check('B25 localised(rider message, hi) → Hindi title / body, data kept, no riderI18n on the wire', hi.title === RIDER_TEXTS['arrived.title'].hi && hi.body.includes('Ramesh') && hi.body !== m.body && hi.data.type === 'driver_arrived' && !('riderI18n' in hi), S(hi))
  check('B25 localised(rider message, none) → English as before', en.title === m.title && en.body === m.body)
  const ph = s => (s.match(/\{\w+\}/g) || []).sort().join(',')
  const bad = []
  for (const [k, e] of Object.entries(RIDER_TEXTS)) {
    if (k === 'raw') continue
    for (const l of RIDER_LANGS) if (!e[l]) bad.push(`${k}:${l} missing`); else if (ph(e[l]) !== ph(e.en)) bad.push(`${k}:${l} placeholders`)
  }
  check('B25 every rider text in all 7 languages, same {placeholders}', bad.length === 0, bad.slice(0, 10).join('; '))

  const now = new Date()
  const id = new ObjectId()
  const inst = riderAcceptedMsg({ _id: id, createdAt: now }, 'Ramesh', 7, now)
  check('B25 accept push, instant ride: English exactly as before', inst.title === 'Driver on the way' && inst.body === 'Ramesh arrives in about 7 min' && inst.data.etaMin === '7' && inst.data.type === 'ride_accepted' && !inst.data.scheduledAt, S(inst))
  const noName = riderAcceptedMsg({ _id: id, createdAt: now }, '', null, now)
  check('B25 accept push, no name / no ETA: as before', noName.body === 'Your captain has accepted your ride' && !('etaMin' in noName.data), S(noName))
  const due = new Date(now.getTime() + 3 * 3600_000)
  const sch = riderAcceptedMsg({ _id: id, createdAt: new Date(now.getTime() - 3600_000), scheduledAt: due }, 'Ramesh', 7, now)
  check('B26 booking accepted 3 h ahead: "Ride confirmed / Captain Ramesh will pick you up at …", data.scheduledAt, no ETA',
    sch.title === 'Ride confirmed' && /^Captain Ramesh will pick you up at .*\d{1,2}:\d{2} (AM|PM)$/.test(sch.body) && sch.data.type === 'ride_accepted' && sch.data.scheduledAt === due.toISOString() && !('etaMin' in sch.data), S(sch))
  const soon = riderAcceptedMsg({ _id: id, createdAt: new Date(now.getTime() - 3 * 3600_000), scheduledAt: new Date(now.getTime() + 40 * MIN) }, 'Ramesh', 12, now)
  check('B26 booking accepted 40 min before it is due: ETA push as before', soon.title === 'Driver on the way' && soon.body === 'Ramesh arrives in about 12 min', S(soon))
  const schHi = localised(sch, 'hi')
  check('B26 the booking push in Hindi keeps the name and the time', schHi.title === RIDER_TEXTS['accept.scheduledTitle'].hi && schHi.body.includes('Ramesh') && /\d{1,2}:\d{2}/.test(schHi.body), S(schHi))
}

// ── B27 box ──────────────────────────────────────────────────────────────────
function testBox() {
  const { boxAround } = req('lib/dispatch.ts')
  const { distanceKm } = req('lib/geo.ts')
  let seed = 7
  const rand = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 }
  let outside = 0, tried = 0, beyond = 0
  for (let i = 0; i < 400; i++) {
    const c = { lat: 8 + rand() * 27, lng: 68 + rand() * 29 }
    const km = 1 + rand() * 30
    const box = boxAround(c, km)
    if (!box) { outside++; continue }
    for (let j = 0; j < 20; j++) {
      // a point at most km away (bisect along a bearing until haversine says so)
      const brg = rand() * 2 * Math.PI, want = km * Math.sqrt(rand())
      let lo = 0, hi = 2 * want / 111 + 0.01
      for (let k = 0; k < 40; k++) {
        const mid = (lo + hi) / 2
        const p = { lat: c.lat + mid * Math.cos(brg), lng: c.lng + mid * Math.sin(brg) / Math.cos(c.lat * Math.PI / 180) }
        if (distanceKm(c, p) > want) hi = mid; else lo = mid
      }
      const p = { lat: c.lat + lo * Math.cos(brg), lng: c.lng + lo * Math.sin(brg) / Math.cos(c.lat * Math.PI / 180) }
      tried++
      if (distanceKm(c, p) > km + 1e-9) continue
      if (!(p.lat >= box.currentLat.$gte && p.lat <= box.currentLat.$lte && p.lng >= box.currentLng.$gte && p.lng <= box.currentLng.$lte)) outside++
    }
    // A point 3× the radius due east is outside the box (it does filter).
    const farP = { lat: c.lat, lng: c.lng + (3 * km + 2) / (111.32 * Math.cos(c.lat * Math.PI / 180)) }
    if (!(farP.lng <= box.currentLng.$lte)) beyond++
  }
  check('B27 every point within the dispatch radius lies inside boxAround (8 000 random points across India)', outside === 0 && tried > 7000, S({ outside, tried }))
  check('B27 the box does leave far drivers out', beyond === 400, S({ beyond }))
  check('B27 no box near a pole / the antimeridian', boxAround({ lat: 89.99, lng: 0 }, 30) === null && boxAround({ lat: 0, lng: 179.99 }, 30) === null)
}

;(async () => {
  let before = null
  try {
    const ping = await fetch(BASE + '/api/auth/driver/documents/renewals').catch(() => null)
    if (!ping) { console.log(`FAIL  no dev server at ${BASE} (npx next dev -p 3200)`); process.exit(1) }
    await connectDB()
    await cleanup()
    before = await counts()
    adminDoc = (await Admin.create({ email: ADMIN_EMAIL, password: await bcrypt.hash(ADMIN_PWD, 10), name: 'An31223 test', role: 'admin' })).toObject()
    try {
      if (on('b1')) await testB1()
      if (on('b2')) await testB2(adminTok())
      if (on('sess')) await testSessions()
      if (on('wallet')) await testWallet()
      if (on('stop')) await testStops()
      if (on('waive')) await testWaive(adminTok())
      if (on('hist')) await testHistory()
      if (on('inc')) await testIncentives()
      if (on('feed')) await testFeed()
      if (on('arrived')) await testArrived()
      if (on('redispatch')) await testRedispatch()
      if (on('track')) await testTrack()
      if (on('admin')) await testAdminSessions()
      if (on('pay')) await testRequestPayment()
      if (on('pass')) await testPass()
      if (on('hire')) await testHire()
      if (on('paise')) await testPaise()
      if (on('ladder')) await testLadder()
      if (on('i18n')) await testI18n()
      if (on('box')) testBox()
    } finally {
      await cleanup()
    }
    const after = await counts()
    const diff = Object.keys(before).filter(k => before[k] !== after[k]).map(k => `${k} ${before[k]}→${after[k]}`)
    check('cleanup: every test row removed (collection counts unchanged)', diff.length === 0, diff.join(', '))
  } catch (e) {
    fail++
    console.log('FAIL  crashed: ' + (e && e.stack || e))
    await cleanup().catch(() => {})
  }
  console.log(`\n${pass} passed, ${fail} failed`)
  await mongoose.disconnect().catch(() => {})
  process.exit(fail ? 1 : 0)
})()
