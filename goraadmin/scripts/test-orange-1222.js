// LOCAL ONLY — orange fix round 2026-12-22:
//   10  round trip km from GPS (lib/trip-km filter + record, location route,
//       admin ride page tripKm, waive_extra_km)
//   17  RideCheck: no staff ticket for riders whose app cannot answer
//       (lib/ride-check riderCanAnswer / unansweredNeedsTicket, capability stamps)
//   19  outstation online prepay recorded at verify + orphan sweep (lib/prepay)
//   20  OTP send: bounded gateway wait, OTP_COOLDOWN / OTP_RATE_LIMIT + retryAfter
//   21  registration refuses today / past expiry (DOC_EXPIRED_DATE), vehicle add too
//   22  Go Home ends when services leave no taxi / parcel (preferences, goHomeLive)
//   23  captain pushes in the captain's language (lib/driver-i18n, fcm-token language)
//   26  surge: GET admin only, validated create / update, at most 2×
//   27  per-rider coupon limit > 1 atomic (CouponUse), global limit
//   +   stale online sweep: one 'auto_offline' push per captain set offline,
//       captains driving to a pickup (accepted, due within 60 min) kept online;
//       GET /api/rides/driver/active returns scheduledAt
//
// Talks to the LOCAL dev server (`npx next dev -p 3200`, BASE below) for the
// routes, and to the LOCAL Mongo of .env.local for fixtures and checks; the
// pure parts, the prepay sweep, issueOtp with a stubbed SMS gateway, the coupon
// race and the RideCheck escalation run in-process (sucrase). Refuses a
// non-local Mongo or server. Razorpay is never called (stubbed in-process;
// RAZORPAY_API_BASE points at a closed local port). Throwaway rows: users /
// drivers with phones 90122300xx and everything of theirs, rides named
// 'Orange1222', document types orange1222_*, promo codes ORANGE1222*, the zone
// 'Orange1222 Zone' and its surge rules, OTP rows / send logs / rate-limit
// buckets of this run's phones and test IPs, a throwaway admin; all removed at
// the end (and at the start), and the collection counts compared before / after.
// The prepay sweep, the escalation and the stale online sweep run at a clock in
// 2001 so they only ever see this test's rows (the stale sweep refuses to run
// if any other captain would match at that clock).
//
//   node scripts/test-orange-1222.js
//   SECTIONS=tripkm,otp node scripts/test-orange-1222.js   only some sections
//   MUTATE=1 node scripts/test-orange-1222.js   break each fix once (the dev server
//                                               reloads it), check a test fails, restore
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
  ['10 jitter counted', 'lib/trip-km.ts', "if (d * 1000 < Math.max(TRIP_KM.JITTER_M, acc || 0)) {", 'if (false) {', 'tripkm'],
  ['10 parked km kept', 'lib/trip-km.ts', 'if (p.at - s.stay.since >= TRIP_KM.STAY_MS) {', 'if (false) {', 'tripkm'],
  ['10 no speed limit', 'lib/trip-km.ts', 'if (!(hours > 0) || d / hours > TRIP_KM.MAX_SEGMENT_KMPH) {', 'if (!(hours > 0)) {', 'tripkm'],
  ['10 spikes counted', 'lib/trip-km.ts', 'if (km(s.anchor, P) < km(s.pending, P)) {', 'if (false) {', 'tripkm'],
  ['10 accuracy ignored', 'lib/trip-km.ts', 'if (acc != null && acc > TRIP_KM.MAX_ACCURACY_M) {', 'if (false) {', 'tripkm'],
  ['10 mocked fixes counted', 'lib/trip-km.ts', "if (fix.mocked === true) { drop('mock', rawStep); return s }", '', 'tripkm'],
  ['10 charge may exceed the old counter', 'lib/trip-km.ts', 'return r6(Math.max(0, Math.min(Number(s.km) || 0, Number(s.rawKm) || 0)))', 'return r6(Math.max(0, Number(s.km) || 0))', 'tripkm'],
  ['10 jump never re-anchors', 'lib/trip-km.ts', 'if (s.jump.count >= TRIP_KM.JUMP_RUN) {', 'if (false) {', 'tripkm'],
  ['10 in-flight km not carried', 'lib/trip-km.ts', 'fresh ? newTripKm(Number(ride.rtGpsKm) || 0) : ride.rtKm', 'fresh ? newTripKm(0) : ride.rtKm', 'tripkm'],
  ['10 route drops accuracy', 'app/api/auth/driver/location/route.ts', 'acc: body?.accuracy != null && Number.isFinite(acc) && acc >= 0 ? acc : null,', 'acc: null,', 'tripkm'],
  ['10 teleport not noted', 'app/api/auth/driver/location/route.ts', "await noteRoundTripRefused(String(payload.id), 'jump').catch(() => {})", '', 'tripkm'],
  ['10 admin GET without tripKm', 'app/api/rides/[id]/admin/route.ts', 'tripKm: tripKmView(ride), ', 'tripKm: null, ', 'tripkm'],
  ['10 waive not capped at the extra km', 'lib/ride-admin-refund.ts', 'if (amount > left + 0.001) {', 'if (false) {', 'waive'],
  ['10 waive not recorded', 'lib/ride-admin-refund.ts', '...(opts.extraKm ? { rtExtraKmWaived: amount } : {})', '...({})', 'waive'],
  ['17 old apps escalated again', 'lib/ride-check.ts', 'if (!res.modifiedCount || !review || !ticket) continue', 'if (!res.modifiedCount || !review) continue', 'ridecheck'],
  ['17 account capability ignored', 'lib/ride-check.ts', 'return versionAtLeast(ride?.riderAppVersion, RIDE_CHECK_MIN_RIDER_APP) || !!user?.rideCheckCapableAt', 'return versionAtLeast(ride?.riderAppVersion, RIDE_CHECK_MIN_RIDER_APP)', 'ridecheck'],
  ['12 repeated full waive says nothing left', 'app/api/rides/[id]/admin/route.ts', '      if (made != null) amount = made\n      else {', '      if (false) amount = made\n      else {', 'waive'],
  ['19 stuck unconfirmed records starve the sweep', 'lib/prepay.ts', "      $or: [{ leaseAt: null }, { leaseAt: { $lt: lease } }],\n    }).sort({ leaseAt: 1, createdAt: 1 })", '    })', 'prepay'],
  ['17 unanswered deviation dropped', 'lib/ride-check.ts', "if (c?.kind === 'deviation') return c?.driverAnswer !== 'ok'", "if (c?.kind === 'deviation') return false", 'ridecheck'],
  ['17 long stop nobody answered closed silently', 'lib/ride-check.ts', '  return !c?.driverAnswer\n}', '  return false\n}', 'ridecheck'],
  ['17 ride GET ignores x-app-version', 'app/api/rides/[id]/route.ts', 'if (isRider) await noteRiderApp(req, asUser.id, ride)', '', 'ridecheck'],
  ['17 answer does not mark capable', 'lib/ride-check.ts', "if (res && side === 'rider') await markRideCheckCapable(res.riderId, now)", '', 'ridecheck'],
  ['17 auto-share does not mark capable', 'app/api/user/auto-share/route.ts', '    await markRideCheckCapable(a.id)\n', '', 'ridecheck'],
  ['19 verify does not record', 'app/api/payment/razorpay/verify/route.ts', 'const recorded = await recordVerifiedPrepayment(String(payload.id), String(orderId), String(paymentId))', "const recorded: any = 'not_prepay'", 'prepay'],
  ['19 unconfirmed credited as 0', 'lib/prepay.ts', '        if (!(amount > 0)) {\n          // Recorded by the verify route', '        if (false) {\n          // Recorded by the verify route', 'prepay'],
  ['19 claimed token not sent to review', 'lib/prepay.ts', "const state = linkedNow ? 'linked' : refunded ? 'skipped' : 'review'", "const state = linkedNow ? 'linked' : 'skipped'", 'prepay'],
  ['19 unconfirmed record dropped', 'lib/prepay.ts', "if (!amount && p.source !== 'verify') return", 'if (!amount) return', 'prepay'],
  ['20 cooldown without code / otpSent', 'lib/otp.ts', 'ok: false, status: 429, code: OTP_COOLDOWN, otpSent: true,', 'ok: false, status: 429,', 'otp'],
  ['20 waits for the gateway', 'lib/otp.ts', "if (first === 'slow') {", 'if (false) {', 'otp'],
  ['20 failed send keeps the cooldown', 'lib/otp.ts', '    await clearCooldown()\n    return { ok: false, status: 502', '    return { ok: false, status: 502', 'otp'],
  ['20 burst refusal without code', 'app/api/auth/user/send-otp/route.ts', "return withCors({ error: 'Too many OTP requests. Try again in a few minutes.', code: OTP_RATE_LIMIT, retryAfter }, 429)", "return withCors({ error: 'Too many OTP requests. Try again in a few minutes.' }, 429)", 'otp'],
  ['20 daily limit without retryAfter', 'lib/otp.ts', 'return { ok: false, status: 429, code: OTP_RATE_LIMIT, retryAfter: await freeAt({ phone }), error:', 'return { ok: false, status: 429, error:', 'otp'],
  ['21 registration accepts expired', 'app/api/auth/driver/register/documents/route.ts', '    const refused = await expiredRefusal(docsIn)\n    if (refused) return refused\n', '', 'docs'],
  ['21 locked add accepts expired', 'app/api/auth/driver/register/documents/route.ts', '      const refused = await expiredRefusal(added)\n      if (refused) return refused\n', '', 'docs'],
  ['21 today accepted', 'lib/doc-expiry.ts', 'if (!day || day <= today) out.push(', 'if (!day || day < today) out.push(', 'docs'],
  ['21 vehicle add accepts today', 'lib/vehicle-docs.ts', 'ok = !!day && day > today', 'ok = !!day && day >= today', 'docs'],
  ['22 preferences keep Go Home', 'app/api/auth/driver/preferences/route.ts', 'if (driver.goHome?.active && !takesGoHomeRides(driver)) {', 'if (false) {', 'gohome'],
  ['22 goHomeLive ignores services', 'lib/go-home.ts', "  if (!takesGoHomeRides(driver)) return { live: false, end: 'service' }\n", '', 'gohome'],
  ['23 Hindi never used', 'lib/driver-i18n.ts', "const tpl = (l && l !== 'en' && (e as any)[l]) || e.en", 'const tpl = e.en', 'i18n'],
  ['23 fcm-token drops language', 'app/api/auth/driver/fcm-token/route.ts', 'if (language) set.appLanguage = language', '', 'i18n'],
  ['23 language alone refused', 'app/api/auth/driver/fcm-token/route.ts', 'if (token.length > 4096 || (!token && !hasLanguage)) {', 'if (token.length > 4096 || !token) {', 'i18n'],
  ['23 push not localised', 'lib/push.ts', 'return { ...rest, title: renderDriverText(lang, i18n.title), body: renderDriverText(lang, i18n.body) }', 'return msg', 'i18n'],
  ['23 feed row in English', 'lib/driver-vehicles.ts', 'const lang = await driverLangOf(ownerId)', 'const lang = null', 'i18n'],
  ['26 surge list public', 'app/api/surge/route.ts', 'export async function GET(req: NextRequest) {\n  const denied = await guardAdmin(req); if (denied) return denied\n', 'export async function GET(req: NextRequest) {\n', 'surge'],
  ['26 above 2× saved', 'lib/fares-policy.ts', 'if (m > SURGE_MAX) return {', 'if (false) return {', 'surge'],
  ['26 apply not clamped at 2×', 'lib/fares-policy.ts', 'export const SURGE_MAX = 2', 'export const SURGE_MAX = 5', 'surge'],
  ['26 unknown zone saved', 'app/api/surge/route.ts', "  if (!zone) return NextResponse.json({ error: 'That zone does not exist', code: 'BAD_ZONE' }, { status: 400 })\n  const surge = await SurgePrice.create", '  const surge = await SurgePrice.create', 'surge'],
  ['27 no per-rider reservation', 'lib/promo.ts', '  } else if (!(await reserveRiderUse(riderId, p.code, limit))) {\n    return false\n  }', '  }', 'coupon'],
  ['27 counter kept on global refusal', 'lib/promo.ts', '      else await releaseRiderUse(riderId, p.code)\n', '', 'coupon'],
  ['27 evaluate ignores the counter', 'lib/promo.ts', 'const used = Math.max(await usedByRider(opts.riderId, code), perRiderLimit > 1 ? await heldByRider(opts.riderId, code) : 0)', 'const used = await usedByRider(opts.riderId, code)', 'coupon'],
  ['27 release keeps the counter', 'lib/promo.ts', '    if (riderId) await releaseRiderUse(riderId, c)\n', '', 'coupon'],
  ['offline no push', 'lib/dispatch.ts', "    pushToDriverAsync(id, driverMsg({ key: 'offline.title' }, { key: 'offline.body' }, { channelId: 'general', data: { type: 'auto_offline' } }))\n", '', 'offline'],
  ['offline push wrong type / channel', 'lib/dispatch.ts', "{ channelId: 'general', data: { type: 'auto_offline' } }", "{ channelId: 'ride_updates', data: { type: 'general' } }", 'offline'],
  ['offline push not only to the one set offline', 'lib/dispatch.ts', '    if (!res.modifiedCount) continue\n    n++', '    n++', 'offline'],
  ['offline sweeps captains driving to a pickup', 'lib/dispatch.ts', "await Ride.find({ driverId: { $in: ids }, ...busyRideFilter(now) }).select('driverId')", "await Ride.find({ driverId: { $in: ids }, status: { $in: ['arrived', 'ongoing'] } }).select('driverId')", 'offline'],
  ['offline kept online by a later booking', 'lib/dispatch.ts', "await Ride.find({ driverId: { $in: ids }, ...busyRideFilter(now) }).select('driverId')", "await Ride.find({ driverId: { $in: ids }, status: { $in: ['accepted', 'arrived', 'ongoing'] } }).select('driverId')", 'offline'],
  ['active ride without scheduledAt', 'app/api/rides/driver/active/route.ts', '      scheduledAt: r.scheduledAt ?? null,\n', '', 'offline'],
]
const sleep = ms => new Promise(r => setTimeout(r, ms))
if (process.env.MUTATE === '1') {
  (async () => {
    let bad = 0
    const only = (process.env.ONLY_MUT || '').split(',').filter(Boolean).map(Number)
    for (const [i, [name, rel, from, to, section]] of MUTATIONS.entries()) {
      if (only.length && !only.includes(i + 1)) continue
      const file = path.join(ROOT, rel)
      const orig = fs.readFileSync(file, 'utf8')
      const n = orig.split(from).length - 1
      if (n !== 1) { console.log(`SKIP?   ${i + 1}. ${name}: pattern found ${n} times`); bad++; continue }
      let r
      try {
        fs.writeFileSync(file, orig.replace(from, to))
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
const RazorpayPrepay = req('models/RazorpayPrepay.ts').default
const Otp = req('models/Otp.ts').default
const OtpSendLog = req('models/OtpSendLog.ts').default
const CouponUse = req('models/CouponUse.ts').default
const PromoCode = req('models/PromoCode.ts').default
const SurgePrice = req('models/SurgePrice.ts').default
const Zone = req('models/Zone.ts').default

let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 400) } catch { return String(o) } }
const { ObjectId } = mongoose.Types
const IST = 330 * 60_000, DAY = 86_400_000, MIN = 60_000
const PHONE = n => `90122300${String(n).padStart(2, '0')}`
const PHONE_RE = /^90122300\d\d$/
const TAG = 'Orange1222'
const VT = 'Orange1222 Cab'
const DOCKEY = 'orange1222_permit', DOCKEY2 = 'orange1222_fitness'
const ZONE_NAME = 'Orange1222 Zone'
const ADMIN_EMAIL = 'orange1222-test@local.invalid'
const ADMIN_PWD = crypto.randomBytes(12).toString('hex')
const rnd = () => crypto.randomInt(1, 254)
const IPS = [`10.${rnd()}.${rnd()}.${rnd()}`, `10.${rnd()}.${rnd()}.${rnd()}`]
const day = n => new Date(Date.now() + IST + n * DAY).toISOString().slice(0, 10)
const dmy = s => s.split('-').reverse().join('-')
const file = () => `/api/files/${Date.now()}${crypto.randomInt(100, 999)}-${crypto.randomBytes(6).toString('hex')}.jpg`
const RUN = (process.env.SECTIONS || '').split(',').filter(Boolean)
const on = s => !RUN.length || RUN.includes(s)

// ── HTTP ─────────────────────────────────────────────────────────────────────
const tok = (type, id, extra = {}) => jwt.sign({ id: String(id), type, tv: 0, ...extra }, process.env.JWT_SECRET, { expiresIn: 1800 })
async function http(method, url, token, body, headers = {}) {
  const res = await fetch(BASE + url, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}), ...headers },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  let j = {}; try { j = await res.json() } catch {}
  return { s: res.status, j }
}

