// LOCAL ONLY — fix round s2 (backend): contracts C1–C13 + the refund crash fix.
// Drives the real routes on BASE (default http://127.0.0.1:3200, a `next dev`
// started from goraadmin) against the LOCAL Mongo of .env.local. Throwaway
// accounts (phones 90032xxxxx), direct Mongo checks; every row it creates is
// removed and Settings / data/settings.json are restored at the end.
// Never sends an SMS: OTP sign-ins use an OTP row written straight into Mongo.
//
//   node scripts/test-fix-s2.js                 all sections
//   ONLY=c1,c5 node scripts/test-fix-s2.js      some of: c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 c11 c12 c13 rf ui
//   MUTATE=1 node scripts/test-fix-s2.js        break each key guard, check a test fails, restore
//   MUTCHECK=1 node scripts/test-fix-s2.js      every mutation pattern occurs exactly once
const fs = require('fs'), path = require('path'), crypto = require('crypto')
const { execSync } = require('child_process')
const ROOT = path.join(__dirname, '..').replace(/\\/g, '/') + '/'
const jwt = require(ROOT + 'node_modules/jsonwebtoken')
const bcrypt = require(ROOT + 'node_modules/bcryptjs')
const { MongoClient, ObjectId } = require(ROOT + 'node_modules/mongodb')
const env = fs.readFileSync(ROOT + '.env.local', 'utf8')
const envVal = k => (env.split(/\r?\n/).find(l => l.startsWith(k + '=')) || '').slice(k.length + 1).trim().replace(/^["']|["']$/g, '')
const secret = envVal('JWT_SECRET')
const MONGO = envVal('MONGODB_URI') || 'mongodb://localhost:27017/goraadmin'
if (!/^mongodb:\/\/(localhost|127\.0\.0\.1)/.test(MONGO)) { console.error('Refusing to run against a non-local MongoDB'); process.exit(2) }
const BASE = process.env.BASE || 'http://127.0.0.1:3200', API = BASE + '/api'
if (/:(3000|3100)\b/.test(BASE)) { console.error('Ports 3000 / 3100 are not ours'); process.exit(2) }
const ONLY = (process.env.ONLY || '').split(',').filter(Boolean)
const on = s => !ONLY.length || ONLY.includes(s)
let pass = 0, fail = 0
const fails = []
const check = (n, ok, x = '') => { ok ? pass++ : (fail++, fails.push(n)); console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 400) } catch { return String(o) } }
const wait = ms => new Promise(r => setTimeout(r, ms))
const md5 = b => crypto.createHash('md5').update(b).digest('hex')
const RUNIP = Math.floor(Math.random() * 200)
let xff = 0
const ipN = () => { xff++; return `10.97.${(RUNIP + Math.floor(xff / 250)) % 250}.${(xff % 250) + 1}` }
async function call(method, p, o = {}) {
  const h = { 'X-Forwarded-For': o.ip || ipN(), 'Content-Type': 'application/json', ...(o.headers || {}) }
  if (o.token) h.Authorization = 'Bearer ' + o.token
  if (o.cookie) h.Cookie = o.cookie
  const body = o.body !== undefined ? JSON.stringify(o.body) : undefined
  const r = await fetch((o.base || API) + p, { method, headers: h, body, redirect: 'manual' })
  const text = await r.text()
  let j = {}; try { j = JSON.parse(text) } catch {}
  return { s: r.status, j: j || {}, text, headers: r.headers }
}

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  // [name, file, from, to, section]
  ['C1 old app (no stage) is asked for a check', 'app/api/rides/driver/face-check/route.ts', "    if (stage !== 'pickup') {", '    if (false) {', 'c1'],
  ['C1 start skips the pickup face gate', 'app/api/rides/[id]/start/route.ts', "if (body?.faceFlow === 'pickup' || s.faceCheck.enforceAtStart) {", 'if (false) {', 'c1'],
  ['C1 pickup mismatch not re-dispatched', 'app/api/rides/driver/face-respond/route.ts', "if (attempt.rideId && attempt.stage === 'pickup') {", 'if (false) {', 'c1'],
  ['C1 sweep cancels the trip again', 'lib/face-sweep.ts', "if (attempt.rideId && isMidTrip(attempt)) await flagFaceCheck(attempt.rideId, 'no_response', attempt._id, now)", 'if (attempt.rideId) await cancelForFailedFaceCheck(attempt.rideId)', 'c1'],
  ['C1 recent pass ignored', 'lib/face-pickup.ts', '  if (gap > 0) {', '  if (false) {', 'c1'],
  ['C2 upcoming ride still blocks booking', 'lib/ride-view.ts', '  if (isUpcoming(ride, now)) return false\n', '', 'c2'],
  ['C2 upcoming ride ranked first', 'app/api/rides/active/route.ts', 'isUpcoming(r, now) ? 3 :', 'isUpcoming(r, now) ? -1 :', 'c2'],
  ['C3 start allowed far from pickup', 'app/api/rides/[id]/start/route.ts', '      if (m > START_MAX_M) {', '      if (false) {', 'c3'],
  ['C3 far end not flagged', 'lib/settlement.ts', 'if (m > ENDED_AWAY_FROM_DROP_M) set.endedAwayFromDrop', 'if (false) set.endedAwayFromDrop', 'c3'],
  ['C4 unpaid online ride not checked', 'app/api/rides/book/route.ts', '    if (unpaid) {', '    if (false) {', 'c4'],
  ['C5 driver cancel not re-dispatched', 'app/api/rides/[id]/cancel/route.ts', 'if (rd.reassigned) return withCors({ success: true, reassigned: true', 'if (false) return withCors({ success: true, reassigned: true', 'c5'],
  ['C5 re-dispatch cancel not counted on the driver', 'lib/redispatch.ts', "  if (opts.by === 'driver') await noteRedispatchCancels(updated._id).catch(() => {})\n", '', 'c5'],
  ['C5 no-driver timer counts from booking', 'lib/dispatch.ts', '    $or: [{ redispatchedAt: null }, { redispatchedAt: { $lte: cutoff } }],\n', '', 'c5'],
  ['C5 feed hides a re-dispatched ride', 'app/api/rides/driver/pending/route.ts', ', { redispatchedAt: { $gte: since } }] },', '] },', 'c5'],
  ['C5 rider not told reassigned', 'app/api/rides/[id]/route.ts', "    if (ride.status === 'pending' && Number(ride.reassignCount) > 0) ride.reassigned = true\n", '', 'c5'],
  ['C6 offline allowed mid-trip', 'app/api/auth/driver/online/route.ts', '    if (!isOnline) {\n      const live', '    if (false) {\n      const live', 'c6'],
  ['C7 mocked fix accepted', 'lib/mock-location.ts', "  if (!body || typeof body !== 'object' || body.mocked !== true) return null", '  return null', 'c7'],
  ['C8 expired docs go online', 'app/api/auth/driver/online/route.ts', '      if (ex) return withCors(ex, 409)\n', '', 'c8'],
  ['C8 dispatch ignores expired docs', 'lib/dispatch.ts', 'if (Array.isArray(driver.docsExpired) && driver.docsExpired.length && driver.isDemo !== true', 'if (false && Array.isArray(driver.docsExpired) && driver.docsExpired.length && driver.isDemo !== true', 'c8'],
  ['C8 reminder sent twice', 'lib/doc-expiry.ts', '    { _id: driverId, docReminders: { $ne: key } },', '    { _id: driverId },', 'c8'],
  ['C9 report after 48 h', 'app/api/rides/[id]/cash-not-paid/route.ts', '    if (!ended || Date.now() - ended > REPORT_WINDOW_MS) {', '    if (!ended) {', 'c9'],
  ['C10 platform not saved', 'app/api/auth/user/fcm-token/route.ts', 'platform ? { $set: { fcmToken: token, fcmPlatform: platform } }', 'platform ? { $set: { fcmToken: token } }', 'c10'],
  ['C10 no started push', 'app/api/rides/[id]/start/route.ts', "data: { type: 'ride_started', rideId: String(ride._id) },", "data: { rideId: String(ride._id) },", 'c10'],
  ['C11 referral device check skipped', 'app/api/auth/user/register/route.ts', '(await deviceReferralUsed(req, payload.id))', 'false', 'c11'],
  ['C11 coupon device check skipped (book)', 'app/api/rides/book/route.ts', '{ service, riderId })\n      // C11: a once-per-rider coupon is also once per phone.\n      if (promo.applied && (promo.perRiderLimit || 1) <= 1 && (await deviceCouponUsed(req, riderId, promo.code))) {', '{ service, riderId })\n      // C11: a once-per-rider coupon is also once per phone.\n      if (false) {', 'c11'],
  ['C11 device id not stored at booking', 'app/api/rides/book/route.ts', '    await rememberDevice(riderId, deviceId)\n', '', 'c11'],
  ['C12 tokens still 7 days', 'lib/auth.ts', 'APP_TOKEN_TTL_SECONDS = 30 * 24 * 60 * 60', 'APP_TOKEN_TTL_SECONDS = 7 * 24 * 60 * 60', 'c12'],
  ['C12 refresh past 180 days', 'app/api/auth/refresh/route.ts', '    if (!authAt || sessionEnd - nowSec <= 60) {', '    if (!authAt) {', 'c12'],
  ['C13 rider sees commission', 'app/api/rides/[id]/route.ts', '    if (isRider && !isAdmin) ride = riderSafeRide(ride)\n', '', 'c13'],
  ['RF refund credit not claimed atomically', 'lib/refunds.ts', '      { _id: it.userId, walletRechargeRefs: { $ne: it.ref } },', '      { _id: it.userId },', 'rf'],
]
if (process.env.MUTCHECK === '1') {
  let bad = 0
  for (const [name, file, from] of MUTATIONS) {
    let n = -1; try { n = fs.readFileSync(ROOT + file, 'utf8').replace(/\r\n/g, '\n').split(from).length - 1 } catch {}
    if (n !== 1) { bad++; console.log(`${n}  ${name}  [${file}]`) }
  }
  console.log(`checked ${MUTATIONS.length}, ${bad} bad`)
  process.exit(bad ? 1 : 0)
}
if (process.env.MUTATE === '1') {
  ;(async () => {
    let caught = 0, ran = 0
    const list = MUTATIONS.filter(m => !process.env.MUT || m[0].includes(process.env.MUT))
    for (const [name, file, from, to, sec] of list) {
      const p = ROOT + file
      const orig = fs.readFileSync(p)
      const origS = orig.toString('utf8')
      const crlf = origS.includes('\r\n')
      const norm = origS.replace(/\r\n/g, '\n')
      if (norm.split(from).length !== 2) { console.log(`SKIP  ${name}: pattern found ${norm.split(from).length - 1} times`); continue }
      ran++
      try {
        let mutated = norm.replace(from, () => to)
        if (crlf) mutated = mutated.replace(/\n/g, '\r\n')
        fs.writeFileSync(p, mutated)
        await wait(7000); await fetch(API + '/health').catch(() => {})
        let out = ''
        try { out = execSync(`node "${__filename}"`, { env: { ...process.env, MUTATE: '', ONLY: sec }, encoding: 'utf8', timeout: 900000 }) } catch (e) { out = String(e.stdout || '') }
        const m = out.match(/(\d+) passed, (\d+) failed/)
        const failed = m ? Number(m[2]) : -1
        if (failed > 0) caught++
        const firstFail = (out.split('\n').find(l => l.startsWith('FAIL')) || '').slice(0, 160)
        console.log(`${failed > 0 ? 'CAUGHT' : 'MISSED'}  ${name}  (${m ? m[0] : 'no result'})  ${firstFail}`)
      } finally {
        fs.writeFileSync(p, orig)
        const ok = md5(fs.readFileSync(p)) === md5(orig)
        if (!ok) console.log(`!!! RESTORE FAILED ${file}`)
        console.log(`      restored ${file} md5 ${ok ? 'OK' : 'MISMATCH'}`)
        await wait(5000)
      }
    }
    console.log(`\n${caught}/${ran} mutations caught`)
  })()
  return
}

