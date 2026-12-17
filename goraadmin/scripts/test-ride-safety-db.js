// LOCAL ONLY — RideCheck + auto-share against the LOCAL Mongo of .env.local,
// through the real lib code (lib/ride-check, lib/trip-share, lib/ride-view,
// lib/safety-settings) loaded with jiti — no `next dev` needed. Throwaway rows
// (phones 90077xxxxx) are removed at the end, pass or fail. Never sends an SMS
// or a push: NODE_ENV is not production (lib/trip-share stubs), and the test
// rider / driver have no device token.
//
//   node scripts/test-ride-safety-db.js
const fs = require('fs'), path = require('path')
const ROOT = path.join(__dirname, '..')
const env = fs.readFileSync(path.join(ROOT, '.env.local'), 'utf8')
const envVal = k => (env.split(/\r?\n/).find(l => l.startsWith(k + '=')) || '').slice(k.length + 1).trim().replace(/^["']|["']$/g, '')
const MONGO = envVal('MONGODB_URI') || 'mongodb://localhost:27017/goraadmin'
if (!/^mongodb:\/\/(localhost|127\.0\.0\.1)/.test(MONGO)) { console.error('Refusing to run against a non-local MongoDB'); process.exit(2) }
if (process.env.NODE_ENV === 'production') { console.error('Refusing to run with NODE_ENV=production'); process.exit(2) }
process.env.MONGODB_URI = MONGO
const jiti = require('jiti')(__filename, { alias: { '@': ROOT }, interopDefault: true, cache: false })

let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 300) } catch { return String(o) } }
const MIN = 60_000
const north = (p, m) => ({ lat: p.lat + m / 111_195, lng: p.lng })