// ── fixtures / cleanup ───────────────────────────────────────────────────────
const COLLS = ['drivers', 'users', 'rides', 'supporttickets', 'pushnotifications', 'uploads', 'documenttypes', 'adminaudits', 'admins', 'ratelimits',
  'wallettransactions', 'transactions', 'razorpayprepays', 'otps', 'otpsendlogs', 'couponuses', 'promocodes', 'surgeprices', 'zones']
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
  const rides = await Ride.find({ $or: [{ riderId: { $in: uids } }, { driverId: { $in: dids } }, { riderName: TAG }] }).select('_id').lean()
  const rids = rides.map(r => r._id)
  const tickets = await SupportTicket.find({ $or: [{ userId: { $in: uids } }, { driverId: { $in: dids } }, { rideId: { $in: rids } }] }).select('_id').lean()
  const tids = tickets.map(t => String(t._id))
  await SupportTicket.deleteMany({ _id: { $in: tids } })
  await PushNotification.deleteMany({ $or: [{ targetUserId: { $in: ids } }, { ticketId: { $in: tids } }] })
  await Upload.deleteMany({ ownerId: { $in: ids } })
  await WalletTransaction.deleteMany({ userId: { $in: uids } })
  await Transaction.deleteMany({ driverId: { $in: dids } })
  await RazorpayPrepay.deleteMany({ $or: [{ userId: { $in: [...uids, ...ids] } }, { paymentId: /^pay_orange1222/ }] }).catch(() => {})
  await Otp.deleteMany({ phone: PHONE_RE })
  await OtpSendLog.deleteMany({ $or: [{ phone: PHONE_RE }, { ip: { $in: IPS } }] })
  await CouponUse.deleteMany({ $or: [{ riderId: { $in: uids } }, { code: /^ORANGE1222/ }] })
  await PromoCode.deleteMany({ code: /^ORANGE1222/ })
  const zones = await Zone.find({ name: ZONE_NAME }).select('_id').lean()
  await SurgePrice.deleteMany({ $or: [{ zoneId: { $in: zones.map(z => z._id) } }, { zoneName: ZONE_NAME }, { reason: /^Orange1222/ }] })
  await Zone.deleteMany({ name: ZONE_NAME })
  const idAlt = [...ids, ...rids.map(String), ...tids, ...zones.map(z => String(z._id))]
  const rx = [...idAlt, ...IPS.map(esc)].join('|')
  if (rx) {
    await RateLimit.deleteMany({ _id: { $regex: rx } }).catch(() => {})
    await AdminAudit.deleteMany({ $or: [{ path: { $regex: rx } }, { target: { $regex: rx } }] })
  }
  await Ride.deleteMany({ _id: { $in: rids } })
  await Ride.deleteMany({ riderName: TAG })
  await DocumentType.deleteMany({ key: { $in: [DOCKEY, DOCKEY2] } })
  await Driver.deleteMany({ _id: { $in: dids } })
  await User.deleteMany({ _id: { $in: uids } })
  const admins = await Admin.find({ email: ADMIN_EMAIL }).select('_id').lean()
  if (admins.length) {
    await AdminAudit.deleteMany({ adminId: { $in: admins.map(a => a._id) } })
    await RateLimit.deleteMany({ _id: { $regex: admins.map(a => String(a._id)).join('|') } }).catch(() => {})
    await Admin.deleteMany({ _id: { $in: admins.map(a => a._id) } })
  }
}

const baseDriver = (n, extra = {}) => ({
  name: `Orange1222 Captain ${n}`, phone: PHONE(n), status: 'approved', registrationStep: 'submitted',
  selectedVehicleTypeName: VT, vehicleType: VT, walletBalance: 5000, acceptsTaxi: true,
  subscriptionActive: true, subscriptionExpiresAt: new Date(Date.now() + 2 * DAY), subscriptionZoneId: '',
  ...extra,
})
const newUser = (n, extra = {}) => User.create({ name: `Orange1222 Rider ${n}`, phone: PHONE(n), ...extra })
let adminDoc = null
const adminTok = () => jwt.sign({ id: String(adminDoc._id), email: adminDoc.email, role: 'admin', type: 'admin', tv: 0, n: crypto.randomBytes(4).toString('hex') }, process.env.JWT_SECRET, { expiresIn: 1800 })
const PWD = { 'x-admin-password': ADMIN_PWD }

// geometry
const ORIGIN = { lat: 23.0225, lng: 72.5714 }
const offset = (p, eastM, northM = 0) => ({ lat: p.lat + northM / 111320, lng: p.lng + eastM / (111320 * Math.cos(p.lat * Math.PI / 180)) })
let seed = 12345
const rand = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648 }

