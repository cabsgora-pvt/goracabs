// LOCAL ONLY — admin approval of vehicles captains add in the app (2026-12-23,
// lib/vehicle-review):
//   add      POST /api/auth/driver/vehicles stores the captain's vehicle as
//            reviewStatus 'pending' (+ message); a shared car follows the owner's
//   list     GET: every vehicle carries reviewStatus (pending/approved/rejected,
//            missing = approved), reviewNote (string|null), reviewedAt (ISO|null)
//   activate 409 VEHICLE_NOT_APPROVED {reviewStatus} for pending / rejected;
//            flat dispatch fields untouched; an old vehicle with no field works
//   online   refused (same code) if the active vehicle is not approved;
//            restoreAutoOffline too
//   resubmit PUT /api/auth/driver/vehicles/[id] → pending again, note cleared;
//            409 VEHICLE_ALREADY_APPROVED / NOT_OWNER
//   review   POST /api/drivers/[id]/vehicles/[vid]/review approve / reject
//            (note 3–300 required), 409 NOT_PENDING on repeats, audited, the
//            captain's feed row in their language; approving never activates
//   delete   the active vehicle is not deleted while every other one waits
//   admin    driver page GET (vehicles + documents), drivers list filter +
//            count, Vehicles to review list, alerts count + bell item
//   zone     zone admin GET + review, scoped to their zones (in-process,
//            franchise mode stubbed in this process only)
//
// Talks to the LOCAL dev server (`npx next dev -p 3200`, BASE below) and the
// LOCAL Mongo of .env.local. Refuses a non-local Mongo or server. No SMS, no
// FCM (FCM env removed; no FCM token on any account). Throwaway rows: drivers
// with phones 90122500xx, vehicle types / document type named Vr1223*, an
// admin and a zone admin with vr1223 e-mails, their pushes, uploads, audit
// rows, zone activity and rate-limit buckets; removed at the start and the end,
// collection counts compared before / after.
//
//   node scripts/test-vehicle-review.js
//   SECTIONS=core,shared node scripts/test-vehicle-review.js   only some sections
//   MUTATE=1 node scripts/test-vehicle-review.js   break each fix once (the dev
//                                                  server reloads it), check a test fails, restore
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
for (const k of ['FCM_PROJECT_ID', 'FCM_CLIENT_EMAIL', 'FCM_PRIVATE_KEY']) delete process.env[k]

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  // [name, file, from, to, section]
  ['add does not store pending', 'app/api/auth/driver/vehicles/route.ts', "...(sharedFrom ? { sharedFrom } : { reviewStatus: 'pending', reviewSubmittedAt: now }),", '...(sharedFrom ? { sharedFrom } : {}),', 'core'],
  ['list: missing review not defaulted to approved', 'lib/driver-vehicles.ts', "status: s === 'pending' || s === 'rejected' ? s : 'approved',", 'status: s,', 'core'],
  ['activate ignores the review', 'lib/driver-vehicles.ts', '    const no = notApprovedRefusal(ownReview(v))\n    if (no) return { ok: false, status: 409, ...no }\n  }', '  }', 'core'],
  ['online gate ignores the review', 'lib/driver-vehicles.ts', '  if (active && !active.sharedFrom) {\n    const no = notApprovedRefusal(ownReview(active))\n    if (no) return no\n  }\n', '', 'online'],
  ['review not atomic on pending', 'lib/vehicle-review.ts', "vehicles: { $elemMatch: { _id: vid, reviewStatus: 'pending' } } },", 'vehicles: { $elemMatch: { _id: vid } } },', 'core'],
  ['reject without a reason', 'lib/vehicle-review.ts', "if (action === 'reject' && (note.length < REVIEW_NOTE_MIN", "if (false && (note.length < REVIEW_NOTE_MIN", 'core'],
  ['push not in the captain\'s language', 'lib/vehicle-review.ts', 'const lang = cleanDriverLang(driver.appLanguage)', 'const lang = null', 'core'],
  ['approve leaves the reject note', 'lib/vehicle-review.ts', ", $unset: { 'vehicles.$.reviewNote': 1 } }", ' }', 'core'],
  ['re-submit keeps the reject note', 'app/api/auth/driver/vehicles/[id]/route.ts', "        $unset: { 'vehicles.$.reviewNote': 1 },\n", '', 'core'],
  ['re-submit leaves it rejected', 'app/api/auth/driver/vehicles/[id]/route.ts', "'vehicles.$.reviewStatus': 'pending', 'vehicles.$.reviewSubmittedAt'", "'vehicles.$.reviewSubmittedAt'", 'core'],
  ['shared copy does not follow the owner (list)', 'lib/driver-vehicles.ts', 'return ownReview(ov || v)', 'return ownReview(v)', 'shared'],
  ['shared copy activates before the owner\'s approval', 'lib/driver-vehicles.ts', '    const no = notApprovedRefusal(ownReview(src.ov), true)\n    if (no) return { ok: false, status: 409, ...no }\n  } else {', '  } else {', 'shared'],
  ['successor may be a pending vehicle', 'lib/driver-vehicles.ts', '    if (!(await usableVehicle(v, driverId))) continue\n', '', 'delete'],
  ['alerts without the vehicle count', 'app/api/admin/alerts/route.ts', 'vehiclesToReview: vehicleCount, ', '', 'admin'],
  ['drivers list filter missing', 'app/api/drivers/route.ts', "if (filter === 'vehicles_review') query['vehicles.reviewStatus'] = PENDING_VEHICLES_QUERY['vehicles.reviewStatus']", '', 'admin'],
  ['zone review not scoped to the zone', 'app/api/zone-admin/drivers/[id]/vehicles/[vid]/review/route.ts', 'chk.note, by, { zoneId: { $in: g.zoneIds } })', 'chk.note, by, {})', 'zone'],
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
const PushNotification = req('models/PushNotification.ts').default
const Upload = req('models/Upload.ts').default
const DocumentType = req('models/DocumentType.ts').default
const VehicleType = req('models/VehicleType.ts').default
const AdminAudit = req('models/AdminAudit.ts').default
const Admin = req('models/Admin.ts').default
const RateLimit = req('models/RateLimit.ts').default
const ZoneAdmin = req('models/ZoneAdmin.ts').default
const ZoneAdminActivity = req('models/ZoneAdminActivity.ts').default