;(async () => {
  const mc = await MongoClient.connect('mongodb://localhost:27017'); const db = mc.db('goraadmin')
  const C = n => db.collection(n)
  const now = new Date()
  const RUN = Date.now().toString(36)
  const PW = 'QaS2pass#2026'
  const ADM = new ObjectId(), ADM_EMAIL = `qa.s2.admin.${RUN}@test.local`
  const tA = jwt.sign({ id: String(ADM), email: ADM_EMAIL, role: 'admin', type: 'admin', tv: 0 }, secret, { expiresIn: '1h' })
  const PWD = { 'x-admin-password': PW }
  const PH = i => '90032' + String(i).padStart(5, '0')
  const U = Array.from({ length: 20 }, () => new ObjectId())
  const D = Array.from({ length: 18 }, () => new ObjectId())
  const tU = U.map((id, i) => jwt.sign({ id: String(id), phone: PH(i), type: 'user', tv: 0 }, secret, { expiresIn: '1h' }))
  const tD = D.map((id, i) => jwt.sign({ id: String(id), phone: PH(100 + i), type: 'driver', tv: 0 }, secret, { expiresIn: '1h' }))
  const SPOT = { lat: 24.6113, lng: 69.8217 }   // far from every real zone / driver
  const north = m => ({ lat: SPOT.lat + m / 111320, lng: SPOT.lng })
  const DROP = north(1113)                     // the test rides' drop, ~1.1 km north
  const RJ = { lat: 22.2916, lng: 70.7932 }, RJ_DROP = { lat: 22.3039, lng: 70.8022 }   // a real local zone (booking)
  const madeRides = [], madeTickets = [], madePromos = []
  const settingsBefore = await C('settings').findOne({ key: 'global' })
  const fileBefore = fs.readFileSync(ROOT + 'data/settings.json')
  const vts = await C('vehicletypes').find({}).toArray()
  const CAB = vts.find(v => v.name === 'Cab')
  const docTypes = await C('documenttypes').find({}).toArray()
  const fullDocs = docTypes.map(t => ({ type: t.key, name: t.name || t.key, frontUrl: '/api/files/qa-s2-front.jpg', backUrl: '/api/files/qa-s2-back.jpg', number: 'QAS2' + t.key, expiryDate: '2031-01-01', status: 'verified' }))
  const SIG = Array.from({ length: 128 }, (_, i) => (i === 0 ? 1 : 0))
  const OTHER = Array.from({ length: 128 }, (_, i) => (i === 1 ? 1 : 0))
  const mkRide = async (extra = {}) => {
    const _id = new ObjectId(); madeRides.push(_id)
    await C('rides').insertOne({
      _id, riderId: U[0], riderName: 'QA S2 Rider', riderPhone: PH(0), service: 'taxi', vehicleType: 'Cab', status: 'accepted',
      zoneId: null, pickupLat: SPOT.lat, pickupLng: SPOT.lng, dropLat: DROP.lat, dropLng: DROP.lng,
      pickupAddress: 'QA S2 pickup', dropAddress: 'QA S2 drop', fare: 100, tip: 0, totalFare: 100, paymentMode: 'cash', paymentStatus: 'pending',
      otp: '4321', offerRound: 0, rejectedBy: [], acceptedAt: new Date(), createdAt: new Date(), updatedAt: new Date(), ...extra,
    })
    return _id
  }
  const ride = id => C('rides').findOne({ _id: id })
  const drvRow = i => C('drivers').findOne({ _id: D[i] })
  const setDrv = (i, set) => C('drivers').updateOne({ _id: D[i] }, { $set: set })
  const at = (i, p, ageMs = 0, extra = {}) => setDrv(i, { currentLat: p.lat, currentLng: p.lng, locationUpdatedAt: new Date(Date.now() - ageMs), ...extra })
  const setSettings = async body => call('POST', '/settings', { token: tA, headers: PWD, body })
  const cron = only => call('POST', `/cron/dispatch?only=${only}`, { token: tA })
  const otpRow = async (phone, role, code) => {
    await C('otps').deleteMany({ phone, role })
    await C('otps').insertOne({ phone, role, otpHash: await bcrypt.hash(code, 8), attempts: 0, expiresAt: new Date(Date.now() + 5 * 60_000), createdAt: new Date(), updatedAt: new Date() })
  }
  const estimate = async () => {
    const est = await call('POST', '/fare/estimate', { body: { pickupLat: RJ.lat, pickupLng: RJ.lng, dropLat: RJ_DROP.lat, dropLng: RJ_DROP.lng, service: 'taxi' } })
    return (est.j.vehicles || []).find(x => x.name === 'Cab')
  }
  const bookRJ = (t, q, extra = {}, headers = {}) => call('POST', '/rides/book', { token: t, headers, body: {
    service: 'taxi', vehicleType: 'Cab', pickupLat: RJ.lat, pickupLng: RJ.lng, dropLat: RJ_DROP.lat, dropLng: RJ_DROP.lng,
    pickupAddress: 'QA S2', dropAddress: 'QA S2', paymentMode: 'cash', quoteToken: q?.quoteToken, ...extra } })
  const keepBooked = r => { const id = r.j?.ride?.id || r.j?.ride?._id; if (id) madeRides.push(new ObjectId(String(id))); return id ? new ObjectId(String(id)) : null }

  try {
    // ── preflight: nothing left from an earlier run ──
    await C('users').deleteMany({ phone: { $regex: '^90032' } }); await C('drivers').deleteMany({ phone: { $regex: '^90032' } })

    // ── fixtures ──
    await C('admins').insertOne({ _id: ADM, name: 'QA S2 Admin', email: ADM_EMAIL, password: await bcrypt.hash(PW, 10), role: 'admin', tokenVersion: 0, createdAt: now })
    await C('users').insertMany(U.map((id, i) => ({ _id: id, name: `QA S2 Rider ${i}`, phone: PH(i), status: 'active', walletBalance: 0, tokenVersion: 0, walletRechargeRefs: [], createdAt: now })))
    await C('drivers').insertMany(D.map((_, i) => ({
      _id: D[i], name: `QA S2 Driver ${i}`, phone: PH(100 + i), status: 'approved', registrationStep: 'submitted', isOnline: false,
      selectedVehicleTypeName: 'Cab', selectedVehicleTypeId: String(CAB._id), vehicleType: 'Cab', walletBalance: 1000, documents: fullDocs,
      rating: 5, gender: 'male', tokenVersion: 0, faceSignature: SIG, createdAt: now,
    })))
    // Known switches for the run (restored at the end).
    const r0 = await setSettings({ faceCheck: { minGapMinutes: 0, enforceAtStart: false }, dispatch: { redispatchOnDriverCancel: true }, drivers: { blockMockLocation: true, blockOnExpiredDocs: true }, fraud: { deviceChecks: true } })
    check('setup: trip-safety settings save', r0.s === 200, S(r0.j))
    const gs = await call('GET', '/settings', { token: tA })
    check('setup: settings GET returns the four sections', gs.j.faceCheck?.minGapMinutes === 0 && gs.j.dispatch?.redispatchOnDriverCancel === true && gs.j.drivers?.blockMockLocation === true && gs.j.fraud?.deviceChecks === true, S({ f: gs.j.faceCheck, d: gs.j.dispatch }))
    let bad = await setSettings({ faceCheck: { minGapMinutes: -5 } })
    check('settings: face gap −5 refused', bad.s === 400, S(bad))
    bad = await setSettings({ drivers: { blockMockLocation: 'yes' } })
    check('settings: a switch must be on/off', bad.s === 400, S(bad))

    // ════ C1: face check at pickup, never cancels a live trip ════
    if (on('c1')) {
      const R1 = await mkRide({ driverId: D[0] })
      let r = await call('GET', `/rides/driver/face-check?rideId=${R1}`, { token: tD[0] })
      check('C1 old app (no stage) → {required:false}', r.s === 200 && r.j.required === false && !('attemptId' in r.j), S(r))
      r = await call('GET', `/rides/driver/face-check?rideId=${R1}&stage=pickup`, { token: tD[0] })
      const a1 = r.j.attemptId
      const fv1 = a1 ? await C('faceverifications').findOne({ _id: new ObjectId(String(a1)) }) : null
      check('C1 stage=pickup → required, attempt, 120 s', r.s === 200 && r.j.required === true && !!a1 && r.j.deadlineSec === 120, S(r))
      check('C1 attempt row: stage pickup, pending, deadline ≈ +120 s', fv1?.stage === 'pickup' && fv1.status === 'pending' && Math.abs(new Date(fv1.deadlineAt) - Date.now() - 120000) < 10000, S(fv1))
      r = await call('GET', `/rides/driver/face-check?rideId=${R1}&stage=pickup`, { token: tD[0] })
      check('C1 repeat poll → the same open attempt', r.j.required === true && String(r.j.attemptId) === String(a1) && r.j.deadlineSec <= 120, S(r.j))
      r = await call('GET', `/rides/driver/face-check?rideId=${R1}&stage=pickup`, { token: tD[1] })
      check('C1 another driver → 404', r.s === 404, S(r))
      await at(0, SPOT)
      r = await call('POST', `/rides/${R1}/start`, { token: tD[0], body: { otp: '4321', faceFlow: 'pickup' } })
      check('C1 start with faceFlow:pickup before passing → 409 FACE_CHECK_REQUIRED', r.s === 409 && r.j.code === 'FACE_CHECK_REQUIRED' && !!r.j.error, S(r))
      check('C1 … ride not started, OTP attempt not spent', (await ride(R1)).status === 'accepted' && !(await ride(R1)).otpAttempts, S(await ride(R1)))
      // old app: no faceFlow, enforceAtStart off → starts as before
      const R1b = await mkRide({ driverId: D[0], riderId: U[0] })
      r = await call('POST', `/rides/${R1b}/start`, { token: tD[0], body: { otp: '4321' } })
      check('C1 old app start (no faceFlow) still works', r.s === 200 && r.j.success === true && (await ride(R1b)).status === 'ongoing', S(r))
      // match
      r = await call('POST', '/rides/driver/face-respond', { token: tD[0], body: { attemptId: a1, embedding: SIG, photoUrl: '/api/files/qa-s2-face.jpg' } })
      check('C1 matched → {matched:true}', r.s === 200 && r.j.matched === true, S(r))
      r = await call('GET', `/rides/driver/face-check?rideId=${R1}&stage=pickup`, { token: tD[0] })
      check('C1 after a pass → {required:false, verified:true}', r.j.required === false && r.j.verified === true && !r.j.skipped, S(r.j))
      r = await call('POST', `/rides/${R1}/start`, { token: tD[0], body: { otp: '4321', faceFlow: 'pickup' } })
      check('C1 start after passing → 200', r.s === 200 && r.j.success === true, S(r))
      // mismatch → locked + re-dispatched
      const R2 = await mkRide({ driverId: D[1], riderId: U[0] })
      const c1Before = Number((await drvRow(1)).dispatchStats?.cancels || 0)
      const g2 = await call('GET', `/rides/driver/face-check?rideId=${R2}&stage=pickup`, { token: tD[1] })
      r = await call('POST', '/rides/driver/face-respond', { token: tD[1], body: { attemptId: g2.j.attemptId, embedding: OTHER, photoUrl: '/api/files/qa-s2-face.jpg' } })
      let row = await ride(R2), d1 = await drvRow(1)
      check('C1 pickup mismatch → {matched:false, reassigned:true}', r.s === 200 && r.j.matched === false && r.j.reassigned === true, S(r))
      check('C1 … ride back to pending, driver removed + rejected', row.status === 'pending' && !row.driverId && (row.rejectedBy || []).includes(String(D[1])) && row.reassignCount === 1, S({ s: row.status, d: row.driverId, rb: row.rejectedBy, rc: row.reassignCount }))
      check('C1 … driverCancels entry: system, face_mismatch, never counted', (row.driverCancels || [])[0]?.by === 'system' && row.driverCancels[0].reason === 'face_mismatch' && row.driverCancels[0].noted === true, S(row.driverCancels))
      check('C1 … driver locked (mismatch), no cancel penalty', d1.faceVerificationRequired === true && d1.faceVerificationReason === 'mismatch' && Number(d1.dispatchStats?.cancels || 0) === c1Before, S({ f: d1.faceVerificationRequired, c: d1.dispatchStats }))
      // late → no_response, no cancel, no lock
      const R3 = await mkRide({ driverId: D[2], riderId: U[0] })
      const g3 = await call('GET', `/rides/driver/face-check?rideId=${R3}&stage=pickup`, { token: tD[2] })
      await C('faceverifications').updateOne({ _id: new ObjectId(String(g3.j.attemptId)) }, { $set: { deadlineAt: new Date(Date.now() - 1000) } })
      r = await call('POST', '/rides/driver/face-respond', { token: tD[2], body: { attemptId: g3.j.attemptId, embedding: SIG } })
      const fv3 = await C('faceverifications').findOne({ _id: new ObjectId(String(g3.j.attemptId)) })
      check('C1 late answer → {matched:false, late:true}', r.s === 200 && r.j.matched === false && r.j.late === true, S(r))
      check('C1 … attempt no_response, ride untouched, driver not locked', fv3.status === 'no_response' && (await ride(R3)).status === 'accepted' && (await drvRow(2)).faceVerificationRequired !== true, S({ fv: fv3.status, d: (await drvRow(2)).faceVerificationRequired }))
      // overdue pending pickup attempt → a fresh one
      const g3b = await call('GET', `/rides/driver/face-check?rideId=${R3}&stage=pickup`, { token: tD[2] })
      check('C1 after a lapsed attempt → a new attempt', g3b.j.required === true && String(g3b.j.attemptId) !== String(g3.j.attemptId), S(g3b.j))
      await C('faceverifications').updateOne({ _id: new ObjectId(String(g3b.j.attemptId)) }, { $set: { deadlineAt: new Date(Date.now() - 1000) } })
      const g3c = await call('GET', `/rides/driver/face-check?rideId=${R3}&stage=pickup`, { token: tD[2] })
      const fv3b = await C('faceverifications').findOne({ _id: new ObjectId(String(g3b.j.attemptId)) })
      check('C1 an unanswered pending attempt is closed no_response when a new one is made', fv3b.status === 'no_response' && String(g3c.j.attemptId) !== String(g3b.j.attemptId), S({ s: fv3b.status }))
      // recent pass (minGapMinutes)
      const R4 = await mkRide({ driverId: D[0], riderId: U[0] })
      r = await call('GET', `/rides/driver/face-check?rideId=${R4}&stage=pickup`, { token: tD[0] })
      check('C1 gap 0 → asked again on the next ride', r.j.required === true, S(r.j))
      await setSettings({ faceCheck: { minGapMinutes: 30 } })
      r = await call('GET', `/rides/driver/face-check?rideId=${R4}&stage=pickup`, { token: tD[0] })
      check('C1 gap 30 → {required:false, verified:true, skipped:"recent"}', r.j.required === false && r.j.verified === true && r.j.skipped === 'recent', S(r.j))
      await setSettings({ faceCheck: { minGapMinutes: 0 } })
      // leftover mid-trip attempt (legacy row, no stage) → flag only
      const R5 = await mkRide({ driverId: D[3], riderId: U[0], status: 'ongoing', startedAt: new Date() })
      const L1 = new ObjectId()
      await C('faceverifications').insertOne({ _id: L1, driverId: D[3], rideId: R5, status: 'pending', triggeredAt: new Date(Date.now() - 300000), deadlineAt: new Date(Date.now() - 60000), createdAt: new Date(), updatedAt: new Date() })
      r = await cron('faceLocked')
      row = await ride(R5)
      check('C1 sweep: leftover mid-trip attempt → no_response + faceCheckFlag, trip goes on', r.s === 200 && (await C('faceverifications').findOne({ _id: L1 })).status === 'no_response' && row.status === 'ongoing' && row.faceCheckFlag?.reason === 'no_response' && !!row.faceCheckFlag.at, S({ c: r.j, s: row.status, f: row.faceCheckFlag }))
      check('C1 sweep: no lock', (await drvRow(3)).faceVerificationRequired !== true)
      // legacy mid-trip mismatch → flag + lock, never a cancel
      const R6 = await mkRide({ driverId: D[3], riderId: U[0], status: 'ongoing', startedAt: new Date() })
      const L2 = new ObjectId()
      await C('faceverifications').insertOne({ _id: L2, driverId: D[3], rideId: R6, status: 'pending', triggeredAt: new Date(), deadlineAt: new Date(Date.now() + 60000), createdAt: new Date(), updatedAt: new Date() })
      r = await call('POST', '/rides/driver/face-respond', { token: tD[3], body: { attemptId: String(L2), embedding: OTHER } })
      row = await ride(R6)
      check('C1 mid-trip mismatch → trip continues, flagged, driver locked', r.j.matched === false && row.status === 'ongoing' && row.faceCheckFlag?.reason === 'mismatch' && (await drvRow(3)).faceVerificationRequired === true, S({ r: r.j, s: row.status, f: row.faceCheckFlag }))
      // admin enforce switch
      await setSettings({ faceCheck: { enforceAtStart: true } })
      const R7 = await mkRide({ driverId: D[2], riderId: U[0] })
      await at(2, SPOT)
      r = await call('POST', `/rides/${R7}/start`, { token: tD[2], body: { otp: '4321' } })
      check('C1 enforceAtStart → old-app start refused FACE_CHECK_REQUIRED', r.s === 409 && r.j.code === 'FACE_CHECK_REQUIRED', S(r))
      await setSettings({ faceCheck: { enforceAtStart: false } })
      // demo ride
      const R8 = await mkRide({ driverId: D[2], riderId: U[0], isDemo: true })
      r = await call('GET', `/rides/driver/face-check?rideId=${R8}&stage=pickup`, { token: tD[2] })
      check('C1 demo ride → {required:false, verified:true}', r.j.required === false && r.j.verified === true, S(r.j))
      // a started ride is never asked at "pickup"
      r = await call('GET', `/rides/driver/face-check?rideId=${R1b}&stage=pickup`, { token: tD[0] })
      check('C1 stage=pickup on an ongoing ride → {required:false}', r.j.required === false, S(r.j))
    }

    // ════ C2: a ride booked for later does not block booking now ════
    if (on('c2')) {
      const later = new Date(Date.now() + 2 * 3600e3)
      const RS = await mkRide({ riderId: U[1], driverId: null, status: 'pending', scheduledAt: later, acceptedAt: null })
      let a = await call('GET', '/rides/active', { token: tU[1] })
      check('C2 only an upcoming ride → returned with upcoming:true, startsAt, blocksBooking false', a.s === 200 && String(a.j.ride?._id) === String(RS) && a.j.ride.upcoming === true && a.j.ride.startsAt === later.toISOString() && a.j.blocksBooking === false, S(a.j))
      const q = await estimate()
      const b = await bookRJ(tU[1], q)
      const NB = keepBooked(b)
      check('C2 booking now while one is booked for later → created', b.s === 200 && b.j.success === true && !!NB, S(b))
      check('C13 book reply has no commission', !!NB && !('commissionPercent' in (b.j.ride || {})) && !('commission' in (b.j.ride?.fareBreakdown || {})), S(b.j.ride))
      a = await call('GET', '/rides/active', { token: tU[1] })
      check('C2 the ride for now ranks before the upcoming one', String(a.j.ride?._id) === String(NB) && a.j.ride.upcoming === false && a.j.ride.startsAt === null && a.j.blocksBooking === true, S(a.j))
      // an accepted booking for later does not block either
      if (NB) await C('rides').updateOne({ _id: NB }, { $set: { status: 'cancelled' } })
      await C('rides').updateOne({ _id: RS }, { $set: { status: 'accepted', driverId: D[5] } })
      a = await call('GET', '/rides/active', { token: tU[1] })
      check('C2 accepted ride for later → upcoming, not blocking', a.j.ride?.upcoming === true && a.j.blocksBooking === false, S(a.j))
      // a ride due within 10 min is not "upcoming"
      await C('rides').updateOne({ _id: RS }, { $set: { scheduledAt: new Date(Date.now() + 5 * 60000) } })
      a = await call('GET', '/rides/active', { token: tU[1] })
      check('C2 due in 5 min → not upcoming, blocks', a.j.ride?.upcoming === false && a.j.blocksBooking === true, S(a.j))
    }

    // ════ C3: start only at the pickup; far-off ends flagged ════
    if (on('c3')) {
      const R = await mkRide({ driverId: D[4], riderId: U[0] })
      await at(4, north(500))
      let r = await call('POST', `/rides/${R}/start`, { token: tD[4], body: { otp: '4321' } })
      check('C3 accepted, 500 m away → 409 NOT_AT_PICKUP {distanceM}', r.s === 409 && r.j.code === 'NOT_AT_PICKUP' && Math.abs(r.j.distanceM - 500) < 15 && !!r.j.error, S(r))
      check('C3 … OTP attempt not spent', !(await ride(R)).otpAttempts)
      await at(4, north(150), 5 * 60000)
      r = await call('POST', `/rides/${R}/start`, { token: tD[4], body: { otp: '4321' } })
      check('C3 at the pickup but location 5 min old → NOT_AT_PICKUP', r.s === 409 && r.j.code === 'NOT_AT_PICKUP', S(r))
      await at(4, north(150))
      r = await call('POST', `/rides/${R}/start`, { token: tD[4], body: { otp: '4321' } })
      let row = await ride(R)
      check('C3 within 200 m (fresh ping) → started, arrivedAt stamped', r.s === 200 && row.status === 'ongoing' && !!row.arrivedAt, S({ r: r.j, a: row.arrivedAt }))
      // fix sent with the request counts too
      const Rb = await mkRide({ driverId: D[4], riderId: U[0] })
      await at(4, north(900))
      r = await call('POST', `/rides/${Rb}/start`, { token: tD[4], body: { otp: '4321', lat: SPOT.lat, lng: SPOT.lng } })
      check('C3 the request\'s own fix at the pickup counts', r.s === 200, S(r))
      // from arrived: unchanged
      const Rc = await mkRide({ driverId: D[4], riderId: U[0], status: 'arrived', arrivedAt: new Date() })
      r = await call('POST', `/rides/${Rc}/start`, { token: tD[4], body: { otp: '4321' } })
      check('C3 from arrived, driver far → starts as before', r.s === 200 && (await ride(Rc)).status === 'ongoing', S(r))
      // far-off end flagged, fare unchanged
      const E1 = await mkRide({ driverId: D[4], riderId: U[0], status: 'ongoing', startedAt: new Date() })
      const E2 = await mkRide({ driverId: D[4], riderId: U[0], status: 'ongoing', startedAt: new Date() })
      const far = north(3300)
      r = await call('POST', `/rides/${E1}/complete`, { token: tD[4], body: { lat: far.lat, lng: far.lng } })
      const e1 = await ride(E1)
      check('C3 ended 2.2 km from drop → endedAwayFromDrop {distanceM, lat, lng}', r.s === 200 && e1.endedAwayFromDrop && Math.abs(e1.endedAwayFromDrop.distanceM - 2187) < 30 && Math.abs(e1.endedAwayFromDrop.lat - far.lat) < 1e-9, S({ r: r.j.error, f: e1.endedAwayFromDrop }))
      await at(4, DROP)
      r = await call('POST', `/rides/${E2}/complete`, { token: tD[4] })
      const e2 = await ride(E2)
      check('C3 ended at the drop (stored fix, no body) → no flag', r.s === 200 && !e2.endedAwayFromDrop, S({ r: r.j.error, f: e2.endedAwayFromDrop }))
      check('C3 the fare is the same either way', e1.totalFare === e2.totalFare && e1.amountDue === e2.amountDue && e1.commissionAmount === e2.commissionAmount && e1.driverEarning === e2.driverEarning, S({ a: [e1.totalFare, e1.amountDue, e1.commissionAmount], b: [e2.totalFare, e2.amountDue, e2.commissionAmount] }))
      const lst = await call('GET', `/rides?flag=awayFromDrop&search=${E1}`, { token: tA })
      const lst2 = await call('GET', `/rides?flag=awayFromDrop&search=${E2}`, { token: tA })
      check('C3 admin list filter flag=awayFromDrop', lst.s === 200 && (lst.j.rides || []).some(x => String(x._id) === String(E1)) && !(lst2.j.rides || []).length, S({ a: (lst.j.rides || []).length, b: (lst2.j.rides || []).length }))
    }

    // ════ C4: an unpaid online ride blocks booking ════
    if (on('c4')) {
      const P = await mkRide({ riderId: U[14], driverId: D[4], status: 'completed', paymentMode: 'online', paymentStatus: 'pending', amountDue: 150, awaitingPayment: true, completedAt: new Date() })
      let b = await call('POST', '/rides/book', { token: tU[14], body: { service: 'taxi' } })
      check('C4 → 409 UNPAID_RIDE {rideId, amountDue, error ₹150}', b.s === 409 && b.j.code === 'UNPAID_RIDE' && b.j.rideId === String(P) && b.j.amountDue === 150 && /₹150\b/.test(b.j.error || ''), S(b))
      await C('rides').updateOne({ _id: P }, { $set: { paymentStatus: 'paid' } })
      b = await call('POST', '/rides/book', { token: tU[14], body: { service: 'taxi' } })
      check('C4 paid → not blocked', b.j.code !== 'UNPAID_RIDE', S(b))
      await C('rides').updateOne({ _id: P }, { $set: { paymentStatus: 'pending', isDemo: true } })
      b = await call('POST', '/rides/book', { token: tU[14], body: { service: 'taxi' } })
      check('C4 demo ride → not blocked', b.j.code !== 'UNPAID_RIDE', S(b))
      await C('rides').updateOne({ _id: P }, { $set: { isDemo: false, paymentMode: 'cash' } })
      b = await call('POST', '/rides/book', { token: tU[14], body: { service: 'taxi' } })
      check('C4 cash ride owing → not blocked', b.j.code !== 'UNPAID_RIDE', S(b))
      await C('rides').updateOne({ _id: P }, { $set: { paymentMode: 'online', amountDue: 0 } })
      b = await call('POST', '/rides/book', { token: tU[14], body: { service: 'taxi' } })
      check('C4 nothing due → not blocked', b.j.code !== 'UNPAID_RIDE', S(b))
    }

    // ════ C5: a driver cancel before the trip re-dispatches the ride ════
    if (on('c5')) {
      await C('drivers').updateMany({ _id: { $in: D } }, { $set: { isOnline: false } })
      await at(5, SPOT, 0, { isOnline: true }); await at(7, north(50), 0, { isOnline: true })
      const R = await mkRide({ riderId: U[5], driverId: D[5], driverName: 'QA S2 Driver 5', driverPhone: PH(105), createdAt: new Date(Date.now() - 20 * 60000), predictedEtaMin: 4 })
      const before = Number((await drvRow(5)).dispatchStats?.cancels || 0)
      let r = await call('POST', `/rides/${R}/cancel`, { token: tD[5], body: { reason: 'flat tyre' } })
      let row = await ride(R)
      check('C5 driver cancel (accepted) → 200 {success, reassigned:true, fee 0}', r.s === 200 && r.j.success === true && r.j.reassigned === true && r.j.cancellationFee === 0, S(r))
      check('C5 … ride pending, driver fields gone, driver in rejectedBy', row.status === 'pending' && !row.driverId && !row.driverName && !row.driverPhone && (row.rejectedBy || []).includes(String(D[5])) && !row.acceptedAt && !row.predictedEtaMin, S({ s: row.status, d: row.driverId, n: row.driverName, rb: row.rejectedBy }))
      check('C5 … reassignCount 1, driverCancels {driverId, at, reason, by driver}', row.reassignCount === 1 && row.driverCancels?.[0]?.driverId === String(D[5]) && row.driverCancels[0].reason === 'flat tyre' && row.driverCancels[0].by === 'driver' && row.driverCancels[0].fromStatus === 'accepted' && !!row.driverCancels[0].at && !!row.redispatchedAt, S(row.driverCancels))
      check('C5 … counted once on the driver (cancels +1)', Number((await drvRow(5)).dispatchStats?.cancels || 0) === before + 1, S((await drvRow(5)).dispatchStats))
      check('C5 … offered to another driver at once', String(row.offeredTo || '') === String(D[7]), S({ o: row.offeredTo }))
      r = await call('POST', `/rides/${R}/cancel`, { token: tD[5], body: { reason: 'flat tyre' } })
      check('C5 repeat of the same cancel → 200 alreadyCancelled', r.s === 200 && r.j.alreadyCancelled === true, S(r))
      await cron('driverCancels')
      check('C5 cron backstop does not count it twice', Number((await drvRow(5)).dispatchStats?.cancels || 0) === before + 1)
      r = await call('GET', `/rides/${R}`, { token: tU[5] })
      check('C5 rider GET /rides/:id → pending + reassigned:true', r.s === 200 && r.j.status === 'pending' && r.j.reassigned === true, S({ s: r.j.status, re: r.j.reassigned }))
      r = await call('GET', '/rides/active', { token: tU[5] })
      check('C5 rider /rides/active → reassigned:true', r.j.ride?.reassigned === true && r.j.ride?.searching === true, S(r.j.ride))
      let f = await call('GET', '/rides/driver/pending', { token: tD[7] })
      check('C5 another driver sees it in the feed (booked 20 min ago)', f.s === 200 && (f.j.rides || []).some(x => String(x._id || x.id) === String(R)), S({ s: f.s, n: (f.j.rides || []).length, j: f.j.reason || f.j.error }))
      f = await call('GET', '/rides/driver/pending', { token: tD[5] })
      check('C5 the driver who cancelled does not', !(f.j.rides || []).some(x => String(x._id || x.id) === String(R)), S((f.j.rides || []).map(x => x._id)))
      r = await call('POST', `/rides/${R}/accept`, { token: tD[5] })
      check('C5 the driver who cancelled cannot take it back', r.s !== 200 && !(await ride(R)).driverId, S(r))
      // No driver found: the 3-minute wait counts from the re-dispatch
      r = await call('GET', `/rides/${R}`, { token: tU[5] })
      check('C5 not closed "No driver found" right after (booked 20 min ago)', r.j.status === 'pending', S(r.j.status))
      await C('rides').updateOne({ _id: R }, { $set: { redispatchedAt: new Date(Date.now() - 4 * 60000) } })
      r = await call('GET', `/rides/${R}`, { token: tU[5] })
      row = await ride(R)
      check('C5 nobody 3 min after the re-dispatch → normal system close', row.status === 'cancelled' && row.cancelledBy === 'system', S({ s: row.status, b: row.cancelledBy }))
      // 4th time → normal driver cancel
      const R3 = await mkRide({ riderId: U[5], driverId: D[6], reassignCount: 3 })
      const b6 = Number((await drvRow(6)).dispatchStats?.cancels || 0)
      r = await call('POST', `/rides/${R3}/cancel`, { token: tD[6], body: { reason: 'too far' } })
      row = await ride(R3)
      check('C5 reassignCount 3 → normal cancel (cancelledBy driver)', r.s === 200 && !r.j.reassigned && row.status === 'cancelled' && row.cancelledBy === 'driver', S({ r: r.j, s: row.status }))
      await cron('driverCancels')
      check('C5 … and counted the old way, once (penalty identical)', Number((await drvRow(6)).dispatchStats?.cancels || 0) === b6 + 1, S((await drvRow(6)).dispatchStats))
      // scheduled + prepaid stays
      const due = new Date(Date.now() + 5 * 3600e3)
      const RP = await mkRide({ riderId: U[5], driverId: D[8], service: 'outstation', paymentMode: 'wallet', paymentStatus: 'pending', prepaidAmount: 300, prepaidVia: 'wallet', departureAt: due, dispatchActivatedAt: new Date() })
      r = await call('POST', `/rides/${RP}/cancel`, { token: tD[8], body: { reason: 'sick' } })
      row = await ride(RP)
      check('C5 booked for later: back to scheduled dispatch, time kept', r.j.reassigned === true && row.status === 'pending' && new Date(row.departureAt).getTime() === due.getTime() && row.dispatchActivatedAt === null && !row.offeredTo, S({ s: row.status, da: row.dispatchActivatedAt, o: row.offeredTo }))
      check('C5 prepaid money stays on the ride (no refund)', row.prepaidAmount === 300 && row.refundPending !== true && (await C('wallettransactions').countDocuments({ userId: U[5] })) === 0, S({ p: row.prepaidAmount, rp: row.refundPending }))
      // switch off
      await setSettings({ dispatch: { redispatchOnDriverCancel: false } })
      const RO = await mkRide({ riderId: U[5], driverId: D[10] })
      r = await call('POST', `/rides/${RO}/cancel`, { token: tD[10], body: { reason: 'x' } })
      check('C5 switch off → normal cancel', !r.j.reassigned && (await ride(RO)).status === 'cancelled', S(r.j))
      await setSettings({ dispatch: { redispatchOnDriverCancel: true } })
      // a paid split share → normal cancel (the money went to this driver)
      const RSP = await mkRide({ riderId: U[5], driverId: D[11], splitCollected: 50, splitRequests: [{ _id: new ObjectId(), name: 'QA', status: 'paid', share: 50, paidBy: U[6], driverCredit: 40, creditedDriverId: D[11] }] })
      r = await call('POST', `/rides/${RSP}/cancel`, { token: tD[11], body: { reason: 'x' } })
      check('C5 paid split share → normal cancel', !r.j.reassigned && (await ride(RSP)).status === 'cancelled', S(r.j))
      // rider cancel unchanged
      const RR = await mkRide({ riderId: U[17], driverId: D[13] })
      r = await call('POST', `/rides/${RR}/cancel`, { token: tU[17], body: { reason: 'changed plans' } })
      check('C5 rider cancel unchanged', r.s === 200 && !r.j.reassigned && (await ride(RR)).status === 'cancelled' && (await ride(RR)).cancelledBy === 'rider', S(r.j))
      // ongoing driver cancel unchanged
      const RG = await mkRide({ riderId: U[17], driverId: D[13], status: 'ongoing', startedAt: new Date() })
      r = await call('POST', `/rides/${RG}/cancel`, { token: tD[13], body: { reason: 'breakdown' } })
      check('C5 driver cancel mid-trip unchanged (cancelled)', !r.j.reassigned && (await ride(RG)).status === 'cancelled', S(r.j))
      // admin
      const cr = await call('GET', '/rides/cancelled', { token: tA })
      check('C5 admin cancelled report counts dropped rides', cr.s === 200 && Number(cr.j.stats?.driverReassigned) >= 2, S(cr.j.stats))
      const dd = await call('GET', `/drivers/${D[5]}`, { token: tA })
      check('C5 admin driver page counts the dropped ride', dd.j.driver?.reassignedCancels === 1, S(dd.j.driver?.reassignedCancels))
      const fl = await call('GET', `/rides?flag=reassigned&search=${RP}`, { token: tA })
      check('C5 admin list filter flag=reassigned', (fl.j.rides || []).some(x => String(x._id) === String(RP)), S((fl.j.rides || []).length))
    }

    // ════ C6: no going offline during a trip ════
    if (on('c6')) {
      await at(12, SPOT, 0, { isOnline: true })
      const R = await mkRide({ riderId: U[0], driverId: D[12], status: 'ongoing', startedAt: new Date() })
      let r = await call('POST', '/auth/driver/online', { token: tD[12], body: { isOnline: false } })
      check('C6 offline during a trip → 409 ACTIVE_RIDE {rideId}', r.s === 409 && r.j.code === 'ACTIVE_RIDE' && r.j.rideId === String(R) && !!r.j.error && (await drvRow(12)).isOnline === true, S(r))
      await C('rides').updateOne({ _id: R }, { $set: { status: 'accepted', scheduledAt: new Date(Date.now() + 5 * 3600e3) } })
      r = await call('POST', '/auth/driver/online', { token: tD[12], body: { isOnline: false } })
      check('C6 a booking accepted for 5 h later does not keep them online', r.s === 200 && (await drvRow(12)).isOnline === false, S(r))
      await C('rides').updateOne({ _id: R }, { $set: { status: 'arrived', scheduledAt: null } })
      r = await call('POST', '/auth/driver/online', { token: tD[12], body: { isOnline: false } })
      check('C6 arrived → 409 too', r.s === 409 && r.j.code === 'ACTIVE_RIDE', S(r))
      await C('rides').updateOne({ _id: R }, { $set: { status: 'completed' } })
      r = await call('POST', '/auth/driver/online', { token: tD[12], body: { isOnline: false } })
      check('C6 no ride → offline works', r.s === 200, S(r))
    }

    // ════ C7: fake GPS ════
    if (on('c7')) {
      await at(14, SPOT, 10 * 60000, { isOnline: true })
      const p1 = north(100)
      let r = await call('POST', '/auth/driver/location', { token: tD[14], body: { lat: p1.lat, lng: p1.lng, mocked: true } })
      let d = await drvRow(14)
      check('C7 mocked ping → 403 MOCK_LOCATION, not stored', r.s === 403 && r.j.code === 'MOCK_LOCATION' && !!r.j.error && d.currentLat === SPOT.lat, S(r))
      check('C7 … counted on the driver', d.mockLocationCount === 1 && !!d.mockLocationAt, S({ c: d.mockLocationCount }))
      r = await call('POST', '/auth/driver/location', { token: tD[14], body: { lat: p1.lat, lng: p1.lng } })
      d = await drvRow(14)
      check('C7 old app (no flag) ping → stored', r.s === 200 && Math.abs(d.currentLat - p1.lat) < 1e-9 && d.mockLocationCount === 1, S(r))
      r = await call('POST', '/auth/driver/location', { token: tD[14], body: { lat: p1.lat, lng: p1.lng, mocked: false } })
      check('C7 mocked:false → fine', r.s === 200, S(r))
      const R = await mkRide({ riderId: U[0], driverId: D[14] })
      await at(14, SPOT)
      r = await call('POST', `/rides/${R}/arrived`, { token: tD[14], body: { lat: SPOT.lat, lng: SPOT.lng, mocked: true } })
      check('C7 arrive mocked → 403', r.s === 403 && r.j.code === 'MOCK_LOCATION' && (await ride(R)).status === 'accepted', S(r))
      r = await call('POST', `/rides/${R}/start`, { token: tD[14], body: { otp: '4321', mocked: true } })
      check('C7 start mocked → 403', r.s === 403 && r.j.code === 'MOCK_LOCATION' && (await ride(R)).status === 'accepted', S(r))
      await C('rides').updateOne({ _id: R }, { $set: { status: 'ongoing', startedAt: new Date() } })
      r = await call('POST', `/rides/${R}/complete`, { token: tD[14], body: { mocked: true, lat: DROP.lat, lng: DROP.lng } })
      check('C7 complete mocked → 403, still ongoing', r.s === 403 && r.j.code === 'MOCK_LOCATION' && (await ride(R)).status === 'ongoing', S(r))
      r = await call('POST', '/auth/driver/online', { token: tD[14], body: { isOnline: true, lat: SPOT.lat, lng: SPOT.lng, mocked: true } })
      check('C7 going online mocked → 403', r.s === 403 && r.j.code === 'MOCK_LOCATION', S(r))
      check('C7 every mocked request counted', (await drvRow(14)).mockLocationCount === 5, S((await drvRow(14)).mockLocationCount))
      await setSettings({ drivers: { blockMockLocation: false } })
      await at(14, SPOT, 10 * 60000)
      r = await call('POST', '/auth/driver/location', { token: tD[14], body: { lat: p1.lat, lng: p1.lng, mocked: true } })
      d = await drvRow(14)
      check('C7 switch off → mocked ping stored, still counted', r.s === 200 && Math.abs(d.currentLat - p1.lat) < 1e-9 && d.mockLocationCount === 6, S(r))
      await setSettings({ drivers: { blockMockLocation: true } })
      const dd = await call('GET', `/drivers/${D[14]}`, { token: tA })
      check('C7 admin driver GET carries the count', dd.j.driver?.mockLocationCount === 6 && !!dd.j.driver?.mockLocationAt)
    }

    // ════ C8: expired documents ════
    if (on('c8')) {
      const ins = docTypes.find(t => t.key === 'insurance')
      check('C8 precondition: insurance type has an expiry', !!ins && ins.needsExpiry === true && ins.isActive !== false)
      const yesterday = new Date(Date.now() + 330 * 60000 - 864e5).toISOString().slice(0, 10)
      const in5 = new Date(Date.now() + 330 * 60000 + 5 * 864e5).toISOString().slice(0, 10)
      await setDrv(9, { documents: fullDocs.map(x => x.type === 'insurance' ? { ...x, expiryDate: yesterday } : x) })
      await setDrv(16, { documents: fullDocs.map(x => x.type === 'insurance' ? { ...x, expiryDate: in5 } : x) })
      let r = await call('POST', '/auth/driver/online', { token: tD[9], body: { isOnline: true, lat: SPOT.lat, lng: SPOT.lng } })
      let d = await drvRow(9)
      check('C8 going online with expired insurance → 409 DOCS_EXPIRED {docs}', r.s === 409 && r.j.code === 'DOCS_EXPIRED' && (r.j.docs || [])[0]?.type === 'insurance' && r.j.docs[0].expiry === yesterday && !!r.j.error && d.isOnline !== true, S(r))
      check('C8 … docsExpired stored on the driver', (d.docsExpired || [])[0]?.type === 'insurance', S(d.docsExpired))
      r = await cron(`docsExpired&driverIds=${D[9]},${D[16]},${D[0]}`)
      check('C8 hourly sweep (forced) runs', r.s === 200 && r.j.docsExpired === 1 && r.j.docReminders === 1, S(r.j))
      const d16 = await drvRow(16)
      const pn = await C('pushnotifications').find({ targetUserId: String(D[16]), source: 'doc_expiry' }).toArray()
      check('C8 7-day reminder for a document expiring in 5 days (in-app row)', (d16.docReminders || []).includes(`insurance:${in5}:7`) && pn.length === 1 && /expires in 7 days|expires/.test(pn[0].title), S({ k: d16.docReminders, n: pn.length }))
      const dn = await call('GET', '/auth/driver/notifications', { token: tD[16] })
      check('C8 the reminder shows in the driver app\'s notification list', dn.s === 200 && (dn.j.notifications || []).some(n => n.type === 'personal' && /insurance|Insurance/.test(n.title + n.body)), S(dn.j))
      check('C8 a valid driver is not touched', !(await drvRow(0)).docsExpired && !(await drvRow(0)).docReminders)
      r = await cron(`docsExpired&driverIds=${D[16]}`)
      check('C8 the same reminder is not sent twice', (await C('pushnotifications').countDocuments({ targetUserId: String(D[16]), source: 'doc_expiry' })) === 1 && r.j.docReminders === 0, S(r.j))
      const nl = await call('GET', '/notifications', { token: tA })
      check('C8 reminders stay out of the admin broadcast list', nl.s === 200 && !(nl.j.notifications || nl.j || []).some?.(x => x.source === 'doc_expiry'), S(nl.s))
      // dispatch skips
      await at(9, SPOT, 0, { isOnline: true })
      const P = await mkRide({ riderId: U[0], driverId: null, status: 'pending', acceptedAt: null })
      r = await call('POST', `/rides/${P}/accept`, { token: tD[9] })
      check('C8 accept with an expired document → 403 DOCS_EXPIRED', r.s === 403 && r.j.code === 'DOCS_EXPIRED' && !(await ride(P)).driverId, S(r))
      await setSettings({ drivers: { blockOnExpiredDocs: false } })
      await setDrv(9, { isOnline: false })
      r = await call('POST', '/auth/driver/online', { token: tD[9], body: { isOnline: true, lat: SPOT.lat, lng: SPOT.lng } })
      check('C8 switch off → online works', r.s === 200 && (await drvRow(9)).isOnline === true, S(r))
      await setSettings({ drivers: { blockOnExpiredDocs: true } })
      // renewed → cleared
      await setDrv(9, { documents: fullDocs, isOnline: false })
      r = await call('POST', '/auth/driver/online', { token: tD[9], body: { isOnline: true, lat: SPOT.lat, lng: SPOT.lng } })
      check('C8 renewed document → online, docsExpired cleared', r.s === 200 && !(await drvRow(9)).docsExpired, S(r))
      await C('rides').updateOne({ _id: P }, { $set: { status: 'cancelled' } })
    }

    // ════ C9: cash-not-paid report ════
    if (on('c9')) {
      const wD = (await drvRow(17)).walletBalance, wU = (await C('users').findOne({ _id: U[16] })).walletBalance
      const R = await mkRide({ riderId: U[16], driverId: D[17], status: 'completed', paymentMode: 'cash', completedAt: new Date(), amountDue: 120 })
      let r = await call('POST', `/rides/${R}/cash-not-paid`, { token: tD[17], body: { note: 'ran off' } })
      const t = r.j.ticketId ? await C('supporttickets').findOne({ _id: new ObjectId(String(r.j.ticketId)) }) : null
      if (t) madeTickets.push(t._id)
      check('C9 report → {ok:true, ticketId}', r.s === 200 && r.j.ok === true && !!r.j.ticketId, S(r))
      check('C9 … ticket: cash_not_paid, ride, driver, rider', t?.category === 'cash_not_paid' && String(t.rideId) === String(R) && String(t.driverId) === String(D[17]) && String(t.userId) === String(U[16]) && t.role === 'driver', S(t))
      const row = await ride(R)
      check('C9 … ride.cashDispute {at, status open}', row.cashDispute?.status === 'open' && !!row.cashDispute.at && row.cashDispute.ticketId === r.j.ticketId, S(row.cashDispute))
      r = await call('POST', `/rides/${R}/cash-not-paid`, { token: tD[17] })
      check('C9 second call → {ok:true, already:true}, one ticket', r.s === 200 && r.j.already === true && (await C('supporttickets').countDocuments({ rideId: R })) === 1, S(r))
      check('C9 no money moved', (await drvRow(17)).walletBalance === wD && (await C('users').findOne({ _id: U[16] })).walletBalance === wU)
      const RO = await mkRide({ riderId: U[16], driverId: D[17], status: 'completed', paymentMode: 'online', completedAt: new Date() })
      r = await call('POST', `/rides/${RO}/cash-not-paid`, { token: tD[17] })
      check('C9 online ride → 409 NOT_CASH_RIDE', r.s === 409 && r.j.code === 'NOT_CASH_RIDE', S(r))
      const RL = await mkRide({ riderId: U[16], driverId: D[17], status: 'completed', paymentMode: 'cash', completedAt: new Date(Date.now() - 49 * 3600e3) })
      r = await call('POST', `/rides/${RL}/cash-not-paid`, { token: tD[17] })
      check('C9 after 48 h → 409 TOO_LATE', r.s === 409 && r.j.code === 'TOO_LATE', S(r))
      const RG = await mkRide({ riderId: U[16], driverId: D[17], status: 'ongoing' })
      r = await call('POST', `/rides/${RG}/cash-not-paid`, { token: tD[17] })
      check('C9 not completed → 409 NOT_COMPLETED', r.s === 409 && r.j.code === 'NOT_COMPLETED', S(r))
      r = await call('POST', `/rides/${R}/cash-not-paid`, { token: tD[16] })
      check('C9 another driver → 403 NOT_PARTICIPANT', r.s === 403 && r.j.code === 'NOT_PARTICIPANT', S(r))
      const fl = await call('GET', `/rides?flag=cashDispute&search=${R}`, { token: tA })
      check('C9 admin list filter flag=cashDispute', (fl.j.rides || []).some(x => String(x._id) === String(R)))
    }

    // ════ C10: rider push token + pushes ════
    if (on('c10')) {
      let r = await call('POST', '/auth/user/fcm-token', { token: tU[0], body: { token: 'qa-s2-fcm-token', platform: 'ios' } })
      let u = await C('users').findOne({ _id: U[0] })
      check('C10 rider token saved with platform', r.s === 200 && u.fcmToken === 'qa-s2-fcm-token' && u.fcmPlatform === 'ios', S({ r: r.j, u: [u.fcmToken, u.fcmPlatform] }))
      r = await call('POST', '/auth/user/fcm-token', { token: tU[0], body: { platform: 'android' } })
      check('C10 no token → 400 TOKEN_REQUIRED', r.s === 400 && r.j.code === 'TOKEN_REQUIRED', S(r))
      r = await call('POST', '/auth/user/fcm-token', { body: { token: 'x' } })
      check('C10 no auth → 401', r.s === 401, S(r))
      r = await call('POST', '/auth/user/fcm-token', { token: tD[0], body: { token: 'x' } })
      check('C10 a driver token is not a rider', r.s === 401 || r.s === 403, S(r))
      const src = f => fs.readFileSync(ROOT + f, 'utf8')
      check('C10 pushes: started, completed, reassigned, accepted, arrived, cancelled, chat', /type: 'ride_started'/.test(src('app/api/rides/[id]/start/route.ts'))
        && /type: 'ride_completed'/.test(src('app/api/rides/[id]/complete/route.ts')) && /type: 'ride_reassigned'/.test(src('lib/redispatch.ts'))
        && /type: 'ride_accepted'/.test(src('app/api/rides/[id]/accept/route.ts')) && /type: 'driver_arrived'/.test(src('app/api/rides/[id]/arrived/route.ts'))
        && /pushToUserAsync/.test(src('app/api/rides/[id]/cancel/route.ts')) && /pushTo/.test(src('lib/ride-chat.ts')))
    }

    // ════ C11: device ids ════
    if (on('c11')) {
      // OTP sign-in stores the header
      await otpRow(PH(2), 'user', '246813')
      let r = await call('POST', '/auth/user/verify-otp', { headers: { 'x-device-id': 'qa-s2-dev-V' }, body: { phone: PH(2), otp: '246813' } })
      check('C11 verify-otp stores x-device-id', r.s === 200 && ((await C('users').findOne({ _id: U[2] })).deviceIds || []).includes('qa-s2-dev-V'), S(r.j.error))
      // at most 5, newest last
      for (let i = 1; i <= 7; i++) await call('POST', '/rides/book', { token: tU[7], headers: { 'x-device-id': `qa-s2-d${i}` }, body: { service: 'taxi' } })
      await call('POST', '/rides/book', { token: tU[7], headers: { 'x-device-id': 'qa-s2-d7' }, body: { service: 'taxi' } })
      const ids = (await C('users').findOne({ _id: U[7] })).deviceIds || []
      check('C11 booking stores ids: 5 distinct, newest last', S(ids) === S(['qa-s2-d3', 'qa-s2-d4', 'qa-s2-d5', 'qa-s2-d6', 'qa-s2-d7']), S(ids))
      await call('POST', '/rides/book', { token: tU[7], headers: { 'x-device-id': 'bad id with spaces' }, body: { service: 'taxi' } })
      check('C11 a malformed id is ignored', !((await C('users').findOne({ _id: U[7] })).deviceIds || []).includes('bad id with spaces'))
      // referral
      await C('users').updateOne({ _id: U[10] }, { $set: { referralCode: `QAS2R${RUN.slice(-5).toUpperCase()}` } })
      const code = `QAS2R${RUN.slice(-5).toUpperCase()}`
      await C('users').updateOne({ _id: U[11] }, { $set: { deviceIds: ['qa-s2-dev-R'], referredBy: U[10] } })
      r = await call('POST', '/auth/user/register', { token: tU[12], headers: { 'x-device-id': 'qa-s2-dev-R' }, body: { name: 'QA S2 New', referralCode: code } })
      let u12 = await C('users').findOne({ _id: U[12] })
      check('C11 referral from a phone that already used one → 409 DEVICE_ALREADY_USED', r.s === 409 && r.j.code === 'DEVICE_ALREADY_USED' && !!r.j.error && !u12.referredBy && u12.name === 'QA S2 Rider 12', S(r))
      r = await call('POST', '/auth/user/register', { token: tU[12], headers: { 'x-device-id': 'qa-s2-dev-R2' }, body: { name: 'QA S2 New', referralCode: code } })
      check('C11 another phone → referral linked', r.s === 200 && String((await C('users').findOne({ _id: U[12] })).referredBy) === String(U[10]), S(r))
      r = await call('POST', '/auth/user/register', { token: tU[13], body: { name: 'QA S2 Old app', referralCode: code } })
      check('C11 no header (old app) → never blocked', r.s === 200 && String((await C('users').findOne({ _id: U[13] })).referredBy) === String(U[10]), S(r))
      await C('users').updateOne({ _id: U[13] }, { $set: { referredBy: null } })
      r = await call('POST', '/auth/user/register', { token: tU[13], headers: { 'x-device-id': 'qa-s2-dev-R' }, body: { name: 'QA S2 x', referralCode: 'NOSUCHCODE1' } })
      check('C11 an unknown code is not refused (nothing would link)', r.s === 200, S(r))
      await setSettings({ fraud: { deviceChecks: false } })
      r = await call('POST', '/auth/user/register', { token: tU[13], headers: { 'x-device-id': 'qa-s2-dev-R' }, body: { name: 'QA S2 x', referralCode: code } })
      check('C11 switch off → allowed', r.s === 200, S(r))
      await setSettings({ fraud: { deviceChecks: true } })
      // coupon
      const PC = `QAS2C${RUN.slice(-5).toUpperCase()}`, PC2 = `QAS2M${RUN.slice(-5).toUpperCase()}`
      const p1 = new ObjectId(), p2 = new ObjectId(); madePromos.push(p1, p2)
      await C('promocodes').insertMany([
        { _id: p1, code: PC, type: 'flat', value: 20, isActive: true, perRiderLimit: 1, usedCount: 0, createdAt: now },
        { _id: p2, code: PC2, type: 'flat', value: 20, isActive: true, perRiderLimit: 3, usedCount: 0, createdAt: now },
      ])
      await C('users').updateOne({ _id: U[9] }, { $set: { deviceIds: ['qa-s2-dev-C'], walletRechargeRefs: [`coupon:${PC}`, `coupon:${PC2}`] } })
      r = await call('POST', '/promos/preview', { token: tU[8], headers: { 'x-device-id': 'qa-s2-dev-C' }, body: { code: PC, service: 'taxi', fare: 200 } })
      check('C11 preview: once-per-rider coupon used on this phone → valid:false, reasonCode', r.s === 200 && r.j.valid === false && r.j.reasonCode === 'DEVICE_ALREADY_USED' && !!r.j.reason, S(r.j))
      r = await call('POST', '/promos/preview', { token: tU[8], body: { code: PC, service: 'taxi', fare: 200 } })
      check('C11 preview without the header → valid', r.j.valid === true && r.j.discount === 20, S(r.j))
      r = await call('POST', '/promos/preview', { token: tU[8], headers: { 'x-device-id': 'qa-s2-dev-C' }, body: { code: PC2, service: 'taxi', fare: 200 } })
      check('C11 a multi-use coupon is not limited per phone', r.j.valid === true, S(r.j))
      const q = await estimate()
      r = await bookRJ(tU[8], q, { couponCode: PC }, { 'x-device-id': 'qa-s2-dev-C' })
      keepBooked(r)
      check('C11 booking with that coupon on that phone → 409 DEVICE_ALREADY_USED', r.s === 409 && r.j.code === 'DEVICE_ALREADY_USED' && !!r.j.error, S(r))
      check('C11 … nothing redeemed', !((await C('users').findOne({ _id: U[8] })).walletRechargeRefs || []).includes(`coupon:${PC}`) && (await C('promocodes').findOne({ _id: p1 })).usedCount === 0)
      r = await bookRJ(tU[8], q, { couponCode: PC })
      const BK = keepBooked(r)
      check('C11 same booking without the header (old app) → booked with the coupon', r.s === 200 && r.j.success === true && r.j.ride?.couponDiscount === 20, S(r))
      if (BK) await C('rides').updateOne({ _id: BK }, { $set: { status: 'cancelled' } })
    }

    // ════ C12: token lifetime ════
    if (on('c12')) {
      await otpRow(PH(15), 'user', '135792')
      let r = await call('POST', '/auth/user/verify-otp', { body: { phone: PH(15), otp: '135792' } })
      let p = r.j.token ? jwt.decode(r.j.token) : {}
      check('C12 rider sign-in token: 30 days, authAt', r.s === 200 && p.exp - p.iat === 30 * 86400 && Math.abs(p.authAt - p.iat) <= 2, S(p))
      await otpRow(PH(115), 'driver', '135793')
      r = await call('POST', '/auth/driver/verify-otp', { body: { phone: PH(115), otp: '135793' } })
      p = r.j.token ? jwt.decode(r.j.token) : {}
      const ck = r.headers.get('set-cookie') || ''
      check('C12 driver sign-in token: 30 days, authAt, cookie 30 days', r.s === 200 && p.exp - p.iat === 30 * 86400 && !!p.authAt && /Max-Age=2592000/i.test(ck), S({ p, ck: ck.slice(0, 120) }))
      const nowS = Math.floor(Date.now() / 1000)
      const mk = (iatAgo, authAgo) => jwt.sign({ id: String(U[15]), phone: PH(15), type: 'user', tv: 0, iat: nowS - iatAgo, ...(authAgo != null ? { authAt: nowS - authAgo } : {}) }, secret, { expiresIn: '30d' })
      r = await call('POST', '/auth/refresh', { token: mk(2 * 86400, 2 * 86400) })
      p = r.j.token ? jwt.decode(r.j.token) : {}
      check('C12 refresh: new 30-day token, authAt carried', r.s === 200 && Math.abs(p.exp - nowS - 30 * 86400) <= 5 && p.authAt === nowS - 2 * 86400 && r.j.expiresIn === 30 * 86400, S({ s: r.s, p, e: r.j.expiresIn }))
      r = await call('POST', '/auth/refresh', { token: mk(2 * 86400, 170 * 86400) })
      p = r.j.token ? jwt.decode(r.j.token) : {}
      check('C12 refresh near 180 days: expiry capped at authAt + 180 d', r.s === 200 && Math.abs(p.exp - (nowS - 170 * 86400 + 180 * 86400)) <= 5 && r.j.expiresIn < 11 * 86400, S({ s: r.s, e: r.j.expiresIn }))
      r = await call('POST', '/auth/refresh', { token: mk(2 * 86400, 181 * 86400) })
      check('C12 past 180 days → 401 SESSION_EXPIRED', r.s === 401 && r.j.code === 'SESSION_EXPIRED' && !!r.j.error, S(r))
      r = await call('POST', '/auth/refresh', { token: mk(2 * 86400, null) })
      p = r.j.token ? jwt.decode(r.j.token) : {}
      check('C12 old token without authAt → counts from iat, carried', r.s === 200 && p.authAt === nowS - 2 * 86400, S({ s: r.s, p }))
      r = await call('POST', '/auth/refresh', { token: mk(3600, 3600) })
      check('C12 a fresh token is still TOO_EARLY', r.s === 409 && r.j.code === 'TOO_EARLY', S(r))
    }

    // ════ C13: internal fields hidden from riders ════
    if (on('c13')) {
      const R = await mkRide({ riderId: U[4], driverId: D[4], status: 'completed', completedAt: new Date(), commissionAmount: 20, commissionPercent: 20, driverEarning: 80,
        settleFig: { fare: 100 }, rejectedBy: ['x'], offeredHistory: ['y'], driverCancels: [{ driverId: String(D[5]), at: new Date(), reason: 'r', by: 'driver', noted: true }],
        pendingCommission: 0, fareBreakdown: { baseFare: 60, distanceCharge: 40, commission: 20 }, franchiseShare: { amount: 1 } })
      let r = await call('GET', `/rides/${R}`, { token: tU[4] })
      const leaked = ['commissionAmount', 'commissionPercent', 'driverEarning', 'settleFig', 'rejectedBy', 'offeredHistory', 'driverCancels', 'pendingCommission', 'franchiseShare'].filter(k => k in r.j)
      check('C13 rider GET /rides/:id strips internal fields', r.s === 200 && !leaked.length && !('commission' in (r.j.fareBreakdown || {})) && r.j.fareBreakdown?.baseFare === 60 && r.j.totalFare === 100, S({ leaked, fb: r.j.fareBreakdown }))
      r = await call('GET', '/rides/user', { token: tU[4] })
      const it = (r.j.rides || []).find(x => String(x._id) === String(R)) || {}
      check('C13 rider /rides/user strips them too', r.s === 200 && !('commissionAmount' in it) && !('driverEarning' in it) && !('driverCancels' in it) && !('commission' in (it.fareBreakdown || {})) && it.totalFare === 100, S(Object.keys(it)))
      r = await call('GET', `/rides/${R}/admin`, { token: tA })
      const ar = r.j.ride || r.j
      check('C13 admin still sees them', r.s === 200 && ar.commissionAmount === 20 && (ar.driverCancels || []).length === 1, S({ s: r.s, k: Object.keys(r.j).slice(0, 8) }))
      r = await call('GET', `/rides/${R}`, { token: tD[4] })
      check('C13 the driver still sees their earning (not the cancel log)', r.s === 200 && r.j.driverEarning === 80 && !('driverCancels' in r.j), S({ s: r.s, e: r.j.driverEarning }))
    }

    // ════ RF: refund credit claimed atomically ════
    if (on('rf')) {
      const R = await mkRide({ riderId: U[18], driverId: null, status: 'pending', acceptedAt: null, service: 'outstation', paymentMode: 'wallet', prepaidAmount: 250.37, prepaidVia: 'wallet', departureAt: new Date(Date.now() + 864e5) })
      await C('users').updateOne({ _id: U[18] }, { $set: { walletBalance: 10 } })
      let r = await call('POST', `/rides/${R}/cancel`, { token: tU[18], body: { reason: 'plans changed' } })
      let u = await C('users').findOne({ _id: U[18] })
      let rows = await C('wallettransactions').find({ ref: `refund:${R}:prepaid` }).toArray()
      check('RF cancel refunds 250.37 once (exact amount)', r.s === 200 && u.walletBalance === 260.37 && rows.length === 1 && rows[0].amount === 250.37 && rows[0].balanceAfter === 260.37 && rows[0].source === 'refund', S({ b: u.walletBalance, rows }))
      check('RF … claim recorded on the account', (u.walletRechargeRefs || []).includes(`refund:${R}:prepaid`))
      // retry of a finished refund pays nothing
      await C('rides').updateOne({ _id: R }, { $set: { refundPending: true }, $unset: { refundLeaseAt: 1, refundNextAt: 1 } })
      await cron('expired')
      u = await C('users').findOne({ _id: U[18] })
      check('RF retry after it finished → no second credit', u.walletBalance === 260.37 && (await C('wallettransactions').countDocuments({ ref: `refund:${R}:prepaid` })) === 1, S(u.walletBalance))
      // crash between the credit and the ledger row: claim + money in, row missing
      const R2 = await mkRide({ riderId: U[19], driverId: null, status: 'cancelled', cancelledBy: 'rider', cancelledFromStatus: 'pending', refundPending: true, acceptedAt: null,
        service: 'outstation', paymentMode: 'wallet', prepaidAmount: 99.99, prepaidVia: 'wallet', departureAt: new Date(Date.now() + 864e5) })
      await C('users').updateOne({ _id: U[19] }, { $set: { walletBalance: 99.99, walletRechargeRefs: [`refund:${R2}:prepaid`] } })
      await cron('expired')
      u = await C('users').findOne({ _id: U[19] })
      rows = await C('wallettransactions').find({ ref: `refund:${R2}:prepaid` }).toArray()
      check('RF crash after the credit: retry writes the missing row, never credits again', u.walletBalance === 99.99 && rows.length === 1 && rows[0].amount === 99.99 && rows[0].balanceAfter === 99.99 && (await ride(R2)).refundPending === false, S({ b: u.walletBalance, rows, rp: (await ride(R2)).refundPending }))
    }

    // ════ UI: admin pages render and carry the new controls ════
    if (on('ui')) {
      const cookie = `admin_token=${tA}`
      const R = await mkRide({ riderId: U[0], driverId: D[0], status: 'completed', faceCheckFlag: { reason: 'no_response', at: new Date() }, endedAwayFromDrop: { distanceM: 1500, lat: 1, lng: 2 }, cashDispute: { at: new Date(), status: 'open' }, reassignCount: 1, driverCancels: [{ driverId: String(D[1]), at: new Date(), reason: 'x', by: 'driver', noted: true }] })
      for (const p of ['/settings/driver-app', '/rides', `/rides/${R}`, `/drivers/${D[0]}`, '/rides/cancelled']) {
        const r = await fetch(BASE + p, { headers: { Cookie: cookie }, redirect: 'manual' })
        check(`UI ${p} renders`, r.status === 200, String(r.status))
      }
      const src = f => fs.readFileSync(ROOT + f, 'utf8')
      check('UI settings: Trip Safety tab with the 5 switches + gap', /'Trip Safety'/.test(src('app/(dashboard)/settings/driver-app/page.tsx')) && ['enforceAtStart', 'redispatchOnDriverCancel', 'blockMockLocation', 'blockOnExpiredDocs', 'deviceChecks', 'minGapMinutes'].every(k => src('app/(dashboard)/settings/driver-app/page.tsx').includes(k)))
      const rp = src('app/(dashboard)/rides/[id]/page.tsx')
      check('UI ride page shows faceCheckFlag, endedAwayFromDrop, cashDispute, driverCancels, reassignCount', ['faceCheckFlag', 'endedAwayFromDrop', 'cashDispute', 'driverCancels', 'reassignCount'].every(k => rp.includes(k)))
      check('UI driver page shows mock GPS, expired docs, dropped rides', ['mockLocationCount', 'mockLocationAt', 'docsExpired', 'reassignedCancels'].every(k => src('app/(dashboard)/drivers/[id]/page.tsx').includes(k)))
      check('UI rides list has the flag filter', /flagFilter/.test(src('app/(dashboard)/rides/page.tsx')))
    }
  } catch (e) {
    check('no crash', false, e.stack || String(e))
  } finally {
    // ── cleanup ──
    const allU = U, allD = D
    const extraDrivers = (await C('drivers').find({ phone: { $regex: '^90032' } }).project({ _id: 1 }).toArray()).map(d => d._id)
    const dIds = [...allD, ...extraDrivers]
    const rideIds = (await C('rides').find({ $or: [{ _id: { $in: madeRides } }, { riderId: { $in: allU } }, { driverId: { $in: dIds } }] }).project({ _id: 1 }).toArray()).map(r => r._id)
    await C('supporttickets').deleteMany({ $or: [{ _id: { $in: madeTickets } }, { rideId: { $in: rideIds } }, { userId: { $in: allU } }, { driverId: { $in: dIds } }] })
    await C('rides').deleteMany({ _id: { $in: rideIds } })
    await C('faceverifications').deleteMany({ driverId: { $in: [...dIds, ...dIds.map(String)] } })
    await C('transactions').deleteMany({ $or: [{ driverId: { $in: dIds } }, { driverId: { $in: dIds.map(String) } }, { rideId: { $in: rideIds } }] })
    await C('wallettransactions').deleteMany({ $or: [{ userId: { $in: allU } }, { userId: { $in: allU.map(String) } }, { ref: { $regex: rideIds.length ? rideIds.map(String).join('|') : '^$qa-none' } }] })
    await C('pushnotifications').deleteMany({ targetUserId: { $in: [...allU, ...dIds].map(String) } })
    await C('promocodes').deleteMany({ _id: { $in: madePromos } })
    await C('otps').deleteMany({ phone: { $regex: '^90032' } })
    await C('otpsendlogs').deleteMany({ phone: { $regex: '^90032' } })
    await C('users').deleteMany({ $or: [{ _id: { $in: allU } }, { phone: { $regex: '^90032' } }] })
    await C('drivers').deleteMany({ $or: [{ _id: { $in: dIds } }, { phone: { $regex: '^90032' } }] })
    await C('admins').deleteMany({ _id: ADM })
    await C('adminaudits').deleteMany({ $or: [{ email: ADM_EMAIL }, { adminId: String(ADM) }, { adminId: ADM }] })
    await C('ratelimits').deleteMany({ _id: { $regex: `10\\.97\\.|${[...allU, ...dIds].map(String).join('|')}|${ADM}|90032` } }).catch(() => {})
    await C('settings').replaceOne({ _id: settingsBefore._id }, settingsBefore)
    if (md5(fs.readFileSync(ROOT + 'data/settings.json')) !== md5(fileBefore)) fs.writeFileSync(ROOT + 'data/settings.json', fileBefore)
    check('cleanup: data/settings.json unchanged', md5(fs.readFileSync(ROOT + 'data/settings.json')) === md5(fileBefore))
    // settings cache: one harmless save drops it, then the stored doc is put back again
    await call('POST', '/settings', { token: tA, headers: PWD, body: { fraud: { deviceChecks: true } } }).catch(() => {})
    await C('settings').replaceOne({ _id: settingsBefore._id }, settingsBefore)
    await C('admins').deleteMany({ _id: ADM })
    await C('adminaudits').deleteMany({ $or: [{ email: ADM_EMAIL }, { adminId: String(ADM) }, { adminId: ADM }] })
    await mc.close()
    console.log(`\n${pass} passed, ${fail} failed`)
    if (fails.length) console.log('FAILED: ' + fails.join(' | '))
    process.exit(fail ? 1 : 0)
  }
})()