// ── 10: the filter (pure) ────────────────────────────────────────────────────
function testTripKmPure() {
  const { newTripKm, stepTripKm, chargedTripKm, TRIP_KM } = req('lib/trip-km.ts')
  const { maxTripKm } = req('lib/round-trip.ts')
  const { distanceKm } = req('lib/geo.ts')
  const t0 = Date.parse('2026-12-20T05:00:00Z')
  const ctx = { startedAt: t0 - 3600_000, pickup: ORIGIN }
  const runFixes = (fixes, c = ctx) => { let s = newTripKm(0); for (const f of fixes) s = stepTripKm(s, f, c); return s }
  const drive = (n, from = ORIGIN, stepM = 83.333, startAt = t0, every = 5000, extra = () => ({})) =>
    Array.from({ length: n }, (_, i) => ({ ...offset(from, i * stepM), at: startAt + i * every, ...extra(i) }))

  // Straight road at 60 km/h, a fix every 5 s for 10 min.
  const straight = drive(120)
  const s1 = runFixes(straight)
  check('10 straight drive: charged ≈ old counter (one fix still waiting), never above', chargedTripKm(s1) <= s1.rawKm + 1e-9 && s1.rawKm - chargedTripKm(s1) < 0.1 && s1.rawKm > 9.8, S({ c: chargedTripKm(s1), raw: s1.rawKm }))

  // Stopped 3 min, the fix wandering within 14 m of the car: the old counter adds it up.
  seed = 1
  const disc = r => { const a = rand() * 2 * Math.PI, d = Math.sqrt(rand()) * r; return [Math.cos(a) * d, Math.sin(a) * d] }
  const jit = Array.from({ length: 36 }, (_, i) => { const [e, n] = disc(14); return { ...offset(ORIGIN, e, n), at: t0 + i * 5000 } })
  const s2 = runFixes(jit)
  check('10 3 min stopped, fix within 14 m: 0 km charged (jitter), old counter > 0.3 km', chargedTripKm(s2) === 0 && s2.rawKm > 0.3 && s2.dropped.jitter.n === 35, S({ c: chargedTripKm(s2), raw: s2.rawKm, j: s2.dropped.jitter }))
  // Wider wander (±20 m box, up to 56 m apart) for 3 min — under STAY_MS, so
  // not taken back as parked: the spike rule still keeps it well under the old counter.
  seed = 1
  const jit2 = Array.from({ length: 36 }, (_, i) => ({ ...offset(ORIGIN, (rand() - 0.5) * 40, (rand() - 0.5) * 40), at: t0 + i * 5000 }))
  const s2b = runFixes(jit2)
  check('10 3 min stopped, wider wander: under 30% of the old counter', chargedTripKm(s2b) < 0.3 * s2b.rawKm && s2b.dropped.spike.n > 0, S({ c: chargedTripKm(s2b), raw: s2b.rawKm }))

  // Parked overnight (8 h), the fix wandering up to 100 m: taken back as parked.
  seed = 2
  const night = Array.from({ length: 8 * 720 }, (_, i) => ({ ...offset(ORIGIN, (rand() - 0.5) * 200 * 0.7, (rand() - 0.5) * 200 * 0.7), at: t0 + i * 5000 }))
  const s3 = runFixes(night)
  check('10 overnight stop, 100 m drift: < 0.3 km charged, old counter > 20 km, parked km dropped', chargedTripKm(s3) < 0.3 && s3.rawKm > 20 && s3.dropped.parked.km > 0, S({ c: chargedTripKm(s3), raw: s3.rawKm, p: s3.dropped.parked }))
  check('10 drive after the night stop still counts', (() => {
    let s = s3
    for (const f of drive(60, ORIGIN, 83.333, t0 + 8 * 3600_000 + 5000)) s = stepTripKm(s, f, ctx)
    const added = chargedTripKm(s) - chargedTripKm(s3)
    return added > 4.6 && added < 5.1
  })())

  // A single fix 150 m off the road and straight back: a spike.
  const spiky = straight.map((f, i) => i === 60 ? { ...offset(ORIGIN, i * 83.333, 150), at: f.at } : f)
  const s4 = runFixes(spiky)
  check('10 spike out and back: dropped as spike, km as the straight road', s4.dropped.spike.n === 1 && Math.abs(chargedTripKm(s4) - chargedTripKm(s1)) < 0.05 && s4.rawKm > s1.rawKm + 0.15, S({ c: chargedTripKm(s4), straight: chargedTripKm(s1), spike: s4.dropped.spike }))

  // A jump 5 km away for two fixes, then back: too fast, dropped.
  const jumpy = straight.map((f, i) => (i === 50 || i === 51) ? { ...offset(ORIGIN, i * 83.333, 5000), at: f.at } : f)
  const s5 = runFixes(jumpy)
  check('10 5 km jump for two fixes: dropped as speed, km as the straight road', s5.dropped.speed.n >= 2 && Math.abs(chargedTripKm(s5) - chargedTripKm(s1)) < 0.25 && s5.rawKm > s1.rawKm + 9, S({ c: chargedTripKm(s5), raw: s5.rawKm, sp: s5.dropped.speed }))

  // The GPS comes back 20 km away and stays there: start again from there, the jump never counted.
  const far = offset(ORIGIN, 0, 20000)
  const away = [...drive(30), ...drive(30, far, 83.333, t0 + 30 * 5000)]
  const s6 = runFixes(away)
  const before = chargedTripKm(runFixes(drive(30)))
  check('10 GPS back 20 km away: re-anchored after 3 fixes, the 20 km never counted', chargedTripKm(s6) - before < 3 && chargedTripKm(s6) - before > 1.5 && s6.dropped.speed.n === TRIP_KM.JUMP_RUN, S({ c: chargedTripKm(s6), before, sp: s6.dropped.speed }))

  // Poor accuracy: dropped; mocked: dropped.
  const s7 = runFixes(drive(120, ORIGIN, 83.333, t0, 5000, i => (i % 3 === 1 ? { acc: 80 } : { acc: 8 })))
  check('10 every 3rd fix accuracy 80 m: dropped, km still the road', s7.dropped.accuracy.n === 40 && Math.abs(chargedTripKm(s7) - chargedTripKm(s1)) < 0.15, S({ c: chargedTripKm(s7), a: s7.dropped.accuracy }))
  const s8 = runFixes(drive(60, ORIGIN, 83.333, t0, 5000, () => ({ acc: 120 })))
  check('10 all fixes accuracy 120 m: 0 km', chargedTripKm(s8) === 0 && s8.dropped.accuracy.n === 60)
  const s9 = runFixes(drive(60, ORIGIN, 83.333, t0, 5000, () => ({ mocked: true })))
  check('10 mocked fixes: 0 km, counted as mock', chargedTripKm(s9) === 0 && s9.dropped.mock.n === 60 && s9.rawKm > 4)

  // A 10 min gap with 8 km between: ×1.2 as before.
  const g = runFixes([{ ...ORIGIN, at: t0 }, { ...offset(ORIGIN, 8000), at: t0 + 10 * MIN }, { ...offset(ORIGIN, 8100), at: t0 + 10 * MIN + 15000 }])
  const gapKm = distanceKm(ORIGIN, offset(ORIGIN, 8000))
  check('10 10-min gap over 8 km: counted ×1.2, one gap', Math.abs(chargedTripKm(g) - gapKm * 1.2) < 0.001 && g.gaps === 1, S({ c: chargedTripKm(g), want: gapKm * 1.2, gaps: g.gaps }))

  // Never more than the old counter: a dropped fix in front of a long gap.
  const nm = runFixes([
    { ...ORIGIN, at: t0 },
    { ...offset(ORIGIN, 1000), at: t0 + 60_000, acc: 80 },
    { ...offset(ORIGIN, 1000), at: t0 + 240_000 },
    { ...offset(ORIGIN, 1035), at: t0 + 300_000 },
  ])
  check('10 filtered path above the old counter (×1.2 on a longer segment): charged = old counter', nm.km > nm.rawKm + 0.1 && Math.abs(chargedTripKm(nm) - nm.rawKm) < 1e-6, S({ km: nm.km, raw: nm.rawKm, c: chargedTripKm(nm) }))

  // Random walks: never above the old counter, never negative.
  let worst = 0
  for (let k = 0; k < 150; k++) {
    seed = 1000 + k
    let s = newTripKm(k % 3 === 0 ? 5 : 0), at = t0, p = ORIGIN
    for (let i = 0; i < 200; i++) {
      at += rand() < 0.05 ? 130_000 + rand() * 600_000 : 3000 + rand() * 6000
      const r = rand()
      p = r < 0.03 ? offset(p, (rand() - 0.5) * 30000, (rand() - 0.5) * 30000) : offset(p, (rand() - 0.5) * 300, (rand() - 0.5) * 300)
      s = stepTripKm(s, { ...p, at: rand() < 0.02 ? at - 10000 : at, acc: rand() < 0.1 ? 90 : rand() * 40, mocked: rand() < 0.03 }, ctx)
      const c = chargedTripKm(s)
      worst = Math.max(worst, c - s.rawKm)
      if (c < 0) worst = 99
    }
  }
  check('10 150 random walks: charged never above the old counter', worst <= 1e-9, `worst ${worst}`)

  // Back near the pickup after 15 km away: noted.
  const outBack = [...drive(181, ORIGIN, 83.333), ...drive(181, offset(ORIGIN, 15000), -83.333, t0 + 181 * 5000)]
  const s10 = runFixes(outBack)
  // kmAtBack: the km counted when it came within 1.5 km (15 out + ~13.5 back).
  check('10 back near the pickup after 15 km: backAt / kmAtBack noted', s10.backAt != null && s10.kmAtBack > 27.5 && s10.kmAtBack < 29.5 && s10.maxFromPickupKm >= 14.9 && chargedTripKm(s10) - s10.kmAtBack < 1.6, S({ backAt: s10.backAt, kmAtBack: s10.kmAtBack, max: s10.maxFromPickupKm }))

  // Out-of-order fix: dropped.
  const s11 = runFixes([{ ...ORIGIN, at: t0 }, { ...offset(ORIGIN, 100), at: t0 + 5000 }, { ...offset(ORIGIN, 500), at: t0 + 1000 }])
  check('10 out-of-order fix dropped (order)', s11.dropped.order.n === 1)

  // Cap: never more than MAX_TRIP_KMPH × hours since the start.
  const capCtx = { startedAt: t0, pickup: ORIGIN }
  const fast = runFixes(drive(240, ORIGIN, 190, t0 + 5000), capCtx)   // 137 km/h
  check('10 capped at 120 km/h × time since start', chargedTripKm(fast) <= maxTripKm(240 * 5000) + 1e-6 && fast.dropped.cap.km > 0, S({ c: chargedTripKm(fast), cap: maxTripKm(240 * 5000) }))
}