let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 600) } catch { return String(o) } }
const { ObjectId } = mongoose.Types
const DAY = 86_400_000, MIN = 60_000
const PHONE = n => `90122500${String(n).padStart(2, '0')}`
const PHONE_RE = /^90122500\d\d$/
const TAG_RE = /^Vr1223/
const VT_CAB = 'Vr1223 Cab', VT_PRIME = 'Vr1223 Prime Sedan'
const DOCKEY = 'vr1223_rc'
const ADMIN_EMAIL = 'vr1223-test@local.invalid'
const ZA_EMAIL = 'vr1223-zone@local.invalid'
const ADMIN_PWD = crypto.randomBytes(12).toString('hex')
const rnd = () => crypto.randomInt(1, 254)
const IP = `10.${rnd()}.${rnd()}.${rnd()}`
const RUNID = crypto.randomInt(1000, 9999)
const plate = n => `VR${RUNID}Q${n}`
const Z = { main: String(new ObjectId()), zone: String(new ObjectId()) }
const RUN = (process.env.SECTIONS || '').split(',').filter(Boolean)
const on = s => !RUN.length || RUN.includes(s)
const SENT = 'Sent to Gora for approval. You can use this vehicle once its documents are approved.'
const PENDING_ERR = 'This vehicle is waiting for Gora to check its documents. You can use it once it is approved.'
const istDay = off => new Date(Date.now() + 330 * MIN + off * DAY).toISOString().slice(0, 10)
const dmy = s => s.split('-').reverse().join('-')

