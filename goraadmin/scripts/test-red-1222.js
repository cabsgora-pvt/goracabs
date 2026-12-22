// LOCAL ONLY — red fix round 2026-12-22:
//   R2  captain document renewal (lib/doc-renewal, /api/auth/driver/documents/renewals,
//       /api/drivers/[id]/documents/renewals, /api/review?tab=renewals, admin alerts)
//   R3  riders / drivers never see staff tickets or the system's notes
//       (lib/support-ticket-view, lib/dispatch openReviewTicket, the ticket routes)
//   R9  Finance cancellation fees (prepaid + wallet part, drivers' share off
//       platform net) and Ride.cancelledAt (lib/finance, lib/cancel-limit, the
//       cancel paths)
//
// Talks to the LOCAL dev server (`npx next dev -p 3200`, BASE below) for every
// route, and to the LOCAL Mongo of .env.local for fixtures and checks; the
// cancel-limit count is called in-process (sucrase). Refuses a non-local Mongo
// or server. Throwaway rows: users / drivers with phones 90122200xx, their
// rides / tickets / uploads / notifications / rate-limit buckets / audit rows,
// rides of a random zone, and the document type 'red1222_permit' (asked only of
// vehicle type 'Red1222 Cab'); all removed at the end (and at the start), and
// the collection counts are compared before / after.
//
//   node scripts/test-red-1222.js
//   MUTATE=1 node scripts/test-red-1222.js   break each fix once (the dev server
//                                            reloads it), check a test fails, restore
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

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  // [name, file, from, to]
  ['R2 a rejected renewal can be approved', 'lib/doc-renewal.ts', "  if (r.status !== 'pending') return", '  if (false) return'],
  ['R2 list ignores the 30-day window', 'lib/doc-renewal.ts', '(daysLeft as number) <= RENEW_WINDOW_DAYS', '(daysLeft as number) <= 365'],
  ['R2 expiry before the current one accepted', 'lib/doc-renewal.ts', ' || (doc.expiry && day <= doc.expiry)', ''],
  ['R2 back photo not required', 'app/api/auth/driver/documents/renewals/route.ts', 'if (c.doc.needsBack) return', 'if (false) return'],
  ['R2 foreign upload accepted', 'app/api/auth/driver/documents/renewals/route.ts', "const ref = await ownImageRef(u, req, 'driver', a.id)", 'const ref: any = u'],
  ['R2 non-approved captain may renew', 'lib/doc-renewal.ts', "if (!driver || driver.status !== 'approved') return []", 'if (!driver) return []'],
  ['R2 approve leaves docsExpired', 'lib/doc-renewal.ts', 'const docsExpired = await refreshDocsExpired(d._id)', 'const docsExpired: any[] = []'],
  ['R2 approve skips the vehicle copy', 'lib/doc-renewal.ts', 'const updateVehicle = vIdx >= 0 && !active.sharedFrom', 'const updateVehicle = false'],
  ['R2 reminders not restarted', 'lib/doc-renewal.ts', '.filter((k: any) => !String(k).startsWith(`${type}:`))', '.filter((k: any) => !!k)'],
  ['R3 rider list shows staff tickets', 'app/api/user/support/tickets/route.ts', "role: 'user', ...NOT_STAFF_TICKET }).sort", "role: 'user' }).sort"],
  ['R3 rider ticket detail shows staff tickets', 'app/api/user/support/tickets/[id]/route.ts', "const t: any = await SupportTicket.findOne({ _id: params.id, userId: a.id, role: 'user', ...NOT_STAFF_TICKET }).lean()", "const t: any = await SupportTicket.findOne({ _id: params.id, userId: a.id, role: 'user' }).lean()"],
  ['R3 old staff tickets (no flag) shown', 'lib/support-ticket-view.ts', 'export const NOT_STAFF_TICKET = { staffOnly: { $ne: true }, category: { $nin: STAFF_TICKET_CATEGORIES } }', 'export const NOT_STAFF_TICKET = { staffOnly: { $ne: true } }'],
  ['R3 new staff tickets not flagged', 'lib/dispatch.ts', "      role: 'user',\n      staffOnly: true,\n", "      role: 'user',\n"],
  ['R3 rider sees system notes', 'lib/support-ticket-view.ts', 'messages: visibleMessages(t.messages).map(', 'messages: (t.messages || []).map('],
  ['R3 driver sees system notes', 'lib/support-ticket-view.ts', 'return { ...rest, messages: visibleMessages(rest.messages) }', 'return { ...rest }'],
  ['R3 driver list shows staff tickets', 'app/api/auth/driver/support/tickets/route.ts', '.and([NOT_STAFF_TICKET])', ''],
  ['R3 admin reply to a staff ticket pushed to the rider', 'app/api/support/tickets/[id]/route.ts', '    if (isStaffTicket(ticket)) return\n', ''],
  ['R3 old staff-ticket replies left in the rider feed', 'app/api/auth/user/notifications/route.ts', 'if (staff.size) rows = rows.filter(', 'if (false) rows = rows.filter('],
  ['R2 captain feed drops the doc_expiry source', 'app/api/auth/driver/notifications/route.ts', "...(n.source === 'doc_expiry' ? { source: 'doc_expiry' } : {}),", ''],
  ['R9 wallet fees not collected', 'lib/finance.ts', 'const cancellationFeesCollected = round2((c.prepaid || 0) + (c.wallet || 0))', 'const cancellationFeesCollected = round2(c.prepaid)'],
  ['R9 wallet-only rides not matched', 'lib/finance.ts', '{ cancellationFeeWallet: { $gt: 0 } }, ', ''],
  ['R9 drivers\' share not off platform net', 'lib/finance.ts', ' - cancellationFeesToDrivers - refundsOnCompletedRides', ' - refundsOnCompletedRides'],
  ['R9 window by updatedAt only', 'lib/finance.ts', 'return { $or: [{ cancelledAt: w }, { cancelledAt: null, updatedAt: w }] }', 'return { updatedAt: w }'],
  ['R9 cancel limit by updatedAt', 'lib/cancel-limit.ts', '...cancelledInWindow({ $gte: since })', 'updatedAt: { $gte: since }'],
  ['R9 cancelRide does not stamp cancelledAt', 'lib/refunds.ts', "          cancelledAt: new Date(),\n", ''],
  ['R9 no-driver close does not stamp cancelledAt', 'lib/dispatch.ts', "        cancelledAt: now,\n        cancelledBy: 'system',\n", "        cancelledBy: 'system',\n"],
]
const sleep = ms => new Promise(r => setTimeout(r, ms))
if (process.env.MUTATE === '1') {
  (async () => {
    let bad = 0
    const only = (process.env.ONLY_MUT || '').split(',').filter(Boolean).map(Number)
    for (const [i, [name, rel, from, to]] of MUTATIONS.entries()) {
      if (only.length && !only.includes(i + 1)) continue
      const file = path.join(ROOT, rel)
      const orig = fs.readFileSync(file, 'utf8')
      const n = orig.split(from).length - 1
      if (n !== 1) { console.log(`SKIP?   ${i + 1}. ${name}: pattern found ${n} times`); bad++; continue }
      let r
      try {
        fs.writeFileSync(file, orig.replace(from, to))
        await sleep(3000)   // let the dev server see the change
        r = spawnSync(process.execPath, [__filename], { env: { ...process.env, MUTATE: '' }, encoding: 'utf8', timeout: 600_000 })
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
const { driverCancelsToday } = req('lib/cancel-limit.ts')
const { istMidnight } = req('lib/finance.ts')
const { expiryEnd } = req('lib/doc-expiry.ts')

let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 400) } catch { return String(o) } }
const { ObjectId } = mongoose.Types
const IST = 330 * 60_000, DAY = 86_400_000, MIN = 60_000
const PHONE = n => `90122200${String(n).padStart(2, '0')}`
const PHONE_RE = /^90122200\d\d$/
const PERMIT = 'red1222_permit'
const VT = 'Red1222 Cab'
const TAG = 'Red1222'
const ZONE = new ObjectId()
const day = n => new Date(Date.now() + IST + n * DAY).toISOString().slice(0, 10)
const dmy = s => s.split('-').reverse().join('-')
const fname = () => `${Date.now()}${crypto.randomInt(100, 999)}-${crypto.randomBytes(6).toString('hex')}.jpg`

// ── HTTP ─────────────────────────────────────────────────────────────────────
const tok = (type, id, extra = {}) => jwt.sign({ id: String(id), type, tv: 0, ...extra }, process.env.JWT_SECRET, { expiresIn: 1800 })
async function http(method, url, token, body) {
  const res = await fetch(BASE + url, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  let j = {}; try { j = await res.json() } catch {}
  return { s: res.status, j }
}

// ── fixtures / cleanup ───────────────────────────────────────────────────────
const COLLS = ['drivers', 'users', 'rides', 'supporttickets', 'pushnotifications', 'uploads', 'documenttypes', 'adminaudits', 'ratelimits', 'wallettransactions', 'transactions']
async function counts() {
  const db = mongoose.connection.db
  const out = {}
  for (const c of COLLS) out[c] = await db.collection(c).countDocuments()
  return out
}
let createdAdminId = null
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
  const idAlt = [...ids, ...rids.map(String), ...tids]
  if (idAlt.length) {
    const rx = idAlt.join('|')
    await RateLimit.deleteMany({ _id: { $regex: rx } }).catch(() => {})
    await AdminAudit.deleteMany({ $or: [{ path: { $regex: rx } }, { target: { $regex: rx } }] })
  }
  await Ride.deleteMany({ _id: { $in: rids } })
  await Ride.deleteMany({ riderName: TAG })
  await DocumentType.deleteMany({ key: PERMIT })
  await Driver.deleteMany({ _id: { $in: dids } })
  await User.deleteMany({ _id: { $in: uids } })
  if (createdAdminId) { await AdminAudit.deleteMany({ adminId: createdAdminId }); await Admin.deleteOne({ _id: createdAdminId }) }
}

async function upload(ownerId, priv = true) {
  const name = fname()
  await Upload.create({ name, ownerType: 'driver', ownerId: String(ownerId), private: priv, purpose: priv ? 'kyc' : 'vehicle', mime: 'image/jpeg', size: 100 })
  return priv ? `/api/files/${name}` : `/uploads/${name}`
}

const baseDriver = (n, extra = {}) => ({
  name: `Red1222 Captain ${n}`, phone: PHONE(n), status: 'approved', registrationStep: 'submitted',
  selectedVehicleTypeName: VT, vehicleType: VT, walletBalance: 5000, acceptsTaxi: true,
  subscriptionActive: true, subscriptionExpiresAt: new Date(Date.now() + 2 * DAY), subscriptionZoneId: '',
  ...extra,
})
const doc = (type, name, expiryDate, extra = {}) => ({
  name, type, number: `${type.toUpperCase()}-OLD`, fileUrl: `/api/files/old-${type}.jpg`, frontUrl: `/api/files/old-${type}.jpg`,
  status: 'verified', expiryDate, uploadedAt: new Date(Date.now() - 300 * DAY), ...extra,
})

// ── R2 ───────────────────────────────────────────────────────────────────────
async function testRenewals(admin) {
  await DocumentType.create({
    key: PERMIT, name: 'Red1222 Permit', category: 'driving', numberLabel: 'Permit number',
    needsNumber: true, needsBack: false, needsExpiry: true, required: true, isActive: true, order: 99, vehicleTypes: [VT],
  })
  const vid = new ObjectId()
  const d1 = await Driver.create(baseDriver(1, {
    documents: [
      doc('insurance', 'Vehicle Insurance', day(-10), { backUrl: '/api/files/old-ins-back.jpg' }),
      doc(PERMIT, 'Red1222 Permit', day(-5)),
      doc('pan', 'PAN Card', undefined),
    ],
    vehicles: [{
      _id: vid, vehicleTypeName: VT, model: 'Test', year: 2022, registrationNumber: 'GJ01RT1222', source: 'registration',
      documents: [{ type: 'insurance', name: 'Vehicle Insurance', frontUrl: '/api/files/old-vins.jpg', backUrl: '/api/files/old-vins-back.jpg', number: 'INS-OLD', expiry: new Date(expiryEnd(day(-10))) }],
    }],
    activeVehicleId: String(vid),
    docReminders: [`insurance:${day(-10)}:1`, `${PERMIT}:${day(-5)}:1`, 'rc:2031-01-01:15'],
  }))
  const d2 = await Driver.create(baseDriver(2, {
    documents: [doc('insurance', 'Vehicle Insurance', day(60), { backUrl: '/api/files/old-ins-back.jpg' }), doc(PERMIT, 'Red1222 Permit', day(20))],
  }))
  const d3 = await Driver.create(baseDriver(3, { status: 'pending', documents: [doc(PERMIT, 'Red1222 Permit', day(-3))] }))
  const t1 = tok('driver', d1._id), t2 = tok('driver', d2._id), t3 = tok('driver', d3._id)
  const own1 = await upload(d1._id), own1b = await upload(d1._id), own1c = await upload(d1._id), pub1 = await upload(d1._id, false)
  const own2 = await upload(d2._id)
  const URL = '/api/auth/driver/documents/renewals'

  check('renewals GET: no token → 401', (await http('GET', URL)).s === 401)
  let g = await http('GET', URL, t1)
  const ins = (g.j.docs || []).find(x => x.type === 'insurance'), per = (g.j.docs || []).find(x => x.type === PERMIT)
  check('GET (expired captain): insurance + permit, nothing else', g.s === 200 && g.j.docs.length === 2 && !!ins && !!per, S(g))
  check('GET: insurance read from the ACTIVE vehicle copy — expired, 10 days ago, needs back + number', ins && ins.state === 'expired' && ins.expiry === day(-10) && ins.daysLeft === -10 && ins.needsBack === true && ins.needsNumber === true && ins.renewal === null && ins.name === 'Vehicle Insurance', S(ins))
  check('GET: permit expired 5 days ago, no back', per && per.state === 'expired' && per.daysLeft === -5 && per.needsBack === false && per.expiry === day(-5), S(per))
  g = await http('GET', URL, t2)
  check('GET (fine captain): only the permit ending in 20 days (expiring); insurance in 60 days not listed', g.s === 200 && g.j.docs.length === 1 && g.j.docs[0].type === PERMIT && g.j.docs[0].state === 'expiring' && g.j.docs[0].daysLeft === 20, S(g))
  g = await http('GET', URL, t3)
  check('GET (registration not approved): empty', g.s === 200 && Array.isArray(g.j.docs) && g.j.docs.length === 0, S(g))

  const post = (t, b) => http('POST', URL, t, b)
  const okPermit = { type: PERMIT, frontUrl: own1, number: 'PER-NEW', expiryDate: dmy(day(365)) }
  let r = await post(t1, { ...okPermit, type: 'pan' })
  check('POST a document without expiry → 409 RENEWAL_NOT_ALLOWED', r.s === 409 && r.j.code === 'RENEWAL_NOT_ALLOWED', S(r))
  r = await post(t2, { type: 'insurance', frontUrl: own2, backUrl: own2, expiryDate: day(400) })
  check('POST a document that is fine (60 days) → 409 RENEWAL_NOT_ALLOWED', r.s === 409 && r.j.code === 'RENEWAL_NOT_ALLOWED', S(r))
  r = await post(t3, { type: PERMIT, frontUrl: own1, expiryDate: day(400) })
  check('POST by a captain not approved yet → 409 RENEWAL_NOT_ALLOWED', r.s === 409 && r.j.code === 'RENEWAL_NOT_ALLOWED', S(r))
  r = await post(t1, { ...okPermit, expiryDate: day(-1) })
  check('POST new expiry in the past → 400 BAD_EXPIRY', r.s === 400 && r.j.code === 'BAD_EXPIRY', S(r))
  r = await post(t1, { ...okPermit, expiryDate: day(0) })
  check('POST new expiry today → 400 BAD_EXPIRY', r.s === 400 && r.j.code === 'BAD_EXPIRY', S(r))
  r = await post(t1, { ...okPermit, expiryDate: '31-02-2028' })
  check('POST a date that does not exist → 400 BAD_EXPIRY', r.s === 400 && r.j.code === 'BAD_EXPIRY', S(r))
  r = await post(t2, { type: PERMIT, frontUrl: own2, expiryDate: day(10) })
  check('POST new expiry before the current one (in 20 days) → 400 BAD_EXPIRY', r.s === 400 && r.j.code === 'BAD_EXPIRY', S(r))
  r = await post(t1, { type: 'insurance', frontUrl: own1, number: 'INS-NEW', expiryDate: day(365) })
  check('POST insurance without the back photo → 400 BACK_REQUIRED', r.s === 400 && r.j.code === 'BACK_REQUIRED', S(r))
  r = await post(t1, { ...okPermit, frontUrl: own2 })
  check("POST another captain's upload → 403", r.s === 403, S(r))
  r = await post(t1, { type: 'insurance', frontUrl: own1, backUrl: own2, expiryDate: day(365) })
  check("POST another captain's upload as the back → 403", r.s === 403, S(r))
  r = await post(t1, { ...okPermit, frontUrl: '/api/files/1700000000000-aaaaaaaaaaaa.jpg' })
  check('POST a file nobody uploaded → 403', r.s === 403, S(r))
  r = await post(t1, { ...okPermit, frontUrl: pub1 })
  check('POST a public (non-KYC) upload → 400 PRIVATE_UPLOAD_REQUIRED', r.s === 400 && r.j.code === 'PRIVATE_UPLOAD_REQUIRED', S(r))
  r = await post(t1, { ...okPermit, frontUrl: undefined })
  check('POST without a photo → 400 FRONT_REQUIRED', r.s === 400 && r.j.code === 'FRONT_REQUIRED', S(r))
  let fresh = await Driver.findById(d1._id).lean()
  check('nothing stored by the refused POSTs', !fresh.docRenewals || fresh.docRenewals.length === 0, S(fresh.docRenewals))

  r = await post(t1, okPermit)
  check('POST permit (dd-MM-yyyy) → 200 pending, expiry stored as yyyy-MM-dd', r.s === 200 && r.j.success === true && r.j.renewal?.status === 'pending' && r.j.renewal?.expiryDate === day(365) && !!r.j.renewal?.uploadedAt, S(r))
  r = await post(t1, { ...okPermit, frontUrl: own1b, expiryDate: day(366) })
  check('POST permit again → 200, replaces the earlier one', r.s === 200 && r.j.renewal?.expiryDate === day(366), S(r))
  fresh = await Driver.findById(d1._id).lean()
  const perR = (fresh.docRenewals || []).filter(x => x.type === PERMIT)
  check('one permit renewal on file: the newest (front, number, expiry)', perR.length === 1 && perR[0].frontUrl === own1b && perR[0].number === 'PER-NEW' && perR[0].expiryDate === day(366) && perR[0].status === 'pending', S(fresh.docRenewals))
  check('the expired permit document is left as it is', fresh.documents.find(x => x.type === PERMIT).expiryDate === day(-5) && fresh.documents.find(x => x.type === PERMIT).frontUrl === `/api/files/old-${PERMIT}.jpg`)
  r = await post(t1, { type: 'insurance', frontUrl: own1c, backUrl: own1, number: 'INS-NEW', expiryDate: day(365) })
  check('POST insurance with both sides → 200', r.s === 200 && r.j.renewal?.status === 'pending', S(r))
  g = await http('GET', URL, t1)
  check('GET: both show "pending" with the new expiry, still expired', g.s === 200 && g.j.docs.length === 2 && g.j.docs.every(x => x.state === 'expired' && x.renewal?.status === 'pending' && x.renewal.reason === '') && g.j.docs.find(x => x.type === PERMIT).renewal.expiryDate === day(366), S(g))

  const online = t => http('POST', '/api/auth/driver/online', t, { isOnline: true, lat: 23.03, lng: 72.58 })
  let o = await online(t1)
  check('online while renewals wait → 409 DOCS_EXPIRED (both)', o.s === 409 && o.j.code === 'DOCS_EXPIRED' && (o.j.docs || []).length === 2, S(o))

  // Admin: approve the vehicle document.
  const at = admin.token
  const AURL = `/api/drivers/${d1._id}/documents/renewals`
  check('admin route: a driver token is refused', (await http('POST', AURL, t1, { type: 'insurance', action: 'approve' })).s === 401)
  check('admin route: bad action → 400', (await http('POST', AURL, at, { type: 'insurance', action: 'maybe' })).s === 400)
  r = await http('POST', AURL, at, { type: 'insurance', action: 'approve' })
  check('approve insurance → 200, permit still expired', r.s === 200 && r.j.success && r.j.name === 'Vehicle Insurance' && (r.j.docsExpired || []).map(x => x.type).join() === PERMIT, S(r))
  fresh = await Driver.findById(d1._id).lean()
  const vcopy = fresh.vehicles[0].documents.find(x => x.type === 'insurance')
  check('approve: active vehicle copy is the renewed one (front, back, number, expiry = end of that IST day)', vcopy.frontUrl === own1c && vcopy.backUrl === own1 && vcopy.number === 'INS-NEW' && new Date(vcopy.expiry).getTime() === expiryEnd(day(365)), S(vcopy))
  const rins = fresh.documents.find(x => x.type === 'insurance')
  check('approve: registration insurance (sign-up vehicle) renewed + verified', rins.frontUrl === own1c && rins.fileUrl === own1c && rins.backUrl === own1 && rins.expiryDate === day(365) && rins.status === 'verified' && !!rins.verifiedAt && rins.number === 'INS-NEW', S(rins))
  check('approve: insurance renewal removed, permit renewal kept', !(fresh.docRenewals || []).some(x => x.type === 'insurance') && (fresh.docRenewals || []).some(x => x.type === PERMIT))
  check('approve: insurance reminders restart, others kept', !(fresh.docReminders || []).some(k => k.startsWith('insurance:')) && fresh.docReminders.includes(`${PERMIT}:${day(-5)}:1`) && fresh.docReminders.includes('rc:2031-01-01:15'), S(fresh.docReminders))
  check('approve: docsExpired redone at once (permit only)', (fresh.docsExpired || []).map(x => x.type).join() === PERMIT, S(fresh.docsExpired))
  const pn = await PushNotification.findOne({ targetUserId: String(d1._id), source: 'doc_expiry' }).sort({ createdAt: -1 }).lean()
  check('approve: in-app notification to the captain', !!pn && /renewal is approved/.test(pn.message), S(pn))
  const feed = await http('GET', '/api/auth/driver/notifications', t1)
  const frow = (feed.j?.notifications || []).find(x => x.id === String(pn?._id))
  check("captain feed: the renewal row carries source 'doc_expiry' (the app opens Documents)", feed.s === 200 && !!frow && frow.source === 'doc_expiry', S(frow || feed))
  o = await online(t1)
  check('online after one approval → still 409 DOCS_EXPIRED, permit only', o.s === 409 && o.j.code === 'DOCS_EXPIRED' && (o.j.docs || []).map(x => x.type).join() === PERMIT, S(o))

  r = await http('POST', AURL, at, { type: PERMIT, action: 'approve' })
  check('approve permit → 200, nothing expired', r.s === 200 && (r.j.docsExpired || []).length === 0, S(r))
  fresh = await Driver.findById(d1._id).lean()
  const rper = fresh.documents.find(x => x.type === PERMIT)
  check('approve: permit document renewed (no vehicle copy → registration copy)', rper.frontUrl === own1b && rper.number === 'PER-NEW' && rper.expiryDate === day(366) && rper.status === 'verified' && rper.backUrl === '', S(rper))
  check('approve: docsExpired unset, renewals empty, only the rc reminder left', fresh.docsExpired === undefined && (fresh.docRenewals || []).length === 0 && S(fresh.docReminders) === S(['rc:2031-01-01:15']), S({ e: fresh.docsExpired, r: fresh.docRenewals, k: fresh.docReminders }))
  o = await online(t1)
  check('online after both approvals → 200 (no DOCS_EXPIRED)', o.s === 200 && o.j.isOnline === true, S(o))
  await http('POST', '/api/auth/driver/online', t1, { isOnline: false })
  r = await http('POST', AURL, at, { type: PERMIT, action: 'approve' })
  check('approve again → 404 NO_RENEWAL', r.s === 404 && r.j.code === 'NO_RENEWAL', S(r))
  g = await http('GET', URL, t1)
  check('GET after renewal: empty (a year left)', g.s === 200 && g.j.docs.length === 0, S(g))

  // Reject on captain 2.
  r = await post(t2, { type: PERMIT, frontUrl: own2, expiryDate: day(400) })
  check('captain 2: POST permit renewal (expiring) → 200', r.s === 200, S(r))
  const A2 = `/api/drivers/${d2._id}/documents/renewals`
  r = await http('POST', A2, at, { type: PERMIT, action: 'reject', reason: 'Photo is blurred' })
  check('reject → 200', r.s === 200 && r.j.action === 'reject', S(r))
  g = await http('GET', URL, t2)
  const rj = (g.j.docs || []).find(x => x.type === PERMIT)
  check('GET after reject: renewal rejected with the reason, document unchanged', rj && rj.renewal?.status === 'rejected' && rj.renewal.reason === 'Photo is blurred' && rj.expiry === day(20), S(g))
  const pn2 = await PushNotification.findOne({ targetUserId: String(d2._id), source: 'doc_expiry' }).lean()
  check('reject: the captain is told the reason', !!pn2 && /not accepted: Photo is blurred\. Upload it again\./.test(pn2.message), S(pn2))
  r = await http('POST', A2, at, { type: PERMIT, action: 'reject', reason: 'again' })
  check('reject again → 409 RENEWAL_NOT_PENDING', r.s === 409 && r.j.code === 'RENEWAL_NOT_PENDING', S(r))
  r = await http('POST', A2, at, { type: PERMIT, action: 'approve' })
  const keptRej = await Driver.findById(d2._id).lean()
  check('approve a rejected renewal (direct API) → 409 RENEWAL_NOT_PENDING, document unchanged', r.s === 409 && r.j.code === 'RENEWAL_NOT_PENDING'
    && (keptRej.docRenewals || []).some(x => x.type === PERMIT && x.status === 'rejected'), S(r))
  const audit = await AdminAudit.findOne({ action: 'driver.document_renewal', target: `driver:${d2._id}` }).lean()
  check("audit row 'driver.document_renewal'", !!audit && /Rejected Red1222 Permit renewal/.test(audit.summary || ''), S(audit))
  let rv = await http('GET', '/api/review?tab=renewals&limit=200', at)
  check('Needs review: a rejected renewal is not listed', rv.s === 200 && !(rv.j.rows || []).some(x => x.driverId === String(d2._id)), S(rv.j.rows))
  r = await post(t2, { type: PERMIT, frontUrl: own2, expiryDate: day(401) })
  check('captain 2 sends it again → 200 pending', r.s === 200 && r.j.renewal?.status === 'pending', S(r))
  rv = await http('GET', '/api/review?tab=renewals&limit=200', at)
  const row = (rv.j.rows || []).find(x => x.driverId === String(d2._id))
  check('Needs review → Document renewals lists it (captain, document, sent at)', rv.s === 200 && !!row && row.type === PERMIT && row.name === 'Red1222 Permit' && row.driverPhone === PHONE(2) && !!row.uploadedAt && rv.j.counts.renewals >= 1, S(rv.j))
  const al = await http('GET', '/api/admin/alerts', at)
  check('admin alerts: renewals counted in Needs review + listed in the bell', al.s === 200 && al.j.counts.docRenewals >= 1 && al.j.counts.needsReview >= al.j.counts.docRenewals && (al.j.items || []).some(x => x.kind === 'doc_renewal' && x.href === `/drivers/${d2._id}`), S(al.j.counts))
  const pr = await http('GET', '/api/auth/driver/profile', t2)
  check("driver profile: the captain's own renewal is there (own data only)", pr.s === 200 && (pr.j.driver?.docRenewals || []).length === 1, S(pr.j.driver?.docRenewals))
}

// ── R3 ───────────────────────────────────────────────────────────────────────
async function testTickets(admin) {
  const u = await User.create({ name: 'Red1222 Rider', phone: PHONE(51) })
  const d = await Driver.create(baseDriver(52, { documents: [] }))
  const ut = tok('user', u._id), dt = tok('driver', d._id), at = admin.token
  const ride = await Ride.create({
    riderId: u._id, riderName: 'Red1222 Rider', driverId: d._id, driverName: 'Red1222 Captain 52', status: 'ongoing', service: 'taxi',
    pickupLat: 23.03, pickupLng: 72.58, dropLat: 23.05, dropLng: 72.6, pickupAddress: 'A', dropAddress: 'B', fare: 100, paymentMode: 'cash',
  })
  // A chat report by the driver opens a staff ticket naming the rider.
  const cr = await http('POST', `/api/rides/${ride._id}/report-issue`, dt, { kind: 'chat_report', note: 'Rider was abusive' })
  check('driver chat report → 200', cr.s === 200 && cr.j.reported === true, S(cr))
  const staff = await SupportTicket.findOne({ rideId: ride._id, category: 'ride_review' }).lean()
  check('staff ticket opened: names the rider (userId, role user), staffOnly, system note', !!staff && String(staff.userId) === String(u._id) && staff.role === 'user' && staff.staffOnly === true && staff.messages[0].sender === 'system', S(staff))
  // A staff ticket from before the flag (prod data): category only.
  const old = await SupportTicket.create({ userId: u._id, role: 'user', userName: 'Red1222 Rider', subject: 'RideCheck: the driver asked for help', category: 'ride_review', rideId: ride._id, priority: 'high', messages: [{ sender: 'system', message: 'RideCheck: the driver asked for help. Call them now.' }] })
  // The rider's own ticket (+ a system note on it) and a lost-item report.
  const own = await http('POST', '/api/user/support/tickets', ut, { subject: 'Red1222 overcharged', message: 'I was charged twice', category: 'payment' })
  check('rider opens a ticket → 201', own.s === 201 && !!own.j.ticket?.id, S(own))
  const ownId = own.j.ticket?.id
  await SupportTicket.updateOne({ _id: ownId }, { $push: { messages: { sender: 'system', message: 'INTERNAL: rider flagged twice before', sentAt: new Date() } } })
  const lost = await SupportTicket.create({ userId: u._id, driverId: d._id, role: 'user', userName: 'Red1222 Rider', subject: 'Lost item', category: 'lost_item', rideId: ride._id, messages: [{ sender: 'user', message: 'My bag' }], lostItem: { description: 'My bag', reportedAt: new Date() } })

  const list = await http('GET', '/api/user/support/tickets', ut)
  const ids = (list.j.tickets || []).map(t => t.id)
  check('rider list: own ticket + lost-item report', list.s === 200 && ids.includes(String(ownId)) && ids.includes(String(lost._id)), S(ids))
  check('rider list: never the staff tickets (flagged or old)', !ids.includes(String(staff._id)) && !ids.includes(String(old._id)) && !(list.j.tickets || []).some(t => t.category === 'ride_review'), S(list.j.tickets?.map(t => t.category)))
  check('rider list: no system note anywhere', !JSON.stringify(list.j).includes('INTERNAL:') && !(list.j.tickets || []).some(t => (t.messages || []).some(m => m.sender === 'system')))
  for (const [name, t] of [['flagged', staff], ['old', old]]) {
    const g = await http('GET', `/api/user/support/tickets/${t._id}`, ut)
    check(`rider detail of the ${name} staff ticket → 404`, g.s === 404, S(g))
    const p = await http('POST', `/api/user/support/tickets/${t._id}`, ut, { message: 'hello?' })
    check(`rider reply into the ${name} staff ticket → 404`, p.s === 404, S(p))
  }
  const od = await http('GET', `/api/user/support/tickets/${ownId}`, ut)
  check("rider detail of own ticket: their message, not the system's note", od.s === 200 && od.j.ticket.messages.length === 1 && od.j.ticket.messages[0].sender === 'user' && !JSON.stringify(od.j).includes('INTERNAL:'), S(od))
  const after = await SupportTicket.findById(old._id).lean()
  check('the staff ticket got no rider message', after.messages.length === 1)

  // Driver side: own ticket (+ system note), and a staff ticket naming the driver.
  const dto = await http('POST', '/api/auth/driver/support/tickets', dt, { subject: 'Red1222 app issue', message: 'App froze' })
  const dOwnId = String(dto.j.ticket?._id || '')
  check('driver opens a ticket → 200', dto.s === 200 && !!dOwnId, S(dto))
  await SupportTicket.updateOne({ _id: dOwnId }, { $push: { messages: { sender: 'system', message: 'INTERNAL: driver note', sentAt: new Date() } } })
  const dStaff = await SupportTicket.create({ driverId: d._id, role: 'driver', staffOnly: true, userName: 'Red1222 Captain 52', subject: 'Driver cancelled a trip in progress', category: 'ride_review', rideId: ride._id, messages: [{ sender: 'system', message: 'INTERNAL: check this driver' }] })
  const dl = await http('GET', '/api/auth/driver/support/tickets', dt)
  const dids = (dl.j.tickets || []).map(t => String(t._id))
  check('driver list: own ticket only — no staff ticket, no rider lost-item report', dl.s === 200 && dids.includes(dOwnId) && !dids.includes(String(dStaff._id)) && !dids.includes(String(staff._id)) && !dids.includes(String(lost._id)), S(dids))
  check('driver list: no system note', !JSON.stringify(dl.j).includes('INTERNAL:'), S(dl.j))
  const dd = await http('GET', `/api/auth/driver/support/tickets/${dOwnId}`, dt)
  check("driver detail of own ticket: no system note", dd.s === 200 && dd.j.ticket.messages.length === 1 && !JSON.stringify(dd.j).includes('INTERNAL:'), S(dd))
  const ds = await http('GET', `/api/auth/driver/support/tickets/${dStaff._id}`, dt)
  check('driver detail of a staff ticket → 404', ds.s === 404, S(ds))
  const dr = await http('POST', `/api/auth/driver/support/tickets/${dStaff._id}`, dt, { message: 'hi' })
  check('driver reply into a staff ticket → 404', dr.s === 404, S(dr))
  const drOwn = await http('POST', `/api/auth/driver/support/tickets/${dOwnId}`, dt, { message: 'still frozen' })
  check('driver reply to own ticket → 200, answer has no system note', drOwn.s === 200 && !JSON.stringify(drOwn.j).includes('INTERNAL:'), S(drOwn))

  // Admin sees everything, as before.
  const ad = await http('GET', `/api/support/tickets?q=${TAG}&limit=100`, at)
  const aids = (ad.j.tickets || []).map(t => String(t._id))
  check('admin list: staff tickets (flagged + old), rider and driver tickets all there', ad.s === 200 && [staff._id, old._id, ownId, lost._id, dOwnId, dStaff._id].every(x => aids.includes(String(x))), S(aids))
  const adu = await http('GET', `/api/support/tickets?q=${TAG}&role=user&category=ride_review&limit=100`, at)
  const auids = (adu.j.tickets || []).map(t => String(t._id))
  check("admin filter role=user + Ride review: still lists the rider's staff tickets", adu.s === 200 && auids.includes(String(staff._id)) && auids.includes(String(old._id)), S(auids))
  const adg = await http('GET', `/api/support/tickets/${staff._id}`, at)
  check('admin ticket detail: the system note is shown', adg.s === 200 && adg.j.messages?.[0]?.sender === 'system', S(adg))
  const rep = await http('PUT', `/api/support/tickets/${staff._id}`, at, { message: 'Called the rider, all fine' })
  check('admin reply on a staff ticket → 200', rep.s === 200, S(rep))
  check('… and nothing is sent to the rider', !(await PushNotification.exists({ ticketId: String(staff._id) })))
  const rep2 = await http('PUT', `/api/support/tickets/${ownId}`, at, { message: 'Refunded' })
  check("admin reply on the rider's own ticket still reaches them", rep2.s === 200 && !!(await PushNotification.exists({ ticketId: String(ownId), targetUserId: String(u._id), source: 'support_reply' })))
  // A reply on a staff ticket sent to the rider before this fix (prod data) is
  // not shown in their feed any more; their own ticket's reply still is.
  await PushNotification.create({ title: 'Support replied to your ticket', message: 'INTERNAL: rider is a repeat abuser', target: 'specific', targetUserId: String(u._id), source: 'support_reply', ticketId: String(old._id), status: 'sent', sentAt: new Date() })
  const feed = await http('GET', '/api/auth/user/notifications', ut)
  check("rider feed: an old staff-ticket reply is hidden, their own ticket's reply is there", feed.s === 200 && !JSON.stringify(feed.j).includes('INTERNAL:') && (feed.j.notifications || []).some(n => /Refunded/.test(n.body)), S(feed.j))
}

// ── R9 ───────────────────────────────────────────────────────────────────────
async function testFinance(admin) {
  const now = Date.now()
  const r = (f) => ({ riderName: TAG, status: 'cancelled', isDemo: false, zoneId: ZONE, service: 'taxi', paymentMode: 'cash', cancelledBy: 'rider', cancellationFee: 0, cancellationFeeWallet: 0, cancellationDriverCredit: 0, prepaidAmount: 0, cancelledFromStatus: 'accepted', createdAt: new Date(now - 4 * DAY), updatedAt: new Date(now), ...f })
  await Ride.collection.insertMany([
    r({ cancellationFee: 100, prepaidAmount: 500, service: 'outstation', cancellationDriverCredit: 80, cancelledAt: new Date(now - 30_000) }),   // A prepaid part
    r({ cancellationFeeWallet: 50, cancellationDriverCredit: 40, cancelledAt: new Date(now) }),                                               // B wallet fee
    r({ cancellationFeeWallet: 30, cancellationDriverCredit: 25, cancelledAt: new Date(now - 3 * DAY) }),                                     // C cancelled 3 days ago, touched today
    r({ cancellationFee: 20, prepaidAmount: 20, cancelledFromStatus: 'arrived' }),                                                             // D old ride (no cancelledAt), touched today
    r({ cancellationFeeWallet: 70, updatedAt: new Date(now - 3 * DAY) }),                                                                     // E old ride, 3 days ago
    r({ cancellationFeeWallet: 15, cancelledAt: new Date(now) }),                                                                              // F wallet fee, nothing to the driver
    r({ cancellationFee: 10, prepaidAmount: 100, cancelledFromStatus: 'ongoing', cancelledAt: new Date(now) }),                               // G mid-trip: nothing kept
    r({ cancellationFeeWallet: 999, cancellationDriverCredit: 999, isDemo: true, cancelledAt: new Date(now) }),                               // H demo: never counted
  ])
  const today = day(0)
  const t = await http('GET', `/api/finance/reports?zoneId=${ZONE}&dateFrom=${today}&dateTo=${today}`, admin.token)
  const exp = { cancellationFeesPrepaid: 120, cancellationFeesWallet: 65, cancellationFeesCollected: 185, cancellationFeesToDrivers: 120, cancellationFeesCharged: 195, platformNet: 65 }
  check('finance today: prepaid 120 + wallet 65 = 185 collected; drivers 120; net 65 (cancelledAt, else updatedAt)',
    t.s === 200 && Object.entries(exp).every(([k, v]) => t.j[k] === v), S(Object.fromEntries(Object.keys(exp).map(k => [k, t.j[k]]))))
  const all = await http('GET', `/api/finance/reports?zoneId=${ZONE}`, admin.token)
  const expAll = { cancellationFeesPrepaid: 120, cancellationFeesWallet: 165, cancellationFeesCollected: 285, cancellationFeesToDrivers: 145, platformNet: 140 }
  check('finance all time: wallet 165, collected 285, drivers 145, net 140',
    all.s === 200 && Object.entries(expAll).every(([k, v]) => all.j[k] === v), S(Object.fromEntries(Object.keys(expAll).map(k => [k, all.j[k]]))))
  const sum = await http('GET', '/api/finance/summary', admin.token)
  check('finance summary still answers, with the drivers\' share', sum.s === 200 && typeof sum.j.cancellationFeesToDrivers === 'number' && typeof sum.j.platformNet === 'number', S(sum.j))
}

// The admin pages touched by this round still build and render.
async function testPages(admin) {
  for (const p of ['/review', '/support/tickets', '/finance/reports', `/drivers/${new ObjectId()}`]) {
    const res = await fetch(BASE + p, { headers: { cookie: `admin_token=${admin.token}` }, redirect: 'manual' })
    check(`admin page ${p.replace(/[a-f0-9]{24}$/, '[id]')} renders (200)`, res.status === 200, `status ${res.status}`)
  }
}

async function testCancelledAt() {
  const now = Date.now()
  const d = await Driver.create(baseDriver(61, { documents: [] }))
  const c = f => ({ riderName: TAG, driverId: d._id, status: 'cancelled', cancelledBy: 'driver', service: 'taxi', createdAt: new Date(now - 5 * DAY), updatedAt: new Date(now), ...f })
  await Ride.collection.insertMany([
    c({ cancelledAt: new Date(istMidnight(0, now).getTime() - 2 * 3600e3) }),  // cancelled yesterday (IST), touched today
    c({ cancelledAt: new Date(now - MIN) }),                                    // today
    c({}),                                                                      // old ride, no cancelledAt, touched today
    c({ updatedAt: new Date(now - 2 * DAY) }),                                  // old ride, 2 days ago
    c({ cancelledBy: 'rider', cancelledAt: new Date(now - MIN) }),              // the rider's cancel
  ])
  const n = await driverCancelsToday(d._id, now)
  check('cancel limit: cancelledAt yesterday + updatedAt today is NOT today; old rides fall back to updatedAt → 2', n === 2, `got ${n}`)

  // Every cancel path stamps cancelledAt.
  const u = await User.create({ name: 'Red1222 Rider 2', phone: PHONE(62) })
  const ut = tok('user', u._id)
  const base = { riderId: u._id, riderName: 'Red1222 Rider 2', service: 'taxi', vehicleType: VT, paymentMode: 'cash', status: 'pending', pickupLat: 23.03, pickupLng: 72.58, dropLat: 23.05, dropLng: 72.6, fare: 100, totalFare: 100 }
  const p1 = await Ride.collection.insertOne({ ...base, createdAt: new Date(now - 30_000), updatedAt: new Date(now - 30_000) })
  const cx = await http('POST', `/api/rides/${p1.insertedId}/cancel`, ut, { reason: 'changed plans' })
  const r1 = await Ride.findById(p1.insertedId).lean()
  check('rider cancel (lib/refunds cancelRide) stamps cancelledAt', cx.s === 200 && r1.status === 'cancelled' && r1.cancelledAt && Math.abs(new Date(r1.cancelledAt).getTime() - Date.now()) < 5 * MIN, S({ s: cx.s, j: cx.j, at: r1.cancelledAt }))
  const p2 = await Ride.collection.insertOne({ ...base, createdAt: new Date(now - 15 * MIN), updatedAt: new Date(now - 15 * MIN) })
  const gx = await http('GET', `/api/rides/${p2.insertedId}`, ut)
  const r2 = await Ride.findById(p2.insertedId).lean()
  check('"No driver found" close (lib/dispatch expireIfNoDriver) stamps cancelledAt', gx.s === 200 && r2.status === 'cancelled' && r2.cancelledBy === 'system' && r2.cancelledAt && Math.abs(new Date(r2.cancelledAt).getTime() - Date.now()) < 5 * MIN, S({ s: gx.s, st: r2.status, at: r2.cancelledAt }))
}

;(async () => {
  let before = null
  try {
    // The server must be up (and local).
    const ping = await fetch(BASE + '/api/auth/driver/documents/renewals').catch(() => null)
    if (!ping) { console.log(`FAIL  no dev server at ${BASE} (npx next dev -p 3200)`); process.exit(1) }
    await connectDB()
    await cleanup()
    before = await counts()
    let a = await Admin.findOne({}).select('email tokenVersion role').lean()
    if (!a) {
      a = (await Admin.create({ email: 'red1222-test@local.invalid', password: crypto.randomBytes(16).toString('hex'), name: 'Red1222 test', role: 'admin' })).toObject()
      createdAdminId = a._id
      before = await counts()
    }
    const admin = { token: jwt.sign({ id: String(a._id), email: a.email, role: a.role || 'admin', type: 'admin', tv: Number(a.tokenVersion || 0) }, process.env.JWT_SECRET, { expiresIn: 1800 }) }
    try {
      await testRenewals(admin)
      await testTickets(admin)
      await testFinance(admin)
      await testCancelledAt()
      await testPages(admin)
    } finally {
      await cleanup()
    }
    const after = await counts()
    if (createdAdminId) { after.admins = 'removed' }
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