// ── 10: the counter on a real ride (HTTP) + the admin page + waive ───────────
async function testTripKmHttp(adm) {
  const d1 = await Driver.create(baseDriver(1))
  const u1 = await newUser(51)
  const now = Date.now()
  const ride = (d, extra = {}) => Ride.collection.insertOne({
    riderId: u1._id, riderName: TAG, driverId: d._id, service: 'outstation', tripType: 'round_trip', status: 'ongoing',
    vehicleType: VT, paymentMode: 'cash', pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 1, dropLng: ORIGIN.lng,
    fare: 3000, totalFare: 3000, rtIncludedKm: 100, rtExtraKmRate: 12, startedAt: new Date(now - 3600_000),
    createdAt: new Date(now - 2 * 3600_000), updatedAt: new Date(now - 3600_000), ...extra,
  })
  const r1 = (await ride(d1)).insertedId
  const t1 = tok('driver', d1._id)
  const setPrev = (d, p) => Driver.updateOne({ _id: d._id }, { $set: { currentLat: p.lat, currentLng: p.lng, locationUpdatedAt: new Date(Date.now() - 60_000) } })
  // A minute passes: the stored fix and the ride's record both move 60 s back.
  const minuteLater = async (d, p, id) => {
    await setPrev(d, p)
    const r = await Ride.findById(id).select('rtKm').lean(); const s = r && r.rtKm
    if (!s) return
    for (const k of ['firstAt', 'lastAt', 'backAt']) if (typeof s[k] === 'number') s[k] -= 60_000
    for (const k of ['last', 'anchor', 'pending', 'jump']) if (s[k] && typeof s[k].at === 'number') s[k].at -= 60_000
    if (s.stay && typeof s.stay.since === 'number') s.stay.since -= 60_000
    await Ride.collection.updateOne({ _id: id }, { $set: { rtKm: s } })
  }
  const ping = (t, p, extra = {}) => http('POST', '/api/auth/driver/location', t, { lat: p.lat, lng: p.lng, ...extra })
  const rd = () => Ride.findById(r1).lean()

  await setPrev(d1, ORIGIN)
  let p = await ping(t1, offset(ORIGIN, 1000), { accuracy: 10 })
  let r = await rd()
  check('10 location: first fix of the ride seeds from the previous stored fix; 2 points, 0 km (one waits), old counter 1 km',
    p.s === 200 && r.rtKm && r.rtKm.n === 2 && r.rtGpsKm === 0 && Math.abs(r.rtKm.rawKm - 1) < 0.01, S({ p, rtKm: r.rtKm && { n: r.rtKm.n, raw: r.rtKm.rawKm }, g: r.rtGpsKm }))
  await minuteLater(d1, offset(ORIGIN, 1000), r1)
  p = await ping(t1, offset(ORIGIN, 2000), { accuracy: 10 })
  r = await rd()
  check('10 location: next fix confirms the last → rtGpsKm 1 km', p.s === 200 && Math.abs(r.rtGpsKm - 1) < 0.01, S({ p, g: r.rtGpsKm }))
  await minuteLater(d1, offset(ORIGIN, 2000), r1)
  p = await ping(t1, offset(ORIGIN, 2000, 10), { accuracy: 8 })
  r = await rd()
  check('10 location: 10 m move = jitter, not counted; rtGpsKm 2 km', p.s === 200 && Math.abs(r.rtGpsKm - 2) < 0.01 && r.rtKm.dropped.jitter.n === 1, S({ g: r.rtGpsKm, d: r.rtKm.dropped }))
  await minuteLater(d1, offset(ORIGIN, 2000, 10), r1)
  p = await ping(t1, offset(ORIGIN, 3000), { accuracy: 200 })
  r = await rd()
  check('10 location: accuracy 200 m from the app → dropped (accuracy)', p.s === 200 && r.rtKm.dropped.accuracy.n === 1 && Math.abs(r.rtGpsKm - 2) < 0.01 && r.rtKm.rawKm > 2.9, S({ g: r.rtGpsKm, d: r.rtKm.dropped, raw: r.rtKm.rawKm }))
  await minuteLater(d1, offset(ORIGIN, 3000), r1)
  p = await ping(t1, offset(ORIGIN, 0, 60000))
  r = await rd()
  check('10 location: teleport refused (422) and counted on the ride (rtKmRefused.jump)', p.s === 422 && r.rtKmRefused?.jump === 1, S({ p, ref: r.rtKmRefused }))

  // Admin ride page data.
  const g = await http('GET', `/api/rides/${r1}/admin`, adm)
  const tk = g.j.tripKm || {}
  check('10 admin GET: tripKm record (charged = rtGpsKm, old counter, drops, points)',
    g.s === 200 && Math.abs(tk.chargedKm - r.rtGpsKm) < 1e-6 && tk.rawKm > 2.9 && tk.dropped?.accuracy?.n === 1 && tk.points === 5 && tk.refused?.jump === 1 && g.j.extraKmWaivable === 0,
    S({ s: g.s, tk, w: g.j.extraKmWaivable }))
  check('10 driver / rider views do not carry the record', await (async () => {
    const asDriver = await http('GET', `/api/rides/${r1}`, t1)
    const asRider = await http('GET', `/api/rides/${r1}`, tok('user', u1._id))
    const dr = asDriver.j.ride || asDriver.j, rr = asRider.j.ride || asRider.j
    return asDriver.s === 200 && asRider.s === 200 && dr.rtKm === undefined && rr.rtKm === undefined && dr.rtKmRefused === undefined
  })())

  // A ride already counting when this ships: its km are carried.
  const d2 = await Driver.create(baseDriver(2))
  const r2 = (await ride(d2, { rtGpsKm: 42 })).insertedId
  await setPrev(d2, ORIGIN)
  await ping(tok('driver', d2._id), offset(ORIGIN, 500))
  const rr2 = await Ride.findById(r2).lean()
  check('10 in-flight ride: km so far carried into the record (never lost, never doubled)', rr2.rtKm?.carriedKm === 42 && Math.abs(rr2.rtGpsKm - 42) < 1e-6 && Math.abs(rr2.rtKm.rawKm - 42.5) < 0.01, S({ k: rr2.rtKm && { c: rr2.rtKm.carriedKm, raw: rr2.rtKm.rawKm }, g: rr2.rtGpsKm }))

  // A one-way outstation ride: nothing counted.
  const d3 = await Driver.create(baseDriver(3))
  const r3 = (await ride(d3, { tripType: 'one_way', rtIncludedKm: undefined })).insertedId
  await setPrev(d3, ORIGIN)
  await ping(tok('driver', d3._id), offset(ORIGIN, 500))
  const rr3 = await Ride.findById(r3).lean()
  check('10 one-way outstation: no km record, no rtGpsKm', rr3.rtKm === undefined && rr3.rtGpsKm === undefined)
}

async function testWaive(adm) {
  const u = await newUser(52, { walletBalance: 0 })
  const base = {
    riderId: u._id, riderName: TAG, service: 'outstation', tripType: 'round_trip', status: 'completed', vehicleType: VT,
    paymentMode: 'cash', paymentStatus: 'paid', amountDue: 1500, fare: 1500, totalFare: 1500,
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 1, dropLng: ORIGIN.lng, completedAt: new Date(), createdAt: new Date(), updatedAt: new Date(),
  }
  const w1 = (await Ride.collection.insertOne({ ...base, rtIncludedKm: 100, rtGpsKm: 125, rtExtraKm: 25, rtExtraKmRate: 12, rtExtraKmCharge: 300 })).insertedId
  const w2 = (await Ride.collection.insertOne({ ...base })).insertedId
  const URL = id => `/api/rides/${id}/admin`
  const key = () => `ok${crypto.randomBytes(6).toString('hex')}`
  const reason = 'GPS counted the night halt'
  check('10 waive: password asked (428)', (await http('POST', URL(w1), adm, { action: 'waive_extra_km', amount: 100, reason, key: key() })).s === 428)
  let r = await http('POST', URL(w1), adm, { action: 'waive_extra_km', amount: 400, reason, key: key() }, PWD)
  check('10 waive: more than the extra km charge → 400 EXCEEDS_EXTRA_KM (₹300 left)', r.s === 400 && r.j.code === 'EXCEEDS_EXTRA_KM' && r.j.refundable === 300, S(r))
  const k1 = key()
  r = await http('POST', URL(w1), adm, { action: 'waive_extra_km', amount: 100, reason, key: k1 }, PWD)
  let ride = await Ride.findById(w1).lean(), user = await User.findById(u._id).lean()
  check('10 waive ₹100: rider wallet +100, rtExtraKmWaived 100, bill unchanged', r.s === 200 && r.j.success && user.walletBalance === 100 && ride.rtExtraKmWaived === 100 && ride.rtExtraKmCharge === 300 && ride.amountDue === 1500, S({ r, w: user.walletBalance, waived: ride.rtExtraKmWaived }))
  const audit = await AdminAudit.findOne({ action: 'ride.extra_km_waive', target: `ride:${w1}` }).lean()
  check('10 waive: audited (ride.extra_km_waive, with the km and the charge)', !!audit && audit.details?.extraKmCharge === 300 && audit.details?.amount === 100, S(audit))
  r = await http('POST', URL(w1), adm, { action: 'waive_extra_km', amount: 100, reason, key: k1 }, PWD)
  user = await User.findById(u._id).lean()
  check('10 waive: same key again → duplicate, nothing more credited', r.s === 200 && r.j.duplicate === true && user.walletBalance === 100, S(r))
  const kRest = key()
  r = await http('POST', URL(w1), adm, { action: 'waive_extra_km', reason, key: kRest }, PWD)
  ride = await Ride.findById(w1).lean(); user = await User.findById(u._id).lean()
  check('10 waive with no amount: the rest (₹200)', r.s === 200 && r.j.amount === 200 && user.walletBalance === 300 && ride.rtExtraKmWaived === 300, S(r))
  r = await http('POST', URL(w1), adm, { action: 'waive_extra_km', reason, key: kRest }, PWD)
  user = await User.findById(u._id).lean()
  check('10 the full waive sent again (answer lost): duplicate, not "nothing left", nothing more credited', r.s === 200 && r.j.duplicate === true && r.j.amount === 200 && user.walletBalance === 300, S(r))
  r = await http('POST', URL(w1), adm, { action: 'waive_extra_km', reason, key: key() }, PWD)
  check('10 waive: nothing left → 409 NO_EXTRA_KM', r.s === 409 && r.j.code === 'NO_EXTRA_KM', S(r))
  r = await http('POST', URL(w1), adm, { action: 'refund', amount: 50, reason: 'goodwill refund', key: key() }, PWD)
  ride = await Ride.findById(w1).lean(); user = await User.findById(u._id).lean()
  check('10 a plain refund still works and is not counted as a waive', r.s === 200 && user.walletBalance === 350 && ride.rtExtraKmWaived === 300 && ride.adminRefundTotal === 350, S({ r, ride: { w: ride.rtExtraKmWaived, t: ride.adminRefundTotal } }))
  r = await http('POST', URL(w2), adm, { action: 'waive_extra_km', reason, key: key() }, PWD)
  check('10 waive on a ride without extra km → 409 NO_EXTRA_KM', r.s === 409 && r.j.code === 'NO_EXTRA_KM', S(r))
  const g = await http('GET', URL(w1), adm)
  check('10 admin GET: extraKmWaivable 0 after the waive', g.s === 200 && g.j.extraKmWaivable === 0)
}

// ── 17: RideCheck escalation ─────────────────────────────────────────────────
async function testRideCheck() {
  const RC = req('lib/ride-check.ts')
  const { RIDE_CHECK } = req('lib/ride-safety-rules.ts')
  check('17 versions: 1.8.3 / 1.8.10 / 1.9 / 2.0.0 ≥ 1.8.3; 1.8.2+99, junk not',
    RC.versionAtLeast('1.8.3', '1.8.3') && RC.versionAtLeast('1.8.10', '1.8.3') && RC.versionAtLeast('1.9', '1.8.3') && RC.versionAtLeast('2.0.0+1', '1.8.3')
    && !RC.versionAtLeast('1.8.2+99', '1.8.3') && !RC.versionAtLeast('abc', '1.8.3') && !RC.versionAtLeast('', '1.8.3'))

  const drv = await Driver.create(baseDriver(10))
  const uOld = await newUser(60), uCap = await newUser(61, { rideCheckCapableAt: new Date() })
  const T = new Date('2001-03-01T10:00:00Z')
  const at = new Date(T.getTime() - (RIDE_CHECK.ANSWER_WAIT_MIN + 5) * MIN)
  const mk = async (u, kind, extra = {}, chk = {}) => (await Ride.collection.insertOne({
    riderId: u._id, riderName: TAG, driverId: drv._id, service: 'taxi', status: 'ongoing', vehicleType: VT, paymentMode: 'cash',
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 0.1, dropLng: ORIGIN.lng, fare: 200, totalFare: 200,
    rideChecks: [{ _id: new ObjectId(), kind, at, lat: ORIGIN.lat, lng: ORIGIN.lng, distM: 3000, ...chk }],
    rideCheckOpenAt: at, createdAt: at, updatedAt: at, ...extra,
  })).insertedId
  const A = await mk(uOld, 'long_stop')
  const A2 = await mk(uOld, 'long_stop', {}, { driverAnswer: 'ok' })
  const B = await mk(uOld, 'deviation')
  const C = await mk(uOld, 'deviation', {}, { driverAnswer: 'ok' })
  const D = await mk(uCap, 'long_stop', {}, { driverAnswer: 'ok' })
  const E = await mk(uOld, 'long_stop', { riderAppVersion: '1.8.3' }, { driverAnswer: 'ok' })
  const F = await mk(uOld, 'long_stop', { riderAppVersion: '1.8.2' }, { driverAnswer: 'ok' })
  const n = await RC.escalateUnansweredChecks(50, T)
  const state = async id => {
    const r = await Ride.findById(id).lean()
    return { tickets: await SupportTicket.countDocuments({ rideId: id }), skipped: r.rideChecks[0].reviewSkipped || null, reviewAt: !!r.rideChecks[0].reviewAt, needsReview: r.needsReview === true, open: !!r.rideCheckOpenAt }
  }
  const sA = await state(A), sA2 = await state(A2), sB = await state(B), sC = await state(C), sD = await state(D), sE = await state(E), sF = await state(F)
  const skip = s => s.tickets === 0 && s.skipped === 'rider_app_cannot_answer' && s.reviewAt && !s.needsReview && !s.open
  const esc = s => s.tickets === 1 && s.skipped === null && s.reviewAt && s.needsReview && !s.open
  check('17 old app, long stop nobody answered (captain silent too): ticket', esc(sA), S(sA))
  check('17 old app, long stop the captain answered OK: no ticket, marked rider_app_cannot_answer', skip(sA2), S(sA2))
  check('17 old app, deviation the captain did not answer: still a ticket', esc(sB), S(sB))
  check('17 old app, deviation the captain answered OK: no ticket', skip(sC), S(sC))
  check('17 rider known able to answer (account), captain said OK: still a ticket', esc(sD), S(sD))
  check('17 ride says app 1.8.3, captain said OK: still a ticket', esc(sE), S(sE))
  check('17 ride says app 1.8.2, captain answered OK: no ticket', skip(sF), S(sF))
  check('17 escalation count = the 4 tickets', n === 4, `n=${n}`)

  // How the server learns the rider's app can answer.
  const mkLive = async (u, extra = {}) => (await Ride.collection.insertOne({
    riderId: u._id, riderName: TAG, driverId: drv._id, service: 'taxi', status: 'ongoing', vehicleType: VT, paymentMode: 'cash',
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 0.1, dropLng: ORIGIN.lng, fare: 200, totalFare: 200,
    createdAt: new Date(), updatedAt: new Date(), ...extra,
  })).insertedId
  const uH = await newUser(62), uN = await newUser(63), uZ = await newUser(64), uA = await newUser(65), uL = await newUser(66), uO = await newUser(67)
  const gH = await mkLive(uH), gN = await mkLive(uN), gZ = await mkLive(uZ)
  const rH = await http('GET', `/api/rides/${gH}`, tok('user', uH._id), undefined, { 'x-app-version': '1.8.4+28' })
  await http('GET', `/api/rides/${gN}`, tok('user', uN._id), undefined, { 'x-app-version': '1.8.2' })
  await http('GET', `/api/rides/${gZ}`, tok('user', uZ._id))
  const [rgH, rgN, rgZ] = await Promise.all([gH, gN, gZ].map(id => Ride.findById(id).lean()))
  const [vH, vN, vZ] = await Promise.all([uH, uN, uZ].map(u => User.findById(u._id).lean()))
  const body = rH.j.ride || rH.j
  check('17 GET /rides/{id} with x-app-version 1.8.4: stored on the ride, rider marked able; not in the response',
    rH.s === 200 && rgH.riderAppVersion === '1.8.4+28' && !!vH.rideCheckCapableAt && body.riderAppVersion === undefined, S({ s: rH.s, v: rgH.riderAppVersion, cap: vH.rideCheckCapableAt }))
  check('17 x-app-version 1.8.2: stored, not marked able', rgN.riderAppVersion === '1.8.2' && !vN.rideCheckCapableAt)
  check('17 no header (today\'s apps): nothing stored', rgZ.riderAppVersion === undefined && !vZ.rideCheckCapableAt)
  const as = await http('GET', '/api/user/auto-share', tok('user', uA._id))
  check('17 GET /user/auto-share (1.8.3 screen) marks the rider able', as.s === 200 && !!(await User.findById(uA._id).lean()).rideCheckCapableAt, S(as))
  const L = await mkLive(uL, { status: 'completed', completedAt: new Date() })
  const li = await http('GET', `/api/rides/${L}/lost-item`, tok('user', uL._id))
  check('17 GET /rides/{id}/lost-item (1.8.3 screen) marks the rider able', li.s === 200 && !!(await User.findById(uL._id).lean()).rideCheckCapableAt, S(li))
  const cid = new ObjectId()
  const O = await mkLive(uO, { rideChecks: [{ _id: cid, kind: 'long_stop', at: new Date(), distM: 100 }], rideCheckOpenAt: new Date() })
  const ans = await RC.answerRideCheck(String(O), String(cid), 'rider', 'ok')
  check('17 a rider answer marks the rider able', ans.ok && !!(await User.findById(uO._id).lean()).rideCheckCapableAt, S(ans))
}