// ── HTTP ─────────────────────────────────────────────────────────────────────
const tok = (id, type = 'driver') => jwt.sign({ id: String(id), type, tv: 0 }, process.env.JWT_SECRET, { expiresIn: 1800 })
async function http(method, url, token, body) {
  const res = await fetch(BASE + url, {
    method,
    headers: { 'content-type': 'application/json', 'x-forwarded-for': IP, ...(token ? { authorization: `Bearer ${token}` } : {}) },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  let j = {}; try { j = await res.json() } catch {}
  return { s: res.status, j }
}
let adminDoc = null
const adminTok = () => jwt.sign({ id: String(adminDoc._id), email: adminDoc.email, role: 'admin', type: 'admin', tv: 0, n: crypto.randomBytes(4).toString('hex') }, process.env.JWT_SECRET, { expiresIn: 1800 })

// ── fixtures / cleanup ───────────────────────────────────────────────────────
const COLLS = ['drivers', 'pushnotifications', 'uploads', 'documenttypes', 'vehicletypes', 'adminaudits', 'admins', 'ratelimits', 'zoneadmins', 'zoneadminactivities']
async function counts() {
  const db = mongoose.connection.db
  const out = {}
  for (const c of COLLS) out[c] = await db.collection(c).countDocuments()
  return out
}
async function cleanup() {
  const drivers = await Driver.find({ phone: PHONE_RE }).select('_id').lean()
  const ids = drivers.map(d => String(d._id))
  await PushNotification.deleteMany({ targetUserId: { $in: ids } })
  await Upload.deleteMany({ ownerId: { $in: ids } })
  const zas = await ZoneAdmin.find({ email: ZA_EMAIL }).select('_id').lean()
  if (zas.length) {
    await ZoneAdminActivity.deleteMany({ zoneAdminId: { $in: zas.map(z => z._id) } }).catch(() => {})
    await ZoneAdmin.deleteMany({ _id: { $in: zas.map(z => z._id) } })
  }
  const rx = [...ids, IP.replace(/\./g, '\\.')].join('|')
  if (rx) {
    await RateLimit.deleteMany({ _id: { $regex: rx } }).catch(() => {})
    await AdminAudit.deleteMany({ $or: [{ path: { $regex: rx } }, { target: { $regex: rx } }] })
  }
  await Driver.deleteMany({ phone: PHONE_RE })
  await DocumentType.deleteMany({ key: DOCKEY })
  await VehicleType.deleteMany({ name: TAG_RE })
  const admins = await Admin.find({ email: ADMIN_EMAIL }).select('_id').lean()
  if (admins.length) {
    await AdminAudit.deleteMany({ adminId: { $in: admins.map(a => a._id) } })
    await RateLimit.deleteMany({ _id: { $regex: admins.map(a => String(a._id)).join('|') } }).catch(() => {})
    await Admin.deleteMany({ _id: { $in: admins.map(a => a._id) } })
  }
}

let CAB = null, PRIME = null
const baseDriver = (n, extra = {}) => ({
  name: `Vr1223 Captain ${n}`, phone: PHONE(n), status: 'approved', registrationStep: 'submitted',
  selectedVehicleTypeId: String(CAB._id), selectedVehicleTypeName: VT_CAB, vehicleType: VT_CAB,
  vehicleRegistrationNumber: plate(`R${n}`), vehicleNumber: plate(`R${n}`), vehicleModel: 'Vr1223 Dzire', vehicleYear: new Date().getFullYear() - 2,
  walletBalance: 5000, acceptsTaxi: true, rating: 5, tokenVersion: 0,
  subscriptionActive: true, subscriptionExpiresAt: new Date(Date.now() + 2 * DAY), subscriptionZoneId: '',
  zoneId: Z.main, isOnline: false,
  ...extra,
})
const newDriver = (n, extra = {}) => Driver.create(baseDriver(n, extra))
const uploadName = () => `${Date.now()}${crypto.randomInt(100, 999)}-${crypto.randomBytes(6).toString('hex')}.jpg`
async function ownUpload(owner) {
  const name = uploadName()
  await Upload.create({ name, ownerType: 'driver', ownerId: String(owner._id), mime: 'image/jpeg' })
  return `/api/files/${name}`
}
let REQUIRED = []
/** The documents this captain's vehicle of type VT_PRIME needs, as the app sends them. */
async function docsFor(d, tag = 'A') {
  const out = []
  for (const t of REQUIRED) {
    out.push({
      type: t.key, frontUrl: await ownUpload(d), ...(t.needsBack ? { backUrl: await ownUpload(d) } : {}),
      ...(t.needsNumber !== false ? { number: `VR${tag}${t.key.slice(0, 6).toUpperCase()}` } : {}),
      ...(t.needsExpiry ? { expiry: dmy(istDay(400)) } : {}),
    })
  }
  return out
}
const row = id => Driver.findById(id).lean()
const vOf = (d, p) => (d?.vehicles || []).find(v => v.registrationNumber === p)
const addBody = (p, documents, typeId) => ({ vehicleTypeId: String(typeId || PRIME._id), model: 'Vr1223 Ciaz', year: new Date().getFullYear() - 1, registrationNumber: p, documents })
const latestPush = async (id, since) => PushNotification.findOne({ targetUserId: String(id), createdAt: { $gte: since } }).sort({ createdAt: -1 }).lean()

// ── core: add → list → activate refused → re-submit → reject → approve ───────
async function testCore() {
  const d1 = await newDriver(1, { appLanguage: 'hi' })
  const t1 = tok(d1._id)
  const P = plate('A1')
  // Precondition: GET moves the registration vehicle into the list (approved).
  let r = await http('GET', '/api/auth/driver/vehicles', t1)
  check('setup: GET lists the registration vehicle', r.s === 200 && r.j.vehicles?.length === 1, S(r))
  const regId = r.j.vehicles?.[0]?.id

  // add without documents (when the type needs some) → DOCS_REQUIRED, nothing stored
  if (REQUIRED.length) {
    r = await http('POST', '/api/auth/driver/vehicles', t1, addBody(P, []))
    check('add without the documents → 400 DOCS_REQUIRED', r.s === 400 && r.j.code === 'DOCS_REQUIRED', S(r))
  }
  const docs1 = await docsFor(d1, 'A')
  r = await http('POST', '/api/auth/driver/vehicles', t1, addBody(P, docs1))
  const added = r.j.vehicle
  check('add → 201, vehicle.reviewStatus pending', r.s === 201 && added?.reviewStatus === 'pending', S(r))
  check('add → message (exact contract text)', r.j.message === SENT, S(r.j.message))
  check('add → existing response fields kept (success, vehicles, activeVehicleId, alerts, maxVehicles)', r.j.success === true && Array.isArray(r.j.vehicles) && r.j.activeVehicleId === regId && Array.isArray(r.j.alerts) && r.j.maxVehicles === 10, S(r.j))
  let d = await row(d1._id)
  let v = vOf(d, P)
  check('add → stored reviewStatus pending + reviewSubmittedAt, documents kept', v?.reviewStatus === 'pending' && !!v.reviewSubmittedAt && (v.documents || []).length === REQUIRED.length, S(v))
  check('add → not active; dispatch fields still the registration vehicle (no Prime offers)', String(d.activeVehicleId) === regId && d.selectedVehicleTypeName === VT_CAB && d.vehicleRegistrationNumber === plate('R1'), S({ a: d.activeVehicleId, t: d.selectedVehicleTypeName }))
  const vid = String(v?._id)

  // list fields
  r = await http('GET', '/api/auth/driver/vehicles', t1)
  const three = new Set(['pending', 'approved', 'rejected'])
  check('list: every vehicle has reviewStatus in pending/approved/rejected', r.s === 200 && r.j.vehicles.every(x => three.has(x.reviewStatus)), S(r.j.vehicles))
  const lReg = r.j.vehicles.find(x => x.id === regId), lNew = r.j.vehicles.find(x => x.id === vid)
  check('list: registration vehicle (no field) → approved, reviewNote null, reviewedAt null', lReg?.reviewStatus === 'approved' && lReg.reviewNote === null && lReg.reviewedAt === null, S(lReg))
  check('list: new vehicle → pending, reviewNote null, reviewedAt null', lNew?.reviewStatus === 'pending' && lNew.reviewNote === null && lNew.reviewedAt === null, S(lNew))
  check('list: no admin-only fields for the captain (reviewedBy)', !('reviewedBy' in (lNew || {})), S(lNew))

  // activate refused while pending
  r = await http('POST', `/api/auth/driver/vehicles/${vid}/activate`, t1)
  check('activate pending → 409 VEHICLE_NOT_APPROVED, reviewStatus pending, exact error', r.s === 409 && r.j.code === 'VEHICLE_NOT_APPROVED' && r.j.reviewStatus === 'pending' && r.j.error === PENDING_ERR, S(r))
  d = await row(d1._id)
  check('activate pending → nothing changed (active + dispatch fields)', String(d.activeVehicleId) === regId && d.selectedVehicleTypeName === VT_CAB, S({ a: d.activeVehicleId, t: d.selectedVehicleTypeName }))

  // re-submit while pending
  if (REQUIRED.length) {
    r = await http('PUT', `/api/auth/driver/vehicles/${vid}`, t1, { documents: [] })
    check('re-submit without the documents → 400 DOCS_REQUIRED', r.s === 400 && r.j.code === 'DOCS_REQUIRED' && Array.isArray(r.j.missing), S(r))
  }
  const docs2 = await docsFor(d1, 'B')
  r = await http('PUT', `/api/auth/driver/vehicles/${vid}`, t1, { documents: docs2 })
  d = await row(d1._id); v = vOf(d, P)
  check('re-submit pending → 200 view, still pending, new documents stored', r.s === 200 && Array.isArray(r.j.vehicles) && r.j.vehicles.find(x => x.id === vid)?.reviewStatus === 'pending' && v.reviewStatus === 'pending'
    && (!REQUIRED.length || v.documents[0].frontUrl === docs2[0].frontUrl), S({ s: r.s, docs: v?.documents }))

  // admin review: note rules
  const A = adminTok()
  const url = `/api/drivers/${d1._id}/vehicles/${vid}/review`
  r = await http('POST', url, A, { action: 'reject' })
  check('admin reject without a note → 400 NOTE_REQUIRED', r.s === 400 && r.j.code === 'NOTE_REQUIRED', S(r))
  r = await http('POST', url, A, { action: 'reject', note: ' x ' })
  check('admin reject with a 1-character note → 400 NOTE_REQUIRED', r.s === 400 && r.j.code === 'NOTE_REQUIRED', S(r))
  r = await http('POST', url, A, { action: 'reject', note: 'y'.repeat(301) })
  check('admin reject with a 301-character note → 400', r.s === 400, S(r))
  r = await http('POST', url, A, { action: 'maybe' })
  check('admin unknown action → 400 BAD_REQUEST', r.s === 400 && r.j.code === 'BAD_REQUEST', S(r))
  r = await http('POST', url, null, { action: 'approve' })
  check('review without an admin token → 401', r.s === 401, S(r))
  r = await http('POST', url, t1, { action: 'approve' })
  check('review with a captain token → 401', r.s === 401, S(r))

  // reject
  const reason = 'RC photo is blurred.'
  const t0 = new Date(Date.now() - 1000)
  r = await http('POST', url, A, { action: 'reject', note: reason })
  d = await row(d1._id); v = vOf(d, P)
  check('admin reject → 200, vehicle rejected in the response', r.s === 200 && r.j.vehicle?.reviewStatus === 'rejected' && Array.isArray(r.j.vehicles), S(r))
  check('reject stored: reviewStatus, reviewNote, reviewedAt, reviewedBy = admin e-mail', v.reviewStatus === 'rejected' && v.reviewNote === reason && !!v.reviewedAt && v.reviewedBy === ADMIN_EMAIL, S(v))
  let p = await latestPush(d1._id, t0)
  check('reject → captain feed row in Hindi (appLanguage hi) with plate + reason', p?.title === 'गाड़ी मंज़ूर नहीं हुई' && p.message === `${P}: RC photo is blurred। कृपया इसके डॉक्यूमेंट फिर से अपलोड करें।` && p.source === 'vehicle_review', S(p))
  const audit = await AdminAudit.findOne({ action: 'driver.vehicle.review', target: `driver:${d1._id}` }).sort({ createdAt: -1 }).lean()
  check('reject audited (driver.vehicle.review, the reason in the summary)', !!audit && /rejected vehicle/.test(audit.summary || '') && (audit.summary || '').includes(reason), S(audit))
  r = await http('POST', url, A, { action: 'reject', note: 'again please' })
  check('second reject → 409 NOT_PENDING', r.s === 409 && r.j.code === 'NOT_PENDING', S(r))
  r = await http('POST', url, A, { action: 'approve' })
  check('approve of a rejected vehicle → 409 NOT_PENDING (the captain must re-submit first)', r.s === 409 && r.j.code === 'NOT_PENDING' && r.j.reviewStatus === 'rejected', S(r))

  // activate refused while rejected; list shows the reason
  r = await http('POST', `/api/auth/driver/vehicles/${vid}/activate`, t1)
  check('activate rejected → 409 VEHICLE_NOT_APPROVED, reviewStatus rejected, error with the reason', r.s === 409 && r.j.code === 'VEHICLE_NOT_APPROVED' && r.j.reviewStatus === 'rejected'
    && r.j.error === 'This vehicle was not approved: RC photo is blurred. Upload its documents again from My vehicles.', S(r))
  r = await http('GET', '/api/auth/driver/vehicles', t1)
  const lRej = r.j.vehicles.find(x => x.id === vid)
  check('list: rejected, reviewNote = the reason, reviewedAt ISO', lRej?.reviewStatus === 'rejected' && lRej.reviewNote === reason && /^\d{4}-\d\d-\d\dT/.test(lRej.reviewedAt || ''), S(lRej))
  r = await http('GET', '/api/auth/driver/notifications', t1)
  const feed = (r.j.notifications || []).find(n => n.title === 'गाड़ी मंज़ूर नहीं हुई')
  check('captain notifications feed: the row with source vehicle_review', !!feed && feed.source === 'vehicle_review', S(feed))

  // re-submit a rejected vehicle → pending, reason cleared
  const docs3 = await docsFor(d1, 'C')
  r = await http('PUT', `/api/auth/driver/vehicles/${vid}`, t1, { documents: docs3 })
  d = await row(d1._id); v = vOf(d, P)
  check('re-submit rejected → 200, pending again', r.s === 200 && r.j.vehicles.find(x => x.id === vid)?.reviewStatus === 'pending' && v.reviewStatus === 'pending', S({ s: r.s, v }))
  check('re-submit → reviewNote cleared (stored and listed)', v.reviewNote == null && r.j.vehicles.find(x => x.id === vid)?.reviewNote === null, S(v))
  check('re-submit → message', r.j.message === SENT, S(r.j.message))

  // approve
  const t2 = new Date(Date.now() - 1000)
  r = await http('POST', url, A, { action: 'approve' })
  d = await row(d1._id); v = vOf(d, P)
  check('admin approve → 200, approved, reviewedBy admin', r.s === 200 && r.j.vehicle?.reviewStatus === 'approved' && v.reviewStatus === 'approved' && v.reviewedBy === ADMIN_EMAIL && v.reviewNote == null, S({ s: r.s, v }))
  check('approve does NOT activate it (active + dispatch fields unchanged)', String(d.activeVehicleId) === regId && d.selectedVehicleTypeName === VT_CAB, S({ a: d.activeVehicleId, t: d.selectedVehicleTypeName }))
  p = await latestPush(d1._id, t2)
  check('approve → captain feed row in Hindi with the plate', p?.title === 'गाड़ी मंज़ूर हो गई' && p.message === `${P} मंज़ूर हो गई। आप इसे मेरी गाड़ियाँ से इस्तेमाल कर सकते हैं।`, S(p))
  r = await http('POST', url, A, { action: 'approve' })
  check('second approve → 409 NOT_PENDING', r.s === 409 && r.j.code === 'NOT_PENDING' && r.j.reviewStatus === 'approved', S(r))
  r = await http('PUT', `/api/auth/driver/vehicles/${vid}`, t1, { documents: docs3 })
  check('re-submit an approved vehicle → 409 VEHICLE_ALREADY_APPROVED', r.s === 409 && r.j.code === 'VEHICLE_ALREADY_APPROVED', S(r))

  // now the captain can choose it
  r = await http('POST', `/api/auth/driver/vehicles/${vid}/activate`, t1)
  d = await row(d1._id)
  check('activate approved → 200, dispatch fields now this vehicle (Prime Sedan)', r.s === 200 && String(d.activeVehicleId) === vid && d.selectedVehicleTypeName === VT_PRIME && d.vehicleRegistrationNumber === P, S({ s: r.s, j: r.j.error, t: d.selectedVehicleTypeName }))

  // admin driver page GET
  r = await http('GET', `/api/drivers/${d1._id}`, A)
  const av = (r.j.vehicles || []).find(x => x.id === vid)
  check('admin driver GET → vehicles with documents, review fields, reviewedBy', r.s === 200 && av?.reviewStatus === 'approved' && av.reviewedBy === ADMIN_EMAIL && (av.documents || []).length === REQUIRED.length && !!av.reviewSubmittedAt, S(av))

  // an old app-added vehicle with no reviewStatus still activates
  const old = { _id: new ObjectId(), vehicleTypeId: String(PRIME._id), vehicleTypeName: VT_PRIME, model: 'Vr1223 Old', year: 2022, registrationNumber: plate('OLD4'), addedAt: new Date(Date.now() - 30 * DAY), source: 'app', documents: [] }
  const reg4 = { _id: new ObjectId(), vehicleTypeId: String(CAB._id), vehicleTypeName: VT_CAB, model: 'Vr1223 Dzire', year: 2023, registrationNumber: plate('R4'), addedAt: new Date(Date.now() - 60 * DAY), source: 'registration' }
  const d4 = await newDriver(4, { vehicles: [reg4, old], activeVehicleId: String(reg4._id) })
  r = await http('GET', '/api/auth/driver/vehicles', tok(d4._id))
  check('old app vehicle (no field) listed as approved', r.j.vehicles?.find(x => x.id === String(old._id))?.reviewStatus === 'approved', S(r.j.vehicles))
  r = await http('POST', `/api/auth/driver/vehicles/${old._id}/activate`, tok(d4._id))
  const d4r = await row(d4._id)
  check('old app vehicle (no field) still activates → 200, dispatch fields follow', r.s === 200 && String(d4r.activeVehicleId) === String(old._id) && d4r.selectedVehicleTypeName === VT_PRIME, S(r))

  // ensureVehicles repair prefers an approved vehicle
  const { ensureVehicles, VEHICLE_SELECT } = req('lib/driver-vehicles.ts')
  const pend = { _id: new ObjectId(), vehicleTypeId: String(PRIME._id), vehicleTypeName: VT_PRIME, model: 'Vr1223 P', year: 2024, registrationNumber: plate('EP8'), source: 'app', reviewStatus: 'pending' }
  const appr = { _id: new ObjectId(), vehicleTypeId: String(CAB._id), vehicleTypeName: VT_CAB, model: 'Vr1223 C', year: 2023, registrationNumber: plate('EA8'), source: 'registration' }
  const d8 = await newDriver(8, { vehicles: [pend, appr], activeVehicleId: String(new ObjectId()), vehicleRegistrationNumber: '', vehicleNumber: '' })
  const e8 = await ensureVehicles(await Driver.findById(d8._id).select(VEHICLE_SELECT).lean())
  check('ensureVehicles repair: picks the approved vehicle, not a pending one first in the list', String(e8.activeVehicleId) === String(appr._id), S(e8.activeVehicleId))
  // A pending vehicle carrying an old reason (data from before a re-submit
  // cleared it): approving clears it, so an approved vehicle never shows one.
  await Driver.updateOne({ _id: d8._id, 'vehicles._id': pend._id }, { $set: { 'vehicles.$.reviewNote': 'old reason' } })
  r = await http('POST', `/api/drivers/${d8._id}/vehicles/${pend._id}/review`, A, { action: 'approve' })
  const p8 = vOf(await row(d8._id), plate('EP8'))
  check('approve clears a leftover reason (stored + listed null)', r.s === 200 && p8?.reviewStatus === 'approved' && p8.reviewNote === undefined && r.j.vehicle?.reviewNote === null, S({ s: r.s, p8, v: r.j.vehicle }))
}

// ── online: the active vehicle must be approved ──────────────────────────────
async function testOnline() {
  const { restoreAutoOffline } = req('lib/dispatch.ts')
  const { vehicleOnlineProblem } = req('lib/driver-vehicles.ts')
  const reg = { _id: new ObjectId(), vehicleTypeId: String(CAB._id), vehicleTypeName: VT_CAB, model: 'Vr1223 Dzire', year: 2023, registrationNumber: plate('R5'), source: 'registration' }
  const pend = { _id: new ObjectId(), vehicleTypeId: String(PRIME._id), vehicleTypeName: VT_PRIME, model: 'Vr1223 Ciaz', year: 2024, registrationNumber: plate('P5'), source: 'app', reviewStatus: 'pending', documents: [] }
  // The active one forced to the pending vehicle (no route allows it): the last gate.
  const d5 = await newDriver(5, { vehicles: [reg, pend], activeVehicleId: String(pend._id), selectedVehicleTypeName: VT_PRIME, vehicleType: VT_PRIME, vehicleRegistrationNumber: plate('P5'), vehicleNumber: plate('P5') })
  const r = await http('POST', '/api/auth/driver/online', tok(d5._id), { isOnline: true, lat: 20.5, lng: 66.0 })
  check('online with an unapproved active vehicle → 409 VEHICLE_NOT_APPROVED {reviewStatus pending}', r.s === 409 && r.j.code === 'VEHICLE_NOT_APPROVED' && r.j.reviewStatus === 'pending' && r.j.error === PENDING_ERR, S(r))
  check('… still offline', (await row(d5._id)).isOnline === false)
  await Driver.updateOne({ _id: d5._id }, { $set: { 'vehicles.1.reviewStatus': 'rejected', 'vehicles.1.reviewNote': 'insurance expired' } })
  const r2 = await http('POST', '/api/auth/driver/online', tok(d5._id), { isOnline: true, lat: 20.5, lng: 66.0 })
  check('online with a rejected active vehicle → 409 VEHICLE_NOT_APPROVED {reviewStatus rejected}', r2.s === 409 && r2.j.code === 'VEHICLE_NOT_APPROVED' && r2.j.reviewStatus === 'rejected', S(r2))
  await Driver.updateOne({ _id: d5._id }, { $set: { autoOfflineAt: new Date(Date.now() - MIN) } })
  check('restoreAutoOffline: unapproved active vehicle → stays offline', (await restoreAutoOffline(String(d5._id))) === false && (await row(d5._id)).isOnline === false)
  // control: the same captain with the vehicle approved comes back
  await Driver.updateOne({ _id: d5._id }, { $set: { 'vehicles.1.reviewStatus': 'approved' }, $unset: { 'vehicles.1.reviewNote': 1 } })
  check('control: vehicleOnlineProblem → none once approved', (await vehicleOnlineProblem(await row(d5._id))) === null)
  check('control: restoreAutoOffline → back online once approved', (await restoreAutoOffline(String(d5._id))) === true && (await row(d5._id)).isOnline === true)
  await Driver.updateOne({ _id: d5._id }, { $set: { isOnline: false } })
}

// ── shared cars follow the owner's vehicle ───────────────────────────────────
async function testShared() {
  const own = await newDriver(2), co = await newDriver(3)
  const tO = tok(own._id), tC = tok(co._id)
  const P = plate('S2')
  let r = await http('POST', '/api/auth/driver/vehicles', tO, addBody(P, await docsFor(own, 'S')))
  check('owner adds a vehicle → pending', r.s === 201 && r.j.vehicle?.reviewStatus === 'pending', S(r))
  const ovid = r.j.vehicle?.id
  r = await http('POST', `/api/auth/driver/vehicles/${ovid}/share`, tO, { phone: PHONE(3) })
  check('owner shares the pending vehicle → 200', r.s === 200, S(r))
  r = await http('POST', '/api/auth/driver/vehicles', tC, addBody(P, []))
  const copy = r.j.vehicle
  check('co-driver adds it → 201, reviewStatus pending (follows the owner\'s), a message', r.s === 201 && copy?.reviewStatus === 'pending' && copy.source === 'shared' && typeof r.j.message === 'string' && r.j.message.length > 0, S(r))
  const cd = await row(co._id)
  check('the shared copy stores no review of its own (not counted for the admin)', vOf(cd, P) && vOf(cd, P).reviewStatus === undefined, S(vOf(cd, P)))
  r = await http('POST', `/api/auth/driver/vehicles/${copy?.id}/activate`, tC)
  check('co-driver activate while the owner\'s is pending → 409 VEHICLE_NOT_APPROVED pending', r.s === 409 && r.j.code === 'VEHICLE_NOT_APPROVED' && r.j.reviewStatus === 'pending', S(r))
  r = await http('PUT', `/api/auth/driver/vehicles/${copy?.id}`, tC, { documents: [] })
  check('co-driver re-submit → 409 NOT_OWNER', r.s === 409 && r.j.code === 'NOT_OWNER', S(r))
  const A = adminTok()
  r = await http('POST', `/api/drivers/${co._id}/vehicles/${copy?.id}/review`, A, { action: 'approve' })
  check('admin review of the copy → 409 NOT_PENDING (review the owner\'s)', r.s === 409 && r.j.code === 'NOT_PENDING', S(r))
  r = await http('POST', `/api/drivers/${own._id}/vehicles/${ovid}/review`, A, { action: 'reject', note: 'Insurance is for another car' })
  r = await http('GET', '/api/auth/driver/vehicles', tC)
  const lc = r.j.vehicles?.find(x => x.id === copy?.id)
  check('owner\'s rejected → the copy lists rejected with the reason', lc?.reviewStatus === 'rejected' && lc.reviewNote === 'Insurance is for another car', S(lc))
  r = await http('POST', `/api/auth/driver/vehicles/${copy?.id}/activate`, tC)
  check('co-driver activate while the owner\'s is rejected → 409 rejected (asks the owner)', r.s === 409 && r.j.reviewStatus === 'rejected' && /owner/i.test(r.j.error || ''), S(r))
  r = await http('PUT', `/api/auth/driver/vehicles/${ovid}`, tO, { documents: await docsFor(own, 'T') })
  r = await http('POST', `/api/drivers/${own._id}/vehicles/${ovid}/review`, A, { action: 'approve' })
  check('owner re-submits, admin approves → 200', r.s === 200, S(r))
  r = await http('GET', '/api/auth/driver/vehicles', tC)
  check('… the copy lists approved', r.j.vehicles?.find(x => x.id === copy?.id)?.reviewStatus === 'approved', S(r.j.vehicles))
  r = await http('POST', `/api/auth/driver/vehicles/${copy?.id}/activate`, tC)
  check('co-driver activate after approval → 200, dispatch fields follow', r.s === 200 && (await row(co._id)).selectedVehicleTypeName === VT_PRIME, S(r))
  // the owner takes the access back: switching to it again is refused
  const regC = (await row(co._id)).vehicles.find(v => v.source === 'registration')
  await http('POST', `/api/auth/driver/vehicles/${regC._id}/activate`, tC)
  await http('DELETE', `/api/auth/driver/vehicles/${ovid}/share/${co._id}`, tO)
  r = await http('POST', `/api/auth/driver/vehicles/${copy?.id}/activate`, tC)
  check('access removed → activate refused 409 VEHICLE_SHARE_REMOVED, dispatch fields stay', r.s === 409 && r.j.code === 'VEHICLE_SHARE_REMOVED' && (await row(co._id)).selectedVehicleTypeName === VT_CAB, S(r))
}

// ── delete: the active vehicle needs an approved successor ───────────────────
async function testDelete() {
  const d6 = await newDriver(6)
  const t6 = tok(d6._id)
  let r = await http('GET', '/api/auth/driver/vehicles', t6)
  const regId = r.j.vehicles?.[0]?.id
  r = await http('POST', '/api/auth/driver/vehicles', t6, addBody(plate('D6'), await docsFor(d6, 'D')))
  const pid = r.j.vehicle?.id
  r = await http('DELETE', `/api/auth/driver/vehicles/${regId}`, t6)
  const d = await row(d6._id)
  check('delete the active vehicle while the other waits for review → 409 NO_APPROVED_VEHICLE, nothing changed', r.s === 409 && r.j.code === 'NO_APPROVED_VEHICLE' && d.vehicles.length === 2 && String(d.activeVehicleId) === regId && d.selectedVehicleTypeName === VT_CAB, S(r))
  r = await http('DELETE', `/api/drivers/${d6._id}/vehicles/${regId}`, adminTok())
  check('admin delete: same rule → 409 NO_APPROVED_VEHICLE', r.s === 409 && r.j.code === 'NO_APPROVED_VEHICLE', S(r))
  r = await http('DELETE', `/api/auth/driver/vehicles/${pid}`, t6)
  check('the pending (not active) vehicle can be deleted → 200', r.s === 200 && (await row(d6._id)).vehicles.length === 1, S(r))
}

// ── admin lists, alerts ──────────────────────────────────────────────────────
async function testAdmin() {
  const { pendingVehicleCount } = req('lib/vehicle-review.ts')
  const d7 = await newDriver(7)
  const P = plate('L7')
  let r = await http('POST', '/api/auth/driver/vehicles', tok(d7._id), addBody(P, await docsFor(d7, 'L')))
  const vid = r.j.vehicle?.id
  check('setup: pending vehicle for the admin lists', r.s === 201 && !!vid, S(r))
  const A = adminTok()
  const expected = await pendingVehicleCount()
  r = await http('GET', '/api/admin/alerts', A)
  check('alerts: counts.vehiclesToReview = the pending vehicles', r.s === 200 && r.j.counts?.vehiclesToReview === expected && expected >= 1, S({ c: r.j.counts, expected }))
  if (expected <= 3) {
    const item = (r.j.items || []).find(i => i.kind === 'vehicle_review' && i.text.includes(P))
    check('alerts: a bell item for the vehicle, linking the driver page', !!item && item.href === `/drivers/${d7._id}`, S(r.j.items))
  }
  r = await http('GET', '/api/drivers?filter=vehicles_review&limit=200', A)
  check('drivers list ?filter=vehicles_review → only drivers with a pending vehicle, ours included', r.s === 200 && (r.j.drivers || []).some(x => String(x._id) === String(d7._id))
    && (r.j.drivers || []).every(x => (x.vehicles || []).some(v => v.reviewStatus === 'pending')), S((r.j.drivers || []).map(x => x.name)))
  check('drivers list counts.vehiclesToReview', r.j.counts?.vehiclesToReview === expected, S(r.j.counts))
  r = await http('GET', '/api/drivers/vehicles-review', A)
  const rowV = (r.j.rows || []).find(x => x.vehicleId === vid)
  check('Vehicles to review list → our vehicle with its documents', r.s === 200 && r.j.total === expected && !!rowV && rowV.registrationNumber === P && rowV.documents.length === REQUIRED.length, S(rowV || r.j))
  r = await http('GET', '/api/drivers/vehicles-review')
  check('Vehicles to review list without an admin → 401', r.s === 401, S(r))
}

// ── zone admin (in-process; franchise mode stubbed in this process only) ─────
async function testZone() {
  const franchise = req('lib/franchise.ts')
  const origF = franchise.isFranchiseMode
  franchise.isFranchiseMode = async () => true
  try {
    const { signZoneAdminToken } = req('lib/zone-admin.ts')
    const { NextRequest } = req('node_modules/next/server.js')
    const getRoute = req('app/api/zone-admin/drivers/[id]/route.ts')
    const reviewRoute = req('app/api/zone-admin/drivers/[id]/vehicles/[vid]/review/route.ts')
    const listRoute = req('app/api/zone-admin/drivers/route.ts')
    const za = await ZoneAdmin.create({ name: 'Vr1223 Zone Admin', email: ZA_EMAIL, password: await bcrypt.hash('x' + crypto.randomBytes(6).toString('hex'), 4), zoneIds: [new ObjectId(Z.zone)], features: ['drivers'], subscriptionEndAt: new Date(Date.now() + 5 * DAY), status: 'active' })
    const zt = signZoneAdminToken(String(za._id), { tv: 0 })
    const zreq = (url, body) => new NextRequest(`http://127.0.0.1${url}`, { method: body ? 'POST' : 'GET', headers: { authorization: `Bearer ${zt}`, 'content-type': 'application/json' }, ...(body ? { body: JSON.stringify(body) } : {}) })
    const inZone = await newDriver(9, { zoneId: Z.zone }), outZone = await newDriver(10)
    const Pin = plate('Z9'), Pout = plate('Z10')
    let r = await http('POST', '/api/auth/driver/vehicles', tok(inZone._id), addBody(Pin, await docsFor(inZone, 'Z')))
    const vin = r.j.vehicle?.id
    r = await http('POST', '/api/auth/driver/vehicles', tok(outZone._id), addBody(Pout, await docsFor(outZone, 'Y')))
    const vout = r.j.vehicle?.id
    let res = await getRoute.GET(zreq(`/api/zone-admin/drivers/${inZone._id}`), { params: { id: String(inZone._id) } })
    let j = await res.json()
    const zv = (j.driver?.vehicles || []).find(x => x.id === vin)
    check('zone GET → the driver\'s vehicles with documents and review status', res.status === 200 && zv?.reviewStatus === 'pending' && (zv.documents || []).length === REQUIRED.length, S(j))
    res = await listRoute.GET(zreq('/api/zone-admin/drivers?status=vehicles'))
    j = await res.json()
    check('zone list ?status=vehicles → drivers of the zone with one to review; counts.vehicles', res.status === 200 && (j.drivers || []).some(x => String(x._id) === String(inZone._id)) && !(j.drivers || []).some(x => String(x._id) === String(outZone._id)) && j.counts?.vehicles === 1, S(j))
    res = await reviewRoute.POST(zreq(`/api/zone-admin/drivers/${outZone._id}/vehicles/${vout}/review`, { action: 'approve' }), { params: { id: String(outZone._id), vid: vout } })
    check('zone review of a driver outside the zone → 404, still pending', res.status === 404 && vOf(await row(outZone._id), Pout)?.reviewStatus === 'pending', S(await res.json()))
    res = await reviewRoute.POST(zreq(`/api/zone-admin/drivers/${inZone._id}/vehicles/${vin}/review`, { action: 'reject', note: '' }), { params: { id: String(inZone._id), vid: vin } })
    check('zone reject without a note → 400', res.status === 400)
    res = await reviewRoute.POST(zreq(`/api/zone-admin/drivers/${inZone._id}/vehicles/${vin}/review`, { action: 'approve' }), { params: { id: String(inZone._id), vid: vin } })
    const v = vOf(await row(inZone._id), Pin)
    check('zone approve in the zone → 200, approved, reviewedBy zone:<e-mail>', res.status === 200 && v?.reviewStatus === 'approved' && v.reviewedBy === `zone:${ZA_EMAIL}`, S(v))
    check('zone approve logged in the zone activity', !!(await ZoneAdminActivity.findOne({ zoneAdminId: za._id, action: 'driver.vehicle.approve' }).lean()))
    res = await reviewRoute.POST(zreq(`/api/zone-admin/drivers/${inZone._id}/vehicles/${vin}/review`, { action: 'approve' }), { params: { id: String(inZone._id), vid: vin } })
    check('zone second approve → 409 NOT_PENDING', res.status === 409)
  } finally { franchise.isFranchiseMode = origF }
}

;(async () => {
  let before = null
  try {
    const ping = await fetch(BASE + '/api/auth/driver/vehicles').catch(() => null)
    if (!ping) { console.log(`FAIL  no dev server at ${BASE} (npx next dev -p 3200)`); process.exit(1) }
    await connectDB()
    await cleanup()
    before = await counts()
    adminDoc = (await Admin.create({ email: ADMIN_EMAIL, password: await bcrypt.hash(ADMIN_PWD, 10), name: 'Vr1223 test', role: 'admin' })).toObject()
    CAB = await VehicleType.create({ name: VT_CAB, category: 'cab', rank: 1, services: ['taxi'], isActive: true, sortOrder: 990 })
    PRIME = await VehicleType.create({ name: VT_PRIME, category: 'cab', rank: 2, services: ['taxi'], isActive: true, sortOrder: 991 })
    await DocumentType.create({ key: DOCKEY, name: 'Vr1223 RC', category: 'vehicle', vehicleTypes: [VT_CAB, VT_PRIME], needsBack: true, needsNumber: true, needsExpiry: true, isActive: true, required: true, order: 999 })
    const { requiredVehicleDocs } = req('lib/vehicle-docs.ts')
    REQUIRED = await requiredVehicleDocs(VT_PRIME)
    check('setup: the Prime type asks for this test\'s document', REQUIRED.some(t => t.key === DOCKEY), S(REQUIRED.map(t => t.key)))
    try {
      if (on('core')) await testCore()
      if (on('online')) await testOnline()
      if (on('shared')) await testShared()
      if (on('delete')) await testDelete()
      if (on('admin')) await testAdmin()
      if (on('zone')) await testZone()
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