async function main() {
  const mongoose = jiti('mongoose')
  const { connectDB } = jiti('@/lib/mongodb')
  await connectDB()
  const Ride = jiti('@/models/Ride'), User = jiti('@/models/User'), Driver = jiti('@/models/Driver')
  const SOSContact = jiti('@/models/SOSContact'), SupportTicket = jiti('@/models/SupportTicket'), TripShareLog = jiti('@/models/TripShareLog')
  const RC = jiti('@/lib/ride-check'), TS = jiti('@/lib/trip-share'), RV = jiti('@/lib/ride-view')
  const { cleanSafetySections, safetyFrom } = jiti('@/lib/safety-settings')
  const { pendingCheckFor } = jiti('@/lib/ride-safety-rules')

  const PH = { rider: '9007700001', contactUser: '9007700002', driver: '9007700003', contact2: '9007700004', demo: '9007700005', lonely: '9007700006' }
  const taken = await User.countDocuments({ phone: { $in: Object.values(PH) } }) + await Driver.countDocuments({ phone: PH.driver })
  if (taken) throw new Error('phones 90077000xx are in use in this DB — not touching them')

  const oid = () => new mongoose.Types.ObjectId()
  const ids = { rider: oid(), contactUser: oid(), driver: oid(), demo: oid(), lonely: oid() }
  const rides = []
  const cleanup = async () => {
    const rideIds = rides.map(r => r._id)
    await Promise.all([
      User.collection.deleteMany({ _id: { $in: [ids.rider, ids.contactUser, ids.demo, ids.lonely] } }),
      Driver.collection.deleteMany({ _id: ids.driver }),
      Ride.collection.deleteMany({ _id: { $in: rideIds } }),
      SOSContact.collection.deleteMany({ ownerId: { $in: [String(ids.rider), String(ids.demo), String(ids.lonely)] } }),
      SupportTicket.collection.deleteMany({ rideId: { $in: rideIds } }),
      TripShareLog.collection.deleteMany({ rideId: { $in: rideIds } }),
    ])
  }

  try {
    const now0 = new Date()
    await User.collection.insertMany([
      { _id: ids.rider, name: 'Asha Test', phone: PH.rider, status: 'active', autoShareRides: 'always', createdAt: now0 },
      { _id: ids.contactUser, name: 'Contact Test', phone: PH.contactUser, status: 'active', fcmToken: 'test-token-not-real', createdAt: now0 },
      { _id: ids.demo, name: 'Demo Test', phone: PH.demo, status: 'active', isDemo: true, autoShareRides: 'always', createdAt: now0 },
      { _id: ids.lonely, name: 'Lonely Test', phone: PH.lonely, status: 'active', autoShareRides: 'always', createdAt: now0 },
    ])
    await SOSContact.collection.insertMany([
      { name: 'Contact Test', phone: PH.contactUser, addedBy: 'user', ownerId: String(ids.rider), isActive: true, createdAt: now0 },
      { name: 'Other', phone: PH.contact2, addedBy: 'user', ownerId: String(ids.rider), isActive: true, createdAt: new Date(now0.getTime() + 1) },
      { name: 'Demo contact', phone: PH.contact2, addedBy: 'user', ownerId: String(ids.demo), isActive: true, createdAt: now0 },
    ])
    const DROP = { lat: 26.2389, lng: 73.0243 }
    const far = north(DROP, 6000)
    await Driver.collection.insertOne({ _id: ids.driver, name: 'Driver Test', phone: PH.driver, status: 'approved', currentLat: far.lat, currentLng: far.lng, locationUpdatedAt: now0, createdAt: now0 })
    const mkRide = async (extra = {}) => {
      const r = { _id: oid(), riderId: ids.rider, riderName: 'Asha Test', driverId: ids.driver, driverName: 'Driver Test', service: 'taxi', status: 'ongoing',
        pickupLat: far.lat, pickupLng: far.lng, dropLat: DROP.lat, dropLng: DROP.lng, startedAt: now0, createdAt: now0, updatedAt: now0, ...extra }
      await Ride.collection.insertOne(r); rides.push(r); return r
    }
    const cfg = safetyFrom({}).rideCheck
    check('settings default: RideCheck on, 8 min', cfg.enabled === true && cfg.stopMinutes === 8, S(cfg))

    // ── RideCheck: long stop → check → answers ──
    const r1 = await mkRide()
    const load = id => Ride.findById(id).lean()
    const drv = t => ({ currentLat: far.lat, currentLng: far.lng, locationUpdatedAt: new Date(t) })
    const t0 = now0.getTime()
    let n = await RC.evaluateRideCheck(await load(r1._id), drv(t0), cfg, new Date(t0))
    let doc = await load(r1._id)
    check('first sample stores the track', n === 0 && doc.rideCheckTrack?.target === 'drop' && Math.abs(doc.rideCheckTrack.minM - 6000) < 5, S(doc.rideCheckTrack))
    n = await RC.evaluateRideCheck(doc, drv(t0 + 7 * MIN), cfg, new Date(t0 + 7 * MIN))
    check('7 min stopped: no check', n === 0 && !(await load(r1._id)).rideChecks)
    n = await RC.evaluateRideCheck(await load(r1._id), drv(t0 + 8 * MIN), cfg, new Date(t0 + 8 * MIN))
    doc = await load(r1._id)
    check('8 min stopped: one long_stop check, open for the rider', n === 1 && doc.rideChecks?.length === 1 && doc.rideChecks[0].kind === 'long_stop' && doc.rideChecks[0].stoppedMin === 8 && !!doc.rideCheckOpenAt, S(doc.rideChecks))
    n = await RC.evaluateRideCheck(doc, drv(t0 + 9 * MIN), cfg, new Date(t0 + 9 * MIN))
    check('no second check for the same stop', n === 0 && (await load(r1._id)).rideChecks.length === 1)
    const checkId = String(doc.rideChecks[0]._id)
    check('rider and driver each see the question', pendingCheckFor(doc, 'rider')?.id === checkId && pendingCheckFor(doc, 'driver')?.id === checkId)
    // What the apps get: the answers are never in the ride the driver reads.
    const asDriver = RV.driverSafeRide(doc), asRider = RV.riderSafeRide(doc)
    check('driver/rider views carry no rideChecks / track', !('rideChecks' in asDriver) && !('rideCheckTrack' in asDriver) && !('rideChecks' in asRider) && !('rideCheckTrack' in asRider))
    let a = await RC.answerRideCheck(String(r1._id), checkId, 'rider', 'ok', new Date(t0 + 10 * MIN))
    doc = await load(r1._id)
    check('rider OK stored, question closed', a.ok && doc.rideChecks[0].riderAnswer === 'ok' && !!doc.rideChecks[0].riderAnsweredAt && !doc.rideCheckOpenAt && pendingCheckFor(doc, 'rider') === null, S(a))
    check('rider OK does not flag the ride', !doc.needsReview)
    a = await RC.answerRideCheck(String(r1._id), checkId, 'driver', 'help', new Date(t0 + 10 * MIN))
    doc = await load(r1._id)
    let tickets = await SupportTicket.countDocuments({ rideId: r1._id })
    check('driver SOS: stored, ride flagged, ticket opened', a.ok && doc.rideChecks[0].driverAnswer === 'help' && doc.needsReview === true && doc.reviewReason === 'ridecheck_help_driver' && tickets === 1, S({ a, rr: doc.reviewReason, tickets }))
    a = await RC.answerRideCheck(String(r1._id), checkId, 'driver', 'ok')
    doc = await load(r1._id)
    check("'help' is final", a.ok && doc.rideChecks[0].driverAnswer === 'help' && (await SupportTicket.countDocuments({ rideId: r1._id })) === 1)
    a = await RC.answerRideCheck(String(r1._id), String(oid()), 'rider', 'ok')
    check('unknown check → 404', !a.ok && a.status === 404)

    // ── Unanswered → admin review after 5 min ──
    const r2 = await mkRide()
    await RC.evaluateRideCheck(await load(r2._id), drv(t0), cfg, new Date(t0))
    await RC.evaluateRideCheck(await load(r2._id), drv(t0 + 8 * MIN), cfg, new Date(t0 + 8 * MIN))
    let esc = await RC.escalateUnansweredChecks(50, new Date(t0 + 12 * MIN))
    doc = await load(r2._id)
    check('4 min unanswered: not yet', esc === 0 && !doc.needsReview && !!doc.rideCheckOpenAt)
    esc = await RC.escalateUnansweredChecks(50, new Date(t0 + 13 * MIN))
    doc = await load(r2._id)
    tickets = await SupportTicket.countDocuments({ rideId: r2._id })
    check('5 min unanswered: needsReview + ticket, not cancelled', esc === 1 && doc.needsReview === true && doc.reviewReason === 'ridecheck_no_answer' && !!doc.rideChecks[0].reviewAt && !doc.rideCheckOpenAt && doc.status === 'ongoing' && tickets === 1, S({ esc, rr: doc.reviewReason, tickets }))
    esc = await RC.escalateUnansweredChecks(50, new Date(t0 + 20 * MIN))
    check('escalated once only', esc === 0 && (await SupportTicket.countDocuments({ rideId: r2._id })) === 1)
    // Ended normally at the drop before the wait: closed without review.
    const r3 = await mkRide()
    await RC.evaluateRideCheck(await load(r3._id), drv(t0), cfg, new Date(t0))
    await RC.evaluateRideCheck(await load(r3._id), drv(t0 + 8 * MIN), cfg, new Date(t0 + 8 * MIN))
    await Ride.collection.updateOne({ _id: r3._id }, { $set: { status: 'completed' } })
    esc = await RC.escalateUnansweredChecks(50, new Date(t0 + 14 * MIN))
    doc = await load(r3._id)
    check('completed at the drop: no review, open flag cleared', esc === 0 && !doc.needsReview && !doc.rideCheckOpenAt && (await SupportTicket.countDocuments({ rideId: r3._id })) === 0)
    // Switched off: no new checks.
    const r4 = await mkRide()
    await RC.evaluateRideCheck(await load(r4._id), drv(t0), { enabled: false, stopMinutes: 8 }, new Date(t0))
    await RC.evaluateRideCheck(await load(r4._id), drv(t0 + 20 * MIN), { enabled: false, stopMinutes: 8 }, new Date(t0 + 20 * MIN))
    check('switched off: nothing', !(await load(r4._id)).rideChecks && !(await load(r4._id)).rideCheckTrack)
    // Demo ride: never.
    const r5 = await mkRide({ isDemo: true })
    await RC.evaluateRideCheck(await load(r5._id), drv(t0), cfg, new Date(t0))
    await RC.evaluateRideCheck(await load(r5._id), drv(t0 + 20 * MIN), cfg, new Date(t0 + 20 * MIN))
    check('demo ride: nothing', !(await load(r5._id)).rideChecks)

    // ── Admin settings validation ──
    const bad = cleanSafetySections({ rideCheck: { stopMinutes: 2 } })
    const okRest = { rideCheck: { enabled: false, stopMinutes: '12' } }
    const good = cleanSafetySections(okRest)
    const blank = { rideCheck: { stopMinutes: '' } }
    cleanSafetySections(blank)
    check('settings: 2 min refused, 12 ok, blank → 8, non-bool refused',
      !!bad && good === null && okRest.rideCheck.stopMinutes === 12 && blank.rideCheck.stopMinutes === 8 && !!cleanSafetySections({ rideCheck: { enabled: 'yes' } }), S({ bad, good }))

    // ── Auto-share ──
    const s1 = await mkRide()
    let out = await TS.autoShareRide(s1._id)
    doc = await load(s1._id)
    const log = await TripShareLog.findOne({ rideId: s1._id }).lean()
    const ready = await TS.tripShareSmsReady()
    check('every ride: shared once, logged, nothing really sent (local)',
      out.mode === 'always' && out.contacts === 2 && out.smsSent === 0 && out.pushSent === 0 && doc.autoShare?.contacts === 2 && doc.autoShare?.manual === true && !!log && log.recipients.filter(r => r.kind === 'sms').length === 2,
      S({ out, autoShare: doc.autoShare, log }))
    const pushRow = log && log.recipients.find(r => r.kind === 'push')
    check('contact with a Gora account gets a push (stubbed locally)', !!pushRow && pushRow.userId === String(ids.contactUser) && pushRow.ok === false && /stubbed/.test(pushRow.result), S(log && log.recipients))
    check('SMS rows say why not sent', log.recipients.filter(r => r.kind === 'sms').every(r => !r.ok && (ready ? /stubbed/.test(r.result) : /template/.test(r.result))), S(log.recipients))
    check('phones masked in the log', log.recipients.every(r => !String(r.phone).includes(PH.contact2) && !String(r.phone).includes(PH.contactUser)))
    check('the ride got a share token for the link', !!doc.shareToken)
    out = await TS.autoShareRide(s1._id)
    check('a repeated start does not share again', out.skipped === 'not_applicable' || out.skipped === 'already', S(out))
    // Only at night: a noon start is not shared, a 23:00 IST start is.
    await User.collection.updateOne({ _id: ids.rider }, { $set: { autoShareRides: 'night' } })
    const noonIst = new Date(Date.UTC(2026, 11, 17, 12, 0) - 330 * MIN), lateIst = new Date(Date.UTC(2026, 11, 17, 23, 0) - 330 * MIN)
    const s2 = await mkRide({ startedAt: noonIst })
    out = await TS.autoShareRide(s2._id)
    check('night only: noon start not shared', out.skipped === 'not_night' && !(await load(s2._id)).autoShare, S(out))
    const s3 = await mkRide({ startedAt: lateIst })
    out = await TS.autoShareRide(s3._id)
    check('night only: 23:00 IST start shared', out.mode === 'night' && out.contacts === 2 && !!(await load(s3._id)).autoShare, S(out))
    await User.collection.updateOne({ _id: ids.rider }, { $unset: { autoShareRides: 1 } })
    const s4 = await mkRide()
    out = await TS.autoShareRide(s4._id)
    check('off (default): nothing', out.skipped === 'off' && !(await load(s4._id)).autoShare && !(await TripShareLog.findOne({ rideId: s4._id })), S(out))
    const s5 = await mkRide({ riderId: ids.demo })
    out = await TS.autoShareRide(s5._id)
    check('demo account: skipped', out.skipped === 'demo' && (await load(s5._id)).autoShare?.skipped === 'demo', S(out))
    const s6 = await mkRide({ riderId: ids.lonely })
    out = await TS.autoShareRide(s6._id)
    check('no contacts: skipped, no banner', out.skipped === 'no_contacts' && (await load(s6._id)).autoShare?.manual === false, S(out))
    const s7 = await mkRide({ status: 'arrived' })
    out = await TS.autoShareRide(s7._id)
    check('not started: nothing', out.skipped === 'not_applicable')
    check('auto-share hidden from the driver', !('autoShare' in RV.driverSafeRide(await load(s1._id))) && 'autoShare' in RV.riderSafeRide(await load(s1._id)))
    check('track link uses PUBLIC_BASE_URL or goracabs.com', /^https?:\/\/[^/]+\/track\/abc$/.test(TS.trackUrl('abc')))
  } finally {
    await cleanup()
    const left = await User.countDocuments({ phone: { $in: Object.values(PH) } }) + await Ride.countDocuments({ _id: { $in: rides.map(r => r._id) } })
    console.log(left ? `CLEANUP LEFT ${left} rows` : 'cleanup: all test rows removed')
    await mongoose.disconnect()
  }
  console.log(`\n${pass} passed, ${fail} failed`)
  process.exit(fail ? 1 : 0)
}
main().catch(e => { console.error(e); process.exit(1) })