// ── 19: outstation online prepay (in-process, Razorpay stubbed) ──────────────
async function testPrepay() {
  const rz = req('lib/razorpay.ts')
  const prepay = req('lib/prepay.ts')
  const orders = {}
  rz.fetchRazorpayOrder = async id => { const o = orders[id]; return !o || o === 'fail' ? { ok: false, error: 'stub: unreachable' } : { ok: true, order: o } }
  rz.verifyRazorpaySignature = async () => true
  rz.razorpayGate = async () => null
  const { NextRequest } = req('node_modules/next/server.js')
  const verify = req('app/api/payment/razorpay/verify/route.ts').POST
  const u = await newUser(70, { walletBalance: 0 })
  const ut = tok('user', u._id)
  const callVerify = async body => {
    const r = new NextRequest('http://127.0.0.1:3200/api/payment/razorpay/verify', { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${ut}` }, body: JSON.stringify(body) })
    const res = await verify(r)
    return { s: res.status, j: await res.json() }
  }
  const order = (id, rupees, extra = {}) => ({ id, amount: rupees * 100, amount_paid: rupees * 100, notes: { userId: String(u._id), purpose: 'outstation_prepay' }, created_at: Math.floor(Date.now() / 1000), ...extra })
  const T0 = Date.parse('2001-05-01T10:00:00Z')
  const backdate = pid => RazorpayPrepay.collection.updateOne({ paymentId: pid }, { $set: { createdAt: new Date(T0) } })
  const wallet = async () => (await User.findById(u._id).lean()).walletBalance || 0
  const sweep = (plusMin = 31) => prepay.sweepOrphanPrepayments(50, T0 + plusMin * MIN)

  orders.order_orange1222_a = order('order_orange1222_a', 500)
  let r = await callVerify({ orderId: 'order_orange1222_a', paymentId: 'pay_orange1222_a', signature: 'sig', purpose: 'outstation_prepay' })
  let row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_a' }).lean()
  check('19 verify (prepay): recorded from Razorpay\'s order — ₹500, open, source verify; response recorded:true', r.s === 200 && r.j.success && r.j.recorded === true && row && row.amount === 500 && row.state === 'open' && row.source === 'verify', S({ r, row }))
  await callVerify({ orderId: 'order_orange1222_a', paymentId: 'pay_orange1222_a', signature: 'sig', purpose: 'outstation_prepay' })
  await prepay.notePrepayCaptured({ paymentId: 'pay_orange1222_a', orderId: 'order_orange1222_a', userId: String(u._id), amount: 500, source: 'webhook' })
  check('19 verify twice + webhook: one record', (await RazorpayPrepay.countDocuments({ paymentId: 'pay_orange1222_a' })) === 1)
  await backdate('pay_orange1222_a')
  let out = await sweep()
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_a' }).lean()
  check('19 no booking within 30 min (no webhook needed): refunded ₹500 to the wallet once', out.onlineRefunded === 1 && (await wallet()) === 500 && row.state === 'refunded'
    && (await WalletTransaction.countDocuments({ userId: u._id, ref: 'refund:orphan:pay_orange1222_a' })) === 1, S({ out, row }))
  await sweep(35)
  const rr = await prepay.refundRefusedPrepayment(String(u._id), { service: 'outstation', paymentMode: 'online', fare: 600, prepaid: { orderId: 'order_orange1222_a', paymentId: 'pay_orange1222_a', signature: 'sig' } })
  check('19 never twice: a later sweep and a refused-booking refund add nothing', rr === null && (await wallet()) === 500)

  orders.order_orange1222_b = order('order_orange1222_b', 700)
  await prepay.recordVerifiedPrepayment(String(u._id), 'order_orange1222_b', 'pay_orange1222_b')
  await Ride.collection.insertOne({ riderId: u._id, riderName: TAG, service: 'outstation', status: 'pending', paymentMode: 'online', prepaidVia: 'online', prepaidRef: 'pay_orange1222_b', fare: 700, totalFare: 700, createdAt: new Date(), updatedAt: new Date() })
  await backdate('pay_orange1222_b')
  out = await sweep()
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_b' }).lean()
  check('19 a booking used it: linked, not refunded', out.linked === 1 && row.state === 'linked' && (await wallet()) === 500, S({ out, row }))

  orders.order_orange1222_c = 'fail'
  const rc = await prepay.recordVerifiedPrepayment(String(u._id), 'order_orange1222_c', 'pay_orange1222_c')
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_c' }).lean()
  check('19 Razorpay unreachable at verify: recorded unconfirmed (amount 0)', rc === 'unconfirmed' && row && row.amount === 0 && row.state === 'open', S({ rc, row }))
  await backdate('pay_orange1222_c')
  out = await sweep()
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_c' }).lean()
  check('19 still unreachable at the sweep: nothing credited, left open', row.state === 'open' && (await wallet()) === 500, S({ out, row }))
  orders.order_orange1222_c = order('order_orange1222_c', 300)
  out = await sweep(34)
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_c' }).lean()
  check('19 confirmed on a later sweep: ₹300 refunded', row.state === 'refunded' && row.amount === 300 && (await wallet()) === 800, S({ out, row }))

  orders.order_orange1222_d = order('order_orange1222_d', 900, { notes: { userId: String(new ObjectId()), purpose: 'outstation_prepay' } })
  r = await callVerify({ orderId: 'order_orange1222_d', paymentId: 'pay_orange1222_d', signature: 'sig', purpose: 'outstation_prepay' })
  check('19 someone else\'s order: not recorded, no recorded flag', r.s === 200 && r.j.recorded === undefined && !(await RazorpayPrepay.exists({ paymentId: 'pay_orange1222_d' })), S(r))

  orders.order_orange1222_e = order('order_orange1222_e', 400)
  await prepay.recordVerifiedPrepayment(String(u._id), 'order_orange1222_e', 'pay_orange1222_e')
  await User.updateOne({ _id: u._id }, { $push: { walletRechargeRefs: prepay.prepayToken('pay_orange1222_e') } })   // a booking claimed it, then died
  await backdate('pay_orange1222_e')
  out = await sweep()
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_e' }).lean()
  check('19 claimed by a booking that never finished: state review, nothing credited', row.state === 'review' && (await wallet()) === 800, S({ out, row }))

  // Records Razorpay cannot confirm take turns: they never starve a real orphan.
  for (const k of ['f1', 'f2', 'f3']) {
    orders[`order_orange1222_${k}`] = 'fail'
    await prepay.recordVerifiedPrepayment(String(u._id), `order_orange1222_${k}`, `pay_orange1222_${k}`)
    await RazorpayPrepay.collection.updateOne({ paymentId: `pay_orange1222_${k}` }, { $set: { createdAt: new Date(T0 - 10 * MIN) } })
  }
  orders.order_orange1222_g = order('order_orange1222_g', 250)
  await prepay.recordVerifiedPrepayment(String(u._id), 'order_orange1222_g', 'pay_orange1222_g')
  await backdate('pay_orange1222_g')
  const T1 = T0 + 40 * MIN
  await prepay.sweepOrphanPrepayments(3, T1)
  out = await prepay.sweepOrphanPrepayments(3, T1 + 1000)
  row = await RazorpayPrepay.findOne({ paymentId: 'pay_orange1222_g' }).lean()
  check('19 three unconfirmed records filling the batch (limit 3) do not starve a real orphan: refunded on the next sweep', row.state === 'refunded' && (await wallet()) === 1050, S({ out, row }))
}

// ── 20: OTP send ─────────────────────────────────────────────────────────────
async function testOtp() {
  const sms = req('lib/sms.ts')
  const otp = req('lib/otp.ts')
  const real = sms.sendOtpSms
  const lastSent = async (phone, role = 'user') => (await Otp.findOne({ phone, role }).lean())?.lastSentAt || null
  try {
    sms.sendOtpSms = () => new Promise(r => setTimeout(() => r({ success: false, message: 'stub: late failure' }), 5500))
    let t = Date.now()
    let r = await otp.issueOtp(PHONE(40), 'user', IPS[0])
    const took = Date.now() - t
    const sentAfter = await lastSent(PHONE(40))
    check('20 slow gateway: 200 pending:true after ~4 s (not waiting for the gateway)', r.ok && r.status === 200 && r.pending === true && took >= otp.OTP_GATEWAY_WAIT_MS - 100 && took < 5300 && !!sentAfter, S({ r, took }))
    await sleep(2500)
    check('20 slow send that then fails: the cooldown is lifted (a resend works)', (await lastSent(PHONE(40))) === null)

    sms.sendOtpSms = async () => ({ success: false, message: 'stub: gateway down' })
    r = await otp.issueOtp(PHONE(41), 'user', IPS[0])
    check('20 gateway refuses at once: 502, no cooldown left behind', !r.ok && r.status === 502 && (await lastSent(PHONE(41))) === null, S(r))
    sms.sendOtpSms = async () => ({ success: true })
    r = await otp.issueOtp(PHONE(41), 'user', IPS[0])
    check('20 …so the next request sends at once (200, not pending)', r.ok && r.status === 200 && !r.pending, S(r))
    sms.sendOtpSms = () => Promise.reject(new Error('stub: boom'))
    r = await otp.issueOtp(PHONE(39), 'user', IPS[0])
    check('20 gateway throws: 502, no cooldown', !r.ok && r.status === 502 && (await lastSent(PHONE(39))) === null, S(r))
  } finally { sms.sendOtpSms = real }

  // HTTP: the cooldown / limits answer before any SMS is sent.
  const XA = { 'x-forwarded-for': IPS[0] }, XB = { 'x-forwarded-for': IPS[1] }
  await Otp.create({ phone: PHONE(42), role: 'user', otpHash: 'x', attempts: 0, lastSentAt: new Date(), expiresAt: new Date(Date.now() + 5 * MIN) })
  let r = await http('POST', '/api/auth/user/send-otp', null, { phone: PHONE(42) }, XA)
  const coolOk = x => x.s === 429 && x.j.code === 'OTP_COOLDOWN' && x.j.otpSent === true && Number.isInteger(x.j.retryAfter) && x.j.retryAfter >= 1 && x.j.retryAfter <= 30 && typeof x.j.error === 'string' && x.j.error.length > 0
  check('20 rider cooldown: 429 {error, code OTP_COOLDOWN, retryAfter (s), otpSent true}', coolOk(r), S(r))
  const oldest = Date.now() - 2 * 3600_000
  await OtpSendLog.insertMany(Array.from({ length: 10 }, (_, i) => ({ phone: PHONE(43), role: 'user', ip: '', createdAt: new Date(oldest + i * 60_000) })))
  r = await http('POST', '/api/auth/user/send-otp', null, { phone: PHONE(43) }, XA)
  const limOk = (x, lo, hi) => x.s === 429 && x.j.code === 'OTP_RATE_LIMIT' && Number.isInteger(x.j.retryAfter) && x.j.retryAfter >= lo && x.j.retryAfter <= hi && typeof x.j.error === 'string' && x.j.otpSent === undefined
  check('20 rider daily limit: 429 {error, code OTP_RATE_LIMIT, retryAfter ≈ 22 h}', limOk(r, 22 * 3600 - 120, 22 * 3600 + 120), S(r))
  for (let i = 0; i < 3; i++) await http('POST', '/api/auth/user/send-otp', null, { phone: '12' }, XA)
  r = await http('POST', '/api/auth/user/send-otp', null, { phone: PHONE(42) }, XA)
  check('20 rider burst (6th in 10 min from one IP): 429 {error, code OTP_RATE_LIMIT, retryAfter ≤ 600}', limOk(r, 1, 600), S(r))
  await Otp.create({ phone: PHONE(44), role: 'driver', otpHash: 'x', attempts: 0, lastSentAt: new Date(), expiresAt: new Date(Date.now() + 5 * MIN) })
  r = await http('POST', '/api/auth/driver/send-otp', null, { phone: PHONE(44) }, XB)
  check('20 captain cooldown: same contract', coolOk(r), S(r))
  await OtpSendLog.insertMany(Array.from({ length: 10 }, (_, i) => ({ phone: PHONE(45), role: 'driver', ip: '', createdAt: new Date(oldest + i * 60_000) })))
  r = await http('POST', '/api/auth/driver/send-otp', null, { phone: PHONE(45) }, XB)
  check('20 captain daily limit: same contract', limOk(r, 22 * 3600 - 120, 22 * 3600 + 120), S(r))
}

// ── 21: expiry dates at registration ─────────────────────────────────────────
async function testDocs() {
  await DocumentType.create({ key: DOCKEY, name: 'Orange1222 Permit', category: 'driving', needsNumber: false, needsBack: false, needsExpiry: true, required: false, isActive: true, order: 98, vehicleTypes: [VT] })
  await DocumentType.create({ key: DOCKEY2, name: 'Orange1222 Fitness', category: 'vehicle', needsNumber: true, needsBack: false, needsExpiry: true, required: true, isActive: true, order: 99, vehicleTypes: [VT] })
  const { missingRequiredDocs } = req('lib/doc-types.ts')
  const reqKeys = (await missingRequiredDocs([], VT, false)).map(m => m.key)
  const types = await DocumentType.find({ key: { $in: reqKeys } }).lean()
  const docFor = (t, expiry) => ({ name: t.name, type: t.key, number: 'NUM-1222', frontUrl: file(), ...(t.needsBack ? { backUrl: file() } : {}), ...(t.needsExpiry ? { expiryDate: expiry } : {}) })
  const all = (over = {}) => types.map(t => docFor(t, over[t.key] ?? dmy(day(200))))
  const d = await Driver.create(baseDriver(20, { status: 'pending', registrationStep: 'documents', documents: [] }))
  const t = tok('driver', d._id)
  const URL = '/api/auth/driver/register/documents'
  check('21 setup: the fitness type is required for this vehicle type', reqKeys.includes(DOCKEY2), S(reqKeys))

  let r = await http('POST', URL, t, { documents: all({ [DOCKEY2]: day(0) }) })
  check('21 required document expiring TODAY → 400 DOC_EXPIRED_DATE {docs, missing}', r.s === 400 && r.j.code === 'DOC_EXPIRED_DATE' && r.j.docs?.[0]?.type === DOCKEY2 && r.j.missing?.includes(DOCKEY2) && /today or already past/.test(r.j.error || ''), S(r))
  r = await http('POST', URL, t, { documents: [...all(), { name: 'Orange1222 Permit', type: DOCKEY, frontUrl: file(), expiryDate: dmy(day(-3)) }] })
  check('21 optional document already expired (dd-MM-yyyy) → 400 DOC_EXPIRED_DATE', r.s === 400 && r.j.code === 'DOC_EXPIRED_DATE' && r.j.docs?.[0]?.type === DOCKEY, S(r))
  r = await http('POST', URL, t, { documents: [...all(), { name: 'Orange1222 Permit', type: DOCKEY, frontUrl: file(), expiryDate: 'soon' }] })
  check('21 unreadable expiry → 400 DOC_EXPIRED_DATE', r.s === 400 && r.j.code === 'DOC_EXPIRED_DATE', S(r))
  const noExp = types.find(x => !x.needsExpiry)
  const okDocs = [...all(), { name: 'Orange1222 Permit', type: DOCKEY, frontUrl: file(), expiryDate: day(30) }]
  if (noExp) okDocs[okDocs.findIndex(x => x.type === noExp.key)].expiryDate = day(-30)
  r = await http('POST', URL, t, { documents: okDocs })
  const saved = await Driver.findById(d._id).lean()
  check('21 future expiries accepted; a type without expiry is not checked (past date ignored)', r.s === 200 && r.j.success && saved.documents.length === okDocs.length, S(r))

  // Approved captain adding a document (locked path).
  const dl = await Driver.create(baseDriver(21, { documents: types.map(x => ({ ...docFor(x, day(200)), fileUrl: '/api/files/x.jpg', status: 'verified' })) }))
  const tl = tok('driver', dl._id)
  r = await http('POST', URL, tl, { documents: [{ name: 'Orange1222 Permit', type: DOCKEY, frontUrl: file(), expiryDate: day(-1) }] })
  check('21 approved captain adding an expired document → 400 DOC_EXPIRED_DATE', r.s === 400 && r.j.code === 'DOC_EXPIRED_DATE', S(r))
  r = await http('POST', URL, tl, { documents: [{ name: 'Orange1222 Permit', type: DOCKEY, frontUrl: file(), expiryDate: day(10) }] })
  check('21 …with a future expiry → added', r.s === 200 && (r.j.added || []).includes(DOCKEY), S(r))

  // Vehicle added after registration: today is not enough any more.
  const { checkVehicleDocs } = req('lib/vehicle-docs.ts')
  const { requiredVehicleDocs } = req('lib/vehicle-docs.ts')
  const vtypes = await requiredVehicleDocs(VT)
  const up = async () => { const name = `${Date.now()}${crypto.randomInt(100, 999)}-${crypto.randomBytes(6).toString('hex')}.jpg`; await Upload.create({ name, ownerType: 'driver', ownerId: String(d._id), private: true, purpose: 'kyc', mime: 'image/jpeg', size: 100 }); return `/api/files/${name}` }
  const vdocs = async exp => Promise.all(vtypes.map(async x => ({ type: x.key, frontUrl: await up(), ...(x.needsBack ? { backUrl: await up() } : {}), number: 'GJ01AB1222', ...(x.needsExpiry ? { expiry: exp } : {}) })))
  let v = await checkVehicleDocs(await vdocs(dmy(day(0))), VT, String(d._id))
  check('21 vehicle add: expiry today → refused, says why', !!v.missing && v.missing.some(m => m.type === DOCKEY2) && /today or already past/.test(v.error), S(v))
  v = await checkVehicleDocs(await vdocs(dmy(day(1))), VT, String(d._id))
  check('21 vehicle add: expiry tomorrow → accepted', !!v.docs && v.docs.some(x => x.type === DOCKEY2), S(v))
}

// ── 22: Go Home and services ─────────────────────────────────────────────────
async function testGoHome() {
  const gh = req('lib/go-home.ts')
  const cfg = { enabled: true, usesPerDay: 3, maxHours: 2 }
  const home = offset(ORIGIN, 0, 20000)
  const goHome = () => ({ active: true, lat: home.lat, lng: home.lng, startedAt: new Date(Date.now() - 10 * MIN), expiresAt: new Date(Date.now() + 2 * 3600_000) })
  const base = { goHome: goHome(), currentLat: ORIGIN.lat, currentLng: ORIGIN.lng }
  check('22 goHomeLive: outstation / rental only → not live (end service)', S(gh.goHomeLive({ ...base, acceptsTaxi: false, acceptsOutstation: true, acceptsRental: true }, cfg)) === S({ live: false, end: 'service' }))
  check('22 goHomeLive: taxi on → live', gh.goHomeLive({ ...base, acceptsTaxi: true }, cfg).live === true)
  check('22 goHomeLive: parcel only → live', gh.goHomeLive({ ...base, acceptsTaxi: false, acceptsDelivery: true, activeService: 'delivery' }, cfg).live === true)
  const outRide = { service: 'outstation', tripType: 'one_way', pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat - 1, dropLng: ORIGIN.lng }
  check('22 goHomeAllows: an outstation-only captain is offered outstation rides again', gh.goHomeAllows({ ...base, acceptsTaxi: false, acceptsOutstation: true }, outRide, cfg, false) === true)

  const d1 = await Driver.create(baseDriver(30, { goHome: goHome() }))
  let r = await http('POST', '/api/auth/driver/preferences', tok('driver', d1._id), { activeServices: ['outstation', 'rental'] })
  let x = await Driver.findById(d1._id).lean()
  check('22 preferences → only outstation + rental: Go Home ended (reason service), goHomeEnded:true', r.s === 200 && r.j.goHomeEnded === true && x.goHome.active === false && x.goHome.endReason === 'service', S({ r, g: x.goHome }))
  const d2 = await Driver.create(baseDriver(31, { goHome: goHome() }))
  r = await http('POST', '/api/auth/driver/preferences', tok('driver', d2._id), { activeServices: ['taxi', 'outstation'] })
  x = await Driver.findById(d2._id).lean()
  check('22 preferences keeping taxi: Go Home stays on', r.s === 200 && r.j.goHomeEnded === undefined && x.goHome.active === true, S({ r, g: x.goHome }))
}

// ── 23: captain pushes in their language ─────────────────────────────────────
async function testI18n() {
  const I = req('lib/driver-i18n.ts')
  const { localised } = req('lib/push.ts')
  const { cancelLimitMessage } = req('lib/cancel-limit.ts')
  const { HELP_TYPES } = req('lib/driver-help.ts')
  const keys = Object.keys(I.DRIVER_TEXTS).filter(k => k !== 'raw')
  const ph = s => (s.match(/\{\w+\}/g) || []).sort().join(',')
  const noHi = keys.filter(k => !I.DRIVER_TEXTS[k].hi)
  const badPh = keys.filter(k => I.DRIVER_TEXTS[k].hi && ph(I.DRIVER_TEXTS[k].en) !== ph(I.DRIVER_TEXTS[k].hi))
  const trip = keys.filter(k => /trip/i.test(I.DRIVER_TEXTS[k].en))
  check('23 every captain text has Hindi with the same {placeholders}', noHi.length === 0 && badPh.length === 0, S({ noHi, badPh }))
  check('23 captain English never says "trip"', trip.length === 0, S(trip))
  check('23 dt: hi / en / unset / gu / unknown (falls back)', I.dt('hi', 'cancel.title') === 'राइड कैंसिल हो गई' && I.dt('en', 'cancel.title') === 'Ride cancelled'
    && I.dt(null, 'cancel.title') === 'Ride cancelled' && I.dt('gu', 'cancel.title') === 'રાઇડ કેન્સલ થઈ' && I.dt('xx', 'cancel.title') === 'Ride cancelled')
  {
    // gu / mr / pa / bn / raj: every captain text, same {placeholders} as English, no Latin words left (bar Gora / UPI / CNG)
    const ph = x => (String(x).match(/\{\w+\}/g) || []).sort().join(',')
    const gaps = []
    for (const [k, e] of Object.entries(I.DRIVER_TEXTS)) {
      if (k === 'raw') continue
      for (const l of ['gu', 'mr', 'pa', 'bn', 'raj']) {
        const v = e[l]
        if (!v) gaps.push(`${k}:${l} missing`)
        else if (ph(v) !== ph(e.en)) gaps.push(`${k}:${l} placeholders`)
        else if (/[a-z]{4,}/i.test(v.replace(/Gora Captain|Gora|\{\w+\}/g, ''))) gaps.push(`${k}:${l} latin`)
      }
    }
    check('23 every captain text has gu / mr / pa / bn / raj with the same {placeholders}', gaps.length === 0, S(gaps))
  }
  check('23 English of the cancel-limit push = cancelLimitMessage (1 and 3)',
    I.dt('en', 'cancelLimit.bodyOne', { limit: 3 }) === cancelLimitMessage(1, 3) && I.dt('en', 'cancelLimit.body', { count: 3, limit: 3 }) === cancelLimitMessage(3, 3))
  check('23 help type names: English = HELP_TYPES labels', HELP_TYPES.every(h => I.dt('en', `help.type.${h.key}`) === h.label))
  const m = I.driverMsg({ key: 'help.near.title' }, { key: 'help.near.bodyFee', params: { type: I.helpTypeRef('battery'), km: '1.2', fee: 50 } }, { channelId: 'ride_updates' })
  check('23 driverMsg keeps the English title / body', m.title === 'A captain near you needs help' && m.body === 'Battery down (jump start) · 1.2 km away · earn ₹50' && m.channelId === 'ride_updates', S(m))
  const hi = localised(m, 'hi'), en = localised(m, 'en'), plain = { title: 'T', body: 'B' }
  check('23 push for a Hindi captain: title / body in Hindi, nested help type too', hi.title === 'आपके पास एक कैप्टन को मदद चाहिए' && hi.body === 'बैटरी डाउन (जंप स्टार्ट) · 1.2 किमी दूर · ₹50 कमाएं' && hi.i18n === undefined, S(hi))
  check('23 push for an English / unset captain: unchanged English; a plain message untouched', en.title === m.title && en.body === m.body && localised(plain, 'hi') === plain)

  // fcm-token language contract.
  const d = await Driver.create(baseDriver(40))
  const t = tok('driver', d._id)
  const URL = '/api/auth/driver/fcm-token'
  const tk = `orange1222-${crypto.randomBytes(8).toString('hex')}`
  let r = await http('POST', URL, t, { token: tk, language: 'hi' })
  let x = await Driver.findById(d._id).lean()
  check('23 fcm-token {token, language hi}: both stored', r.s === 200 && r.j.success && r.j.language === 'hi' && x.fcmToken === tk && x.appLanguage === 'hi', S(r))
  r = await http('POST', URL, t, { language: 'gu' })
  x = await Driver.findById(d._id).lean()
  check('23 fcm-token {language} alone: stored, token kept', r.s === 200 && r.j.language === 'gu' && x.fcmToken === tk && x.appLanguage === 'gu', S(r))
  r = await http('POST', URL, t, { language: 'xx' })
  x = await Driver.findById(d._id).lean()
  check('23 unknown language ignored (200, language null, old one kept)', r.s === 200 && r.j.language === null && x.appLanguage === 'gu', S(r))
  check('23 nothing at all → 400', (await http('POST', URL, t, {})).s === 400 && (await http('POST', URL, t, { token: '' })).s === 400)
  await Driver.updateOne({ _id: d._id }, { $unset: { fcmToken: 1 } })   // no push may ever leave for this test captain

  // A feed row written in the captain's language.
  const { notifyClaimAttempt } = req('lib/driver-vehicles.ts')
  const dh = await Driver.create(baseDriver(41, { appLanguage: 'hi' })), de = await Driver.create(baseDriver(42))
  await notifyClaimAttempt(dh._id, 'GJ01OR1222')
  await notifyClaimAttempt(de._id, 'GJ01OR1223')
  const fh = await PushNotification.findOne({ targetUserId: String(dh._id) }).lean(), fe = await PushNotification.findOne({ targetUserId: String(de._id) }).lean()
  check('23 vehicle alert feed row: Hindi for a Hindi captain', fh && fh.title === 'गाड़ी अलर्ट' && /GJ01OR1222/.test(fh.message) && /सपोर्ट/.test(fh.message), S(fh))
  check('23 …and the same English as before for others', fe && fe.title === 'Vehicle alert' && fe.message === 'Someone tried to add your vehicle GJ01OR1223 to another account. If this was not you, please contact support.', S(fe))
}

// ── stale online sweep: auto_offline push, captains driving to a pickup ──────
async function testAutoOffline() {
  const P = req('lib/push.ts')
  const Dsp = req('lib/dispatch.ts')
  const I = req('lib/driver-i18n.ts')
  const T = new Date('2001-06-01T10:00:00Z')
  const cutT = new Date(T.getTime() - Dsp.STALE_ONLINE.NO_LOCATION_MIN * MIN)
  // Safety: at this clock only this test's captains may look stale.
  const others = await Driver.countDocuments({ isOnline: true, phone: { $not: PHONE_RE }, $or: [{ locationUpdatedAt: null }, { locationUpdatedAt: { $lt: new Date(T.getTime() + 5 * MIN) } }] })
  if (others) { check('offline: no other captain would be swept at the 2001 clock (not run)', false, `${others} other captain(s)`); return }

  const old = new Date(T.getTime() - 30 * MIN)
  const mkD = (n, extra = {}) => Driver.create(baseDriver(n, { isOnline: true, locationUpdatedAt: old, ...extra }))
  const mkR = (d, status, extra = {}) => Ride.collection.insertOne({
    riderName: TAG, driverId: d._id, service: 'taxi', status, vehicleType: VT, paymentMode: 'cash',
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 0.1, dropLng: ORIGIN.lng, fare: 200, totalFare: 200,
    createdAt: new Date(T.getTime() - 5 * MIN), updatedAt: T, ...extra,
  })
  const dFree = await mkD(70, { appLanguage: 'hi' })
  const dNow = await mkD(71); await mkR(dNow, 'accepted')                                           // booked for now: driving to pickup
  const dSoon = await mkD(72); await mkR(dSoon, 'accepted', { createdAt: new Date(T.getTime() - DAY), scheduledAt: new Date(T.getTime() + 30 * MIN) })
  const dHire = await mkD(73); await mkR(dHire, 'accepted', { service: 'hire_driver', createdAt: new Date(T.getTime() - DAY), hireStartAt: new Date(T.getTime() + 45 * MIN) })
  const dLater = await mkD(74); await mkR(dLater, 'accepted', { service: 'outstation', createdAt: new Date(T.getTime() - DAY), departureAt: new Date(T.getTime() + 3 * 60 * MIN) })
  const dTrip = await mkD(75); await mkR(dTrip, 'ongoing')
  const dPick = await mkD(76); await mkR(dPick, 'arrived')
  const dOff = await mkD(77, { isOnline: false })
  const dFresh = await mkD(78, { locationUpdatedAt: new Date(T.getTime() - 5 * MIN) })
  const dSchedNear = await mkD(79); await mkR(dSchedNear, 'accepted', { service: 'outstation', createdAt: new Date(T.getTime() - DAY), departureAt: new Date(T.getTime() + 61 * MIN) })

  const sent = []
  const orig = P.pushToDriverAsync
  P.pushToDriverAsync = (id, msg) => { sent.push({ id: String(id), msg }) }
  try {
    const n = await Dsp.sweepStaleOnlineDrivers(200, T)
    const st = async d => { const x = await Driver.findById(d._id).select('isOnline autoOfflineAt').lean(); return { on: x.isOnline, auto: x.autoOfflineAt ? +x.autoOfflineAt : null } }
    const S1 = {}
    for (const [k, d] of Object.entries({ dFree, dNow, dSoon, dHire, dLater, dTrip, dPick, dOff, dFresh, dSchedNear })) S1[k] = await st(d)
    const to = id => sent.filter(p => p.id === String(id))
    check('offline: no ride → set offline (autoOfflineAt = sweep time)', S1.dFree.on === false && S1.dFree.auto === +T, S(S1.dFree))
    check('offline: accepted ride booked for now → kept online (driving to pickup)', S1.dNow.on === true && S1.dNow.auto === null, S(S1.dNow))
    check('offline: accepted ride with scheduledAt in 30 min → kept online', S1.dSoon.on === true, S(S1.dSoon))
    check('offline: accepted hire with hireStartAt in 45 min → kept online', S1.dHire.on === true, S(S1.dHire))
    check('offline: accepted outstation departing in 3 h / 61 min → set offline', S1.dLater.on === false && S1.dSchedNear.on === false, S({ l: S1.dLater, n: S1.dSchedNear }))
    check('offline: ongoing / arrived → kept online (as before)', S1.dTrip.on === true && S1.dPick.on === true, S({ t: S1.dTrip, p: S1.dPick }))
    check('offline: already offline / fresh location → untouched', S1.dOff.on === false && S1.dOff.auto === null && S1.dFresh.on === true, S({ o: S1.dOff, f: S1.dFresh }))
    check('offline: returns how many were set offline (3)', n === 3, S({ n }))
    const p = to(dFree._id)[0]
    check('offline: ONE push to each captain set offline, none to the others',
      sent.length === 3 && to(dFree._id).length === 1 && to(dLater._id).length === 1 && to(dSchedNear._id).length === 1, S(sent.map(x => x.id)))
    check('offline: push data.type auto_offline, channel general, English text',
      p && p.msg.data && p.msg.data.type === 'auto_offline' && p.msg.channelId === 'general' && p.msg.title === 'You are offline'
      && p.msg.body === 'Gora Captain was closed, so you were set offline. Open the app to go online again.', S(p && p.msg))
    const hi = p && P.localised(p.msg, 'hi')
    check('offline: push carries the keys → Hindi for a Hindi captain', hi && hi.title === I.dt('hi', 'offline.title') && hi.body === I.dt('hi', 'offline.body') && hi.title !== p.msg.title, S(hi))

    // Idempotent: the next minute's sweep finds them offline already.
    sent.length = 0
    const n2 = await Dsp.sweepStaleOnlineDrivers(200, new Date(T.getTime() + MIN))
    check('offline: next sweep → nobody new, no push', n2 === 0 && sent.length === 0, S({ n2, sent: sent.map(x => x.id) }))
    // Two sweeps at once on a newly stale captain: one push between them.
    const dRace = await mkD(83)
    const [a, b] = await Promise.all([Dsp.sweepStaleOnlineDrivers(200, new Date(T.getTime() + 2 * MIN)), Dsp.sweepStaleOnlineDrivers(200, new Date(T.getTime() + 2 * MIN))])
    check('offline: two sweeps at once → one push, counted once', a + b === 1 && sent.length === 1 && sent[0].id === String(dRace._id), S({ a, b, sent: sent.map(x => x.id) }))
  } finally {
    P.pushToDriverAsync = orig
  }

  // (c) GET /api/rides/driver/active returns scheduledAt.
  const dA = await Driver.create(baseDriver(84)), dB = await Driver.create(baseDriver(85))
  const when = new Date(Date.now() + 2 * 60 * MIN)
  await Ride.collection.insertOne({ riderName: TAG, driverId: dA._id, service: 'taxi', status: 'accepted', vehicleType: VT, paymentMode: 'cash',
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 0.1, dropLng: ORIGIN.lng, fare: 200, totalFare: 200,
    scheduledAt: when, createdAt: new Date(), updatedAt: new Date() })
  await Ride.collection.insertOne({ riderName: TAG, driverId: dB._id, service: 'taxi', status: 'ongoing', vehicleType: VT, paymentMode: 'cash',
    pickupLat: ORIGIN.lat, pickupLng: ORIGIN.lng, dropLat: ORIGIN.lat + 0.1, dropLng: ORIGIN.lng, fare: 200, totalFare: 200,
    createdAt: new Date(), updatedAt: new Date() })
  const rA = await http('GET', '/api/rides/driver/active', tok('driver', dA._id))
  const rB = await http('GET', '/api/rides/driver/active', tok('driver', dB._id))
  check('active ride: scheduledAt returned for a booked-for-later ride', rA.s === 200 && rA.j.ride && rA.j.ride.scheduledAt === when.toISOString(), S(rA))
  check('active ride: scheduledAt null (present) when booked for now', rB.s === 200 && rB.j.ride && 'scheduledAt' in rB.j.ride && rB.j.ride.scheduledAt === null, S(rB))
}

// ── 26: surge ────────────────────────────────────────────────────────────────
async function testSurge() {
  const adm = adminTok()
  const z = await Zone.collection.insertOne({ name: ZONE_NAME, isActive: false, createdAt: new Date(), updatedAt: new Date() })
  const zoneId = String(z.insertedId)
  check('26 GET /api/surge without login → 401', (await http('GET', '/api/surge')).s === 401)
  const g = await http('GET', '/api/surge', adm)
  check('26 GET /api/surge as admin → 200 list', g.s === 200 && Array.isArray(g.j.surges))
  const good = { zoneId, dayOfWeek: 'all', startTime: '08:00', endTime: '10:00', surgeMultiplier: 1.8, isActive: true, reason: 'Orange1222 rush' }
  check('26 create without password → 428', (await http('POST', '/api/surge', adm, good)).s === 428)
  let r = await http('POST', '/api/surge', adm, { ...good, surgeMultiplier: 2.5 }, PWD)
  check('26 create 2.5× → 400 SURGE_TOO_HIGH', r.s === 400 && r.j.code === 'SURGE_TOO_HIGH', S(r))
  r = await http('POST', '/api/surge', adm, { ...good, startTime: '25:00' }, PWD)
  check('26 create bad time → 400 BAD_SURGE', r.s === 400 && r.j.code === 'BAD_SURGE', S(r))
  r = await http('POST', '/api/surge', adm, { ...good, surgeMultiplier: '1.5' }, PWD)
  check('26 create multiplier as text → 400 BAD_SURGE', r.s === 400 && r.j.code === 'BAD_SURGE', S(r))
  r = await http('POST', '/api/surge', adm, { ...good, dayOfWeek: 'funday' }, PWD)
  check('26 create bad day → 400 BAD_SURGE', r.s === 400 && r.j.code === 'BAD_SURGE', S(r))
  r = await http('POST', '/api/surge', adm, { ...good, zoneId: String(new ObjectId()) }, PWD)
  check('26 create for a zone that does not exist → 400 BAD_ZONE', r.s === 400 && r.j.code === 'BAD_ZONE', S(r))
  r = await http('POST', '/api/surge', adm, { ...good, zoneName: 'Hacked', usedBy: 'x' }, PWD)
  const row = r.j._id ? await SurgePrice.findById(r.j._id).lean() : null
  check('26 create 1.8×: saved; zone name from the zone; unknown fields dropped', r.s === 201 && row && row.surgeMultiplier === 1.8 && row.zoneName === ZONE_NAME && row.usedBy === undefined, S({ r, row }))
  if (row) {
    r = await http('PUT', `/api/surge/${row._id}`, adm, { surgeMultiplier: 3 }, PWD)
    check('26 update to 3× → 400 SURGE_TOO_HIGH', r.s === 400 && r.j.code === 'SURGE_TOO_HIGH', S(r))
    r = await http('PUT', `/api/surge/${row._id}`, adm, { isActive: false }, PWD)
    check('26 update isActive only → 200, the rest kept', r.s === 200 && r.j.isActive === false && r.j.surgeMultiplier === 1.8, S(r))
    check('26 update with nothing → 400', (await http('PUT', `/api/surge/${row._id}`, adm, {}, PWD)).s === 400)
  }
  check('26 update a bad id → 404', (await http('PUT', '/api/surge/zzz', adm, { isActive: true }, PWD)).s === 404)
  const { pickSurge, SURGE_MAX } = req('lib/fares-policy.ts')
  const p = pickSurge([{ isActive: true, startTime: '00:00', endTime: '00:00', surgeMultiplier: 3, reason: 'old rule' }], new Date())
  check('26 an older 3× rule is charged as 2× (SURGE_MAX 2)', SURGE_MAX === 2 && p && p.multiplier === 2, S(p))
}

// ── 27: coupons ──────────────────────────────────────────────────────────────
async function testCoupons() {
  const promo = req('lib/promo.ts')
  await PromoCode.create({ code: 'ORANGE1222A', type: 'flat', value: 50, isActive: true, perRiderLimit: 2 })
  const pa = await PromoCode.findOne({ code: 'ORANGE1222A' }).lean()
  check('27 PromoCode keeps perRiderLimit', pa.perRiderLimit === 2)
  const u1 = await newUser(80)
  await Ride.collection.insertOne({ riderId: u1._id, riderName: TAG, service: 'taxi', status: 'completed', couponCode: 'ORANGE1222A', fare: 300, totalFare: 300, createdAt: new Date(), updatedAt: new Date() })
  const ev = await promo.evaluatePromo('ORANGE1222A', 300, null, { service: 'taxi', riderId: String(u1._id) })
  check('27 evaluate: 1 of 2 used → applies', ev.applied && ev.perRiderLimit === 2 && ev.discount === 50, S(ev))
  let res = await Promise.all(Array.from({ length: 5 }, () => promo.redeemPromo(ev, String(u1._id))))
  let cu = await CouponUse.findById(`${u1._id}:ORANGE1222A`).lean()
  check('27 5 bookings at once with 1 use left: exactly 1 gets it', res.filter(Boolean).length === 1 && cu?.n === 2, S({ res, cu }))
  const ev2 = await promo.evaluatePromo('ORANGE1222A', 300, null, { service: 'taxi', riderId: String(u1._id) })
  check('27 evaluate after: "already used" (counter counted, no ride yet)', !ev2.applied && /already used/.test(ev2.reason || ''), S(ev2))
  await promo.releasePromo('ORANGE1222A', 'promo', String(u1._id))
  cu = await CouponUse.findById(`${u1._id}:ORANGE1222A`).lean()
  const again = await promo.redeemPromo(ev, String(u1._id))
  check('27 a released use can be used again', cu?.n === 1 && again === true, S({ cu, again }))
  const u2 = await newUser(81)
  res = await Promise.all(Array.from({ length: 6 }, () => promo.redeemPromo(ev, String(u2._id))))
  check('27 new rider, 6 at once, limit 2: exactly 2', res.filter(Boolean).length === 2, S(res))

  await PromoCode.create({ code: 'ORANGE1222B', type: 'flat', value: 30, isActive: true, maxUses: 3 })
  const riders = await Promise.all([82, 83, 84, 85, 86].map(n => newUser(n)))
  const evB = { code: 'ORANGE1222B', discount: 30, applied: true, source: 'promo', perRiderLimit: 1 }
  res = await Promise.all(riders.map(u => promo.redeemPromo(evB, String(u._id))))
  let pb = await PromoCode.findOne({ code: 'ORANGE1222B' }).lean()
  check('27 global maxUses 3, 5 riders at once: exactly 3, usedCount 3', res.filter(Boolean).length === 3 && pb.usedCount === 3, S({ res, used: pb.usedCount }))
  const winner = riders[res.findIndex(Boolean)]
  await promo.releasePromo('ORANGE1222B', 'promo', String(winner._id))
  pb = await PromoCode.findOne({ code: 'ORANGE1222B' }).lean()
  check('27 release gives the global use back', pb.usedCount === 2)

  await PromoCode.create({ code: 'ORANGE1222C', type: 'flat', value: 30, isActive: true, maxUses: 1, usedCount: 1, perRiderLimit: 2 })
  const u8 = await newUser(87)
  const ok = await promo.redeemPromo({ code: 'ORANGE1222C', discount: 30, applied: true, source: 'promo', perRiderLimit: 2 }, String(u8._id))
  cu = await CouponUse.findById(`${u8._id}:ORANGE1222C`).lean()
  check('27 code ran out globally: refused and the rider\'s counter given back', ok === false && cu && cu.n === 0, S({ ok, cu }))
}

// ── pages render (the admin ride page with the record, the surge page) ───────
async function testPages(adm, rideId) {
  for (const p of ['/zones/surge', ...(rideId ? [`/rides/${rideId}`] : [])]) {
    const res = await fetch(BASE + p, { headers: { cookie: `admin_token=${adm}` }, redirect: 'manual' })
    check(`page ${p} renders`, res.status === 200, `status ${res.status}`)
  }
}

;(async () => {
  let before = null
  try {
    const ping = await fetch(BASE + '/api/auth/driver/documents/renewals').catch(() => null)
    if (!ping) { console.log(`FAIL  no dev server at ${BASE} (npx next dev -p 3200)`); process.exit(1) }
    await connectDB()
    await cleanup()
    before = await counts()
    adminDoc = (await Admin.create({ email: ADMIN_EMAIL, password: await bcrypt.hash(ADMIN_PWD, 10), name: 'Orange1222 test', role: 'admin' })).toObject()
    try {
      if (on('tripkm')) { testTripKmPure(); await testTripKmHttp(adminTok()) }
      if (on('waive')) await testWaive(adminTok())
      if (on('ridecheck')) await testRideCheck()
      if (on('prepay')) await testPrepay()
      if (on('otp')) await testOtp()
      if (on('docs')) await testDocs()
      if (on('gohome')) await testGoHome()
      if (on('i18n')) await testI18n()
      if (on('surge')) await testSurge()
      if (on('coupon')) await testCoupons()
      if (on('offline')) await testAutoOffline()
      if (!RUN.length) {
        const r = await Ride.findOne({ riderName: TAG, tripType: 'round_trip', rtKm: { $exists: true } }).select('_id').lean()
        await testPages(adminTok(), r && r._id)
      }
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
