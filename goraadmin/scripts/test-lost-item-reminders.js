// LOCAL ONLY — unit tests for lib/ride-reminders (booked-for-later reminders)
// and lib/lost-item ("Lost an item?") plus their routes, run straight from the
// TypeScript sources (sucrase) against the LOCAL Mongo of .env.local — no
// `next dev` needed. Pushes are recorded, never sent.
//
// Throwaway rows: users / drivers with phones 90079xxxxx and their rides,
// tickets, feed entries, uploads and rate-limit buckets; all removed at the end
// (and any left by an earlier crashed run, at the start). Reminder rides are
// dated around a fixed instant in 2031 so no real local ride is ever in the
// sweep's window.
//
//   node scripts/test-lost-item-reminders.js
//   MUTATE=1 node scripts/test-lost-item-reminders.js   break each key rule, check a test fails, restore
const fs = require('fs'), path = require('path'), crypto = require('crypto')
const { spawnSync } = require('child_process')
const Module = require('module')
const ROOT = path.join(__dirname, '..')

// ── mutation mode ────────────────────────────────────────────────────────────
const MUTATIONS = [
  // [name, file, from, to]
  ['reminder claim not atomic', 'lib/ride-reminders.ts', "{ _id: r._id, reminderRiderAt: null, status: { $in: REMINDED_STATUSES } }", "{ _id: r._id, status: { $in: REMINDED_STATUSES } }"],
  ['driver accepted inside the window reminded', 'lib/ride-reminders.ts', '(!Number.isFinite(accepted) || accepted <= windowOpen)', 'true'],
  ['short-notice booking reminded', 'lib/ride-reminders.ts', '  if (due - created < RIDE_REMINDER.MIN_BOOKED_AHEAD_MIN * MIN) return none\n', ''],
  ['cancelled ride reminded', 'lib/ride-reminders.ts', "const REMINDED_STATUSES = ['pending', 'accepted']", "const REMINDED_STATUSES = ['pending', 'accepted', 'cancelled']"],
  ['demo ride reminded', 'lib/ride-reminders.ts', ' || ride.isDemo === true', ''],
  ['lost item window ignored', 'lib/lost-item.ts', '  if (!ends || now.getTime() > ends.getTime()) {', '  if (!ends) {'],
  ['second open lost-item ticket allowed', 'lib/lost-item.ts', '      openKey: lostOpenKey(ride._id),\n', ''],
  ['any rider may report', 'lib/lost-item.ts', 'Ride.findOne({ _id: input.rideId, riderId: input.riderId })', 'Ride.findOne({ _id: input.rideId })'],
  ['any driver may answer', 'lib/lost-item.ts', "  else if (who.driverId) q.driverId = who.driverId\n  else return null", "  else if (!who.driverId) return null"],
  ['driver sees lost-item ticket in own support list', 'app/api/auth/driver/support/tickets/route.ts', "SupportTicket.find({ driverId: payload.id, role: { $ne: 'user' } })", 'SupportTicket.find({ driverId: payload.id })'],
]
if (process.env.MUTATE === '1') {
  let bad = 0
  for (const [name, rel, from, to] of MUTATIONS) {
    const file = path.join(ROOT, rel)
    const orig = fs.readFileSync(file, 'utf8')
    const n = orig.split(from).length - 1
    if (n !== 1) { console.log(`SKIP?  ${name}: pattern found ${n} times`); bad++; continue }
    try {
      fs.writeFileSync(file, orig.replace(from, to))
      const r = spawnSync(process.execPath, [__filename], { env: { ...process.env, MUTATE: '' }, encoding: 'utf8', timeout: 240_000 })
      const failed = r.status !== 0
      const firstFail = (r.stdout || '').split('\n').find(l => l.startsWith('FAIL')) || ''
      console.log(`${failed ? 'KILLED ' : 'SURVIVED'}  ${name}${failed ? `  (${firstFail.slice(6, 90)})` : ''}`)
      if (!failed) bad++
    } finally {
      fs.writeFileSync(file, orig)
    }
  }
  console.log(bad ? `\n${bad} mutation(s) not caught` : '\nevery mutation was caught')
  process.exit(bad ? 1 : 0)
}

// ── env + TypeScript loader ──────────────────────────────────────────────────
const env = fs.readFileSync(path.join(ROOT, '.env.local'), 'utf8')
const envVal = k => (env.split(/\r?\n/).find(l => l.startsWith(k + '=')) || '').slice(k.length + 1).trim().replace(/^["']|["']$/g, '')
process.env.MONGODB_URI = envVal('MONGODB_URI') || 'mongodb://localhost:27017/goraadmin'
process.env.JWT_SECRET = envVal('JWT_SECRET')
if (!/^mongodb:\/\/(localhost|127\.0\.0\.1)/.test(process.env.MONGODB_URI)) { console.error('Refusing to run against a non-local MongoDB'); process.exit(2) }
if (!process.env.JWT_SECRET) { console.error('No JWT_SECRET in .env.local'); process.exit(2) }
// No Firebase credentials in this process: lib/push would no-op anyway, and
// the tests pass their own recorder.
for (const k of ['FCM_PROJECT_ID', 'FCM_CLIENT_EMAIL', 'FCM_PRIVATE_KEY']) delete process.env[k]

require(path.join(ROOT, 'node_modules/sucrase/dist/register')).registerTS()
const origResolve = Module._resolveFilename
Module._resolveFilename = function (request, ...rest) {
  if (request.startsWith('@/')) request = path.join(ROOT, request.slice(2))
  return origResolve.call(this, request, ...rest)
}
const req = p => require(path.join(ROOT, p))

const mongoose = req('node_modules/mongoose')
const jwt = req('node_modules/jsonwebtoken')
const { NextRequest } = req('node_modules/next/server')
const Ride = req('models/Ride.ts').default
const User = req('models/User.ts').default
const Driver = req('models/Driver.ts').default
const SupportTicket = req('models/SupportTicket.ts').default
const PushNotification = req('models/PushNotification.ts').default
const Upload = req('models/Upload.ts').default
const RateLimit = (() => { try { return req('models/RateLimit.ts').default } catch { return null } })()
const RR = req('lib/ride-reminders.ts')
const LI = req('lib/lost-item.ts')
const lostRoute = req('app/api/rides/[id]/lost-item/route.ts')
const answerRoute = req('app/api/rides/[id]/lost-item/answer/route.ts')
const driverTickets = req('app/api/auth/driver/support/tickets/route.ts')
const driverTicket = req('app/api/auth/driver/support/tickets/[id]/route.ts')
const riderTicket = req('app/api/user/support/tickets/[id]/route.ts')
const driverFeed = req('app/api/auth/driver/notifications/route.ts')
const { connectDB } = req('lib/mongodb.ts')

let pass = 0, fail = 0
const check = (n, ok, x = '') => { ok ? pass++ : fail++; console.log(`${ok ? 'PASS' : 'FAIL'}  ${n}${x && !ok ? '  -- ' + x : ''}`) }
const S = o => { try { return JSON.stringify(o).slice(0, 300) } catch { return String(o) } }
const MIN = 60_000, DAY = 86_400_000

// A recorder in place of FCM.
function recorder() {
  const sent = []
  return { sent, rider: (to, msg) => sent.push({ side: 'rider', to: String(to), ...msg }), driver: (to, msg) => sent.push({ side: 'driver', to: String(to), ...msg }) }
}

const PHONE = n => `90079${String(n).padStart(5, '0')}`
const tag = crypto.randomBytes(3).toString('hex')
const created = { users: [], drivers: [], rides: [], uploads: [] }

const token = (type, id) => jwt.sign({ id: String(id), type, tv: 0 }, process.env.JWT_SECRET, { expiresIn: 600 })
async function call(handler, method, url, tok, body, params) {
  const r = new NextRequest(`http://127.0.0.1${url}`, {
    method,
    headers: { 'content-type': 'application/json', ...(tok ? { authorization: `Bearer ${tok}` } : {}) },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
  })
  const res = await handler(r, { params })
  let j = {}; try { j = await res.json() } catch {}
  return { s: res.status, j }
}

async function cleanup() {
  const users = await User.find({ phone: /^90079/ }).select('_id').lean()
  const drivers = await Driver.find({ phone: /^90079/ }).select('_id').lean()
  const uids = users.map(u => u._id), dids = drivers.map(d => d._id)
  const rides = await Ride.find({ $or: [{ riderId: { $in: uids } }, { driverId: { $in: dids } }] }).select('_id').lean()
  const rids = rides.map(r => r._id)
  await SupportTicket.deleteMany({ $or: [{ userId: { $in: uids } }, { driverId: { $in: dids } }, { rideId: { $in: rids } }] })
  await PushNotification.deleteMany({ targetUserId: { $in: [...uids, ...dids].map(String) } })
  await Upload.deleteMany({ ownerId: { $in: uids.map(String) } })
  if (RateLimit) await RateLimit.deleteMany({ _id: { $regex: `^(lost-item|lost-item-answer):(user|driver):(${[...uids, ...dids].map(String).join('|') || 'x'}):` } }).catch(() => {})
  await Ride.deleteMany({ _id: { $in: rids } })
  await User.deleteMany({ _id: { $in: uids } })
  await Driver.deleteMany({ _id: { $in: dids } })
}

async function main() {
  await connectDB()
  await cleanup()
  await SupportTicket.init()   // the unique openKey index must exist
  await Ride.init().catch(() => {})

  // ══ Pure rules ═════════════════════════════════════════════════════════════
  check('reminderTime: 14:00 UTC is 7:30 PM in India', RR.reminderTime(new Date('2031-01-15T14:00:00Z')) === '7:30 PM', RR.reminderTime(new Date('2031-01-15T14:00:00Z')))
  check('pickupArea: first part', RR.pickupArea('Law Garden, Ellisbridge, Ahmedabad') === 'Law Garden')
  check('pickupArea: a house number takes the next part too', RR.pickupArea('12, MG Road, Ahmedabad') === '12, MG Road')
  check('pickupArea: long names cut at 40', RR.pickupArea('A'.repeat(60)).length === 40)
  check('pickupArea: empty', RR.pickupArea('') === '' && RR.pickupArea(null) === '')
  check('lead time is a constant (30 min, booked ≥ 35 min ahead)', RR.RIDE_REMINDER.LEAD_MIN === 30 && RR.RIDE_REMINDER.MIN_BOOKED_AHEAD_MIN === 35)

  // ══ Feature 2: scheduled ride reminders ════════════════════════════════════
  const NOW = new Date('2031-01-15T14:00:00Z')   // 7:30 PM IST
  const at = m => new Date(NOW.getTime() + m * MIN)
  const rider = await User.create({ name: `QA Rem Rider ${tag}`, phone: PHONE(1), status: 'active' })
  const rider2 = await User.create({ name: `QA Other Rider ${tag}`, phone: PHONE(2), status: 'active' })
  const drv = await Driver.create({ name: 'QA Captain Ramesh', phone: PHONE(3), status: 'approved', vehicleModel: 'Swift Dzire', vehicleNumber: 'GJ01QA1234' })
  const drv2 = await Driver.create({ name: 'QA Other Captain', phone: PHONE(4), status: 'approved' })
  const base = { riderId: rider._id, riderName: 'Asha Patel', pickupAddress: 'Law Garden, Ellisbridge, Ahmedabad', dropAddress: 'Airport', service: 'taxi', updatedAt: NOW }
  const mk = (name, o) => ({ _id: new mongoose.Types.ObjectId(), _name: name, ...base, createdAt: at(-120), ...o })
  const specs = [
    mk('pending25', { status: 'pending', scheduledAt: at(25) }),
    mk('outstationAccepted20', { status: 'accepted', service: 'outstation', departureAt: at(20), driverId: drv._id, driverName: 'QA Captain Ramesh', acceptedAt: at(-60), createdAt: at(-24 * 60) }),
    mk('acceptedInsideWindow', { status: 'accepted', scheduledAt: at(25), driverId: drv._id, driverName: 'QA Captain Ramesh', acceptedAt: at(-2) }),
    mk('cancelled', { status: 'cancelled', scheduledAt: at(20) }),
    mk('completed', { status: 'completed', scheduledAt: at(20) }),
    mk('arrived', { status: 'arrived', scheduledAt: at(20), driverId: drv._id, acceptedAt: at(-60) }),
    mk('demo', { status: 'pending', scheduledAt: at(20), isDemo: true }),
    mk('bookedShortNotice', { status: 'pending', scheduledAt: at(20), createdAt: at(-10) }),
    mk('tooFar', { status: 'pending', scheduledAt: at(50) }),
    mk('tooClose', { status: 'pending', scheduledAt: at(3) }),
    mk('hireAccepted28', { status: 'accepted', service: 'hire_driver', hireStartAt: at(28), driverId: drv._id, driverName: 'QA Captain Ramesh', acceptedAt: at(-180) }),
    mk('parcelPending15', { status: 'pending', service: 'delivery', scheduledAt: at(15) }),
  ]
  const byName = {}
  for (const s of specs) { byName[s._name] = s._id; created.rides.push(s._id); delete s._name }
  await Ride.collection.insertMany(specs)

  const rec = recorder()
  const n1 = await RR.sweepRideReminders(NOW, rec)
  const pushesFor = (name, side) => rec.sent.filter(p => p.data?.rideId === String(byName[name]) && (!side || p.side === side))
  check('sweep: count matches the pushes', n1 === rec.sent.length, `${n1} vs ${rec.sent.length}`)
  check('pending scheduled ride: rider reminded once', pushesFor('pending25', 'rider').length === 1 && pushesFor('pending25', 'driver').length === 0)
  const p1 = pushesFor('pending25', 'rider')[0] || {}
  check('pending: "Your ride is at 7:55 PM" + arranging a captain', p1.title === 'Your ride is at 7:55 PM' && /arranging a captain/.test(p1.body || ''), S(p1))
  check('push data opens the ride: {type: ride_reminder, rideId}, ride_updates channel',
    p1.data?.type === 'ride_reminder' && p1.data?.rideId === String(byName.pending25) && p1.channelId === 'ride_updates' && p1.to === String(rider._id), S(p1))
  const p2r = pushesFor('outstationAccepted20', 'rider')[0] || {}, p2d = pushesFor('outstationAccepted20', 'driver')[0] || {}
  check('assigned outstation: rider told captain name + vehicle', p2r.title === 'Your ride is at 7:50 PM' && /Captain QA Captain Ramesh · Swift Dzire GJ01QA1234 is assigned/.test(p2r.body || ''), S(p2r))
  check('assigned outstation: captain gets "Pickup at 7:50 PM — Law Garden"', p2d.title === 'Pickup at 7:50 PM — Law Garden' && p2d.to === String(drv._id), S(p2d))
  check('captain push says ride, never trip', /ride/.test(p2d.body || '') && !/trip/i.test(`${p2d.title} ${p2d.body}`), S(p2d))
  check('captain push data opens the ride', p2d.data?.type === 'ride_reminder' && p2d.data?.rideId === String(byName.outstationAccepted20))
  check('captain who accepted inside the window: not reminded; rider is', pushesFor('acceptedInsideWindow', 'driver').length === 0 && pushesFor('acceptedInsideWindow', 'rider').length === 1)
  for (const n of ['cancelled', 'completed', 'arrived', 'demo', 'bookedShortNotice', 'tooFar', 'tooClose']) {
    check(`skipped: ${n}`, pushesFor(n).length === 0, S(pushesFor(n)))
  }
  const ph = pushesFor('hireAccepted28', 'rider')[0] || {}
  check('hire a driver: "Your driver is booked for", name without a vehicle', ph.title === 'Your driver is booked for 7:58 PM' && /Captain QA Captain Ramesh is assigned/.test(ph.body || ''), S(ph))
  check('hire a driver: captain reminded', pushesFor('hireAccepted28', 'driver').length === 1)
  const pp = pushesFor('parcelPending15', 'rider')[0] || {}
  check('parcel: "Your parcel pickup is at 7:45 PM"', pp.title === 'Your parcel pickup is at 7:45 PM', S(pp))
  const flagged = await Ride.findById(byName.outstationAccepted20).select('reminderRiderAt reminderDriverAt reminderDriverId').lean()
  check('flags stored on the ride (rider, driver, which driver)', +flagged.reminderRiderAt === +NOW && +flagged.reminderDriverAt === +NOW && flagged.reminderDriverId === String(drv._id), S(flagged))
  const skippedFlags = await Ride.findById(byName.bookedShortNotice).select('reminderRiderAt').lean()
  check('a skipped ride is not flagged', !skippedFlags.reminderRiderAt)

  const rec2 = recorder()
  const n2 = await RR.sweepRideReminders(at(1), rec2)
  check('second sweep a minute later: nothing re-sent', n2 === 0 && rec2.sent.length === 0, S(rec2.sent))

  // Concurrent sweeps: reset the flags, run 6 at once → one push per ride per party.
  await Ride.updateMany({ _id: { $in: created.rides } }, { $unset: { reminderRiderAt: 1, reminderDriverAt: 1, reminderDriverId: 1 } })
  const rec3 = recorder()
  const counts = await Promise.all(Array.from({ length: 6 }, () => RR.sweepRideReminders(NOW, rec3)))
  const key = p => `${p.side}:${p.data.rideId}`
  const keys = rec3.sent.map(key)
  check('6 concurrent sweeps: every push exactly once', keys.length === new Set(keys).size && keys.length === n1, `${keys.length} pushes, ${new Set(keys).size} distinct, first run ${n1}`)
  check('6 concurrent sweeps: counts add up', counts.reduce((a, b) => a + b, 0) === n1, S(counts))

  // A captain who takes over after the rider was reminded (window opened
  // before they accepted) is not reminded; one who accepted before is.
  await Ride.updateOne({ _id: byName.pending25 }, { $set: { status: 'accepted', driverId: drv2._id, acceptedAt: at(1) } })
  const rec4 = recorder()
  await RR.sweepRideReminders(at(2), rec4)
  check('accepted after the window opened: no captain reminder', rec4.sent.length === 0, S(rec4.sent))

  // reminderDue unit rows.
  const due = (o, now = NOW) => RR.reminderDue({ status: 'pending', riderId: rider._id, createdAt: at(-120), scheduledAt: at(30), ...o }, now)
  check('reminderDue: exactly 30 min ahead → rider', due({}).rider === true)
  check('reminderDue: 31 min ahead → none yet', due({ scheduledAt: at(31) }).rider === false)
  check('reminderDue: 5 min ahead → still', due({ scheduledAt: at(5) }).rider === true)
  check('reminderDue: 4 min ahead → too late', due({ scheduledAt: at(4) }).rider === false)
  check('reminderDue: booked exactly 35 min ahead → reminded', due({ scheduledAt: at(25), createdAt: at(-10) }).rider === true)
  check('reminderDue: booked 34 min ahead → none', due({ scheduledAt: at(25), createdAt: at(-9) }).rider === false)
  check('reminderDue: already reminded → none', due({ reminderRiderAt: NOW }).rider === false)
  check('reminderDue: no schedule fields → none', due({ scheduledAt: undefined }).rider === false)
  check('reminderDue: a demo ride → none', due({ isDemo: true }).rider === false && due({ isDemo: true, status: 'accepted', driverId: drv._id }).driver === false)
  check('reminderDue: cancelled / ongoing → none', due({ status: 'cancelled' }).rider === false && due({ status: 'ongoing' }).rider === false)
  check('reminderDue: accepted, acceptedAt unknown → captain reminded', due({ status: 'accepted', driverId: drv._id }).driver === true)

  // ══ Feature 1: lost item ═══════════════════════════════════════════════════
  const T0 = new Date()
  const ride = (o) => ({ _id: new mongoose.Types.ObjectId(), riderId: rider._id, riderName: 'Asha Patel', driverId: drv._id, driverName: 'QA Captain Ramesh', service: 'taxi', status: 'completed', pickupAddress: 'Law Garden', dropAddress: 'Airport', createdAt: new Date(T0 - 3 * DAY), updatedAt: T0, completedAt: new Date(T0 - 2 * DAY), riderPhone: '9007900001', driverPhone: '9007900003', ...o })
  const L = {
    ok: ride({}), race: ride({}), old: ride({ completedAt: new Date(T0 - 7 * DAY - MIN) }), edge: ride({ completedAt: new Date(T0 - 7 * DAY + 5 * MIN) }),
    ongoing: ride({ status: 'ongoing', completedAt: undefined }), parcel: ride({ service: 'delivery' }), hire: ride({ service: 'hire_driver' }),
    noEnd: ride({ completedAt: undefined }), outstation: ride({ service: 'outstation' }), photo: ride({}), route: ride({}),
  }
  await Ride.collection.insertMany(Object.values(L))
  for (const r of Object.values(L)) created.rides.push(r._id)

  check('eligibility: completed taxi 2 days ago', LI.lostItemEligibility(L.ok, T0).ok === true)
  check('eligibility: 7 days + 1 min → LOST_WINDOW_PASSED', LI.lostItemEligibility(L.old, T0).code === 'LOST_WINDOW_PASSED')
  check('eligibility: 7 days − 5 min → ok', LI.lostItemEligibility(L.edge, T0).ok === true)
  check('eligibility: ongoing → LOST_NOT_COMPLETED', LI.lostItemEligibility(L.ongoing, T0).code === 'LOST_NOT_COMPLETED')
  check('eligibility: parcel / hire a driver → LOST_NOT_AVAILABLE', LI.lostItemEligibility(L.parcel, T0).code === 'LOST_NOT_AVAILABLE' && LI.lostItemEligibility(L.hire, T0).code === 'LOST_NOT_AVAILABLE')
  check('eligibility: outstation ok', LI.lostItemEligibility(L.outstation, T0).ok === true)
  check('eligibility: no end time → refused', LI.lostItemEligibility(L.noEnd, T0).ok === false)

  const pr = recorder()
  const report = (r, o = {}) => LI.reportLostItem({ rideId: r._id, riderId: rider._id, description: 'Black backpack with a laptop', ...o }, T0, pr)
  check('report: someone else\'s ride → RIDE_NOT_FOUND', (await LI.reportLostItem({ rideId: L.ok._id, riderId: rider2._id, description: 'x bag' }, T0, pr)).code === 'RIDE_NOT_FOUND')
  check('report: empty description → LOST_DESCRIPTION_REQUIRED', (await report(L.ok, { description: '   ' })).code === 'LOST_DESCRIPTION_REQUIRED')
  check('report: 301 characters → LOST_DESCRIPTION_TOO_LONG', (await report(L.ok, { description: 'a'.repeat(301) })).code === 'LOST_DESCRIPTION_TOO_LONG')
  check('report: past the window → LOST_WINDOW_PASSED', (await report(L.old)).code === 'LOST_WINDOW_PASSED')
  check('report: parcel → LOST_NOT_AVAILABLE', (await report(L.parcel)).code === 'LOST_NOT_AVAILABLE')
  check('report: a stranger\'s link as photo → LOST_BAD_PHOTO', (await report(L.ok, { photo: 'https://evil.example/x.png' })).code === 'LOST_BAD_PHOTO')
  check('nothing pushed for refused reports', pr.sent.length === 0, S(pr.sent))
  const r1 = await report(L.ok, { description: 'a'.repeat(300) })
  check('report: 300 characters accepted → created', r1.ok && r1.created === true, S(r1))
  const t1 = r1.ticket || {}
  check('ticket: category lost_item, ride + driver linked, rider-raised', t1.category === 'lost_item' && String(t1.rideId) === String(L.ok._id) && String(t1.driverId) === String(drv._id) && t1.role === 'user' && String(t1.userId) === String(rider._id), S(t1))
  check('ticket: the description is its first message', t1.messages?.[0]?.sender === 'user' && t1.messages?.[0]?.message === 'a'.repeat(300))
  const dp = pr.sent.filter(p => p.side === 'driver')
  check('driver pushed once with {type: lost_item, rideId, ticketId}', dp.length === 1 && dp[0].to === String(drv._id) && dp[0].data.type === 'lost_item' && dp[0].data.rideId === String(L.ok._id) && dp[0].data.ticketId === String(t1._id), S(dp))
  check('driver push: no phone number', !/9007900/.test(`${dp[0]?.title} ${dp[0]?.body}`))
  const feed = await PushNotification.findOne({ targetUserId: String(drv._id), source: 'lost_item', rideId: String(L.ok._id) }).lean()
  check('driver Notifications feed entry (source lost_item, rideId)', !!feed && feed.target === 'specific' && feed.ticketId === String(t1._id), S(feed))
  const r1b = await report(L.ok, { description: 'Another thing' })
  check('second report while open: the same ticket, created=false', r1b.ok && r1b.created === false && String(r1b.ticket._id) === String(t1._id), S(r1b))
  check('second report: nothing new pushed', pr.sent.length === 1)

  // Concurrent double taps on another ride: exactly one ticket.
  const many = await Promise.all(Array.from({ length: 6 }, () => report(L.race)))
  const nTickets = await SupportTicket.countDocuments({ rideId: L.race._id, category: 'lost_item' })
  check('6 concurrent reports: one ticket, one created', nTickets === 1 && many.filter(m => m.ok && m.created).length === 1 && many.every(m => m.ok), S(many.map(m => [m.ok, m.created, m.code])))
  check('6 concurrent reports: driver pushed once', pr.sent.filter(p => p.data.rideId === String(L.race._id)).length === 1)

  // A photo the rider uploaded.
  const upName = `${Date.now()}-${crypto.randomBytes(6).toString('hex')}.png`
  await Upload.create({ name: upName, ownerType: 'rider', ownerId: String(rider._id), private: true, purpose: 'support', mime: 'image/png', size: 10 })
  const rp = await report(L.photo, { photo: `/api/files/${upName}` })
  check('report with the rider\'s own photo: stored on the ticket', rp.ok && rp.ticket.lostItem?.photo === `/api/files/${upName}` && rp.ticket.attachments?.[0] === `/api/files/${upName}`, S(rp))
  check('views: rider gets the photo, driver gets first name and no photo', LI.lostItemView(rp.ticket, 'rider').photo === `/api/files/${upName}` && LI.lostItemView(rp.ticket, 'driver').photo === undefined && LI.lostItemView(rp.ticket, 'driver').riderName === 'QA', S(LI.lostItemView(rp.ticket, 'driver')))

  // Driver answers.
  const ar = recorder()
  const answer = (o) => LI.answerLostItem({ rideId: L.ok._id, driverId: drv._id, answer: 'found', note: 'Kept it safe', ...o }, T0, ar)
  check('answer: another driver → LOST_NOT_FOUND', (await answer({ driverId: drv2._id })).code === 'LOST_NOT_FOUND')
  check('answer: "maybe" → LOST_BAD_ANSWER', (await answer({ answer: 'maybe' })).code === 'LOST_BAD_ANSWER')
  check('answer: 301-character note → LOST_NOTE_TOO_LONG', (await answer({ note: 'n'.repeat(301) })).code === 'LOST_NOTE_TOO_LONG')
  const a1 = await answer({})
  check('answer found: changed, stored on the ticket', a1.ok && a1.changed && a1.ticket.lostItem.answer === 'found' && a1.ticket.lostItem.note === 'Kept it safe' && !!a1.ticket.lostItem.answeredAt, S(a1))
  const last = a1.ticket.messages[a1.ticket.messages.length - 1]
  check('answer found: a driver message on the ticket', last.sender === 'driver' && /I found it in my vehicle\.\nNote: Kept it safe/.test(last.message), S(last))
  const rpu = ar.sent.filter(p => p.side === 'rider')
  check('rider pushed once: "Your captain found your item", lost_item data', rpu.length === 1 && rpu[0].title === 'Your captain found your item' && rpu[0].data.ticketId === String(t1._id) && rpu[0].to === String(rider._id), S(rpu))
  const a2 = await answer({})
  check('the same answer again: changed=false, nothing re-sent', a2.ok && a2.changed === false && ar.sent.length === 1)
  const a3 = await answer({ answer: 'not_found', note: '' })
  check('a new answer: stored and pushed', a3.ok && a3.changed && a3.ticket.lostItem.answer === 'not_found' && ar.sent.length === 2 && ar.sent[1].title === 'Your captain did not find your item', S(ar.sent[1]))
  const riderFeed = await PushNotification.countDocuments({ targetUserId: String(rider._id), source: 'lost_item' })
  check('rider Notifications feed: an entry per answer', riderFeed === 2, String(riderFeed))

  // Support closes it: the captain can no longer answer, the rider can report again.
  const doc = await SupportTicket.findById(t1._id)
  doc.status = 'closed'; await doc.save()
  const closed = await SupportTicket.findById(t1._id).lean()
  check('closing clears the open key', closed.openKey === undefined, S(closed.openKey))
  check('answer on a closed report → LOST_REPORT_CLOSED', (await answer({ answer: 'found', note: 'later' })).code === 'LOST_REPORT_CLOSED')
  const again = await report(L.ok, { description: 'Umbrella' })
  check('after closing: a new report is a new ticket', again.ok && again.created && String(again.ticket._id) !== String(t1._id), S(again))

  // ══ Routes ═════════════════════════════════════════════════════════════════
  const rt = token('user', rider._id), rt2 = token('user', rider2._id), dt = token('driver', drv._id), dt2 = token('driver', drv2._id)
  const P = { id: String(L.route._id) }
  const url = `/api/rides/${L.route._id}/lost-item`
  let g = await call(lostRoute.GET, 'GET', url, rt, undefined, P)
  check('GET rider: canReport, window end, 300 max, no report yet', g.s === 200 && g.j.canReport === true && g.j.maxDescription === 300 && g.j.lostItem === null && !!g.j.windowEndsAt, S(g))
  g = await call(lostRoute.GET, 'GET', `/api/rides/${L.old._id}/lost-item`, rt, undefined, { id: String(L.old._id) })
  check('GET rider, old ride: canReport false with LOST_WINDOW_PASSED', g.s === 200 && g.j.canReport === false && g.j.code === 'LOST_WINDOW_PASSED', S(g))
  g = await call(lostRoute.GET, 'GET', url, rt2, undefined, P)
  check('GET another rider → 404', g.s === 404, S(g))
  let p = await call(lostRoute.POST, 'POST', url, rt2, { description: 'Phone' }, P)
  check('POST another rider → 404 RIDE_NOT_FOUND', p.s === 404 && p.j.code === 'RIDE_NOT_FOUND', S(p))
  p = await call(lostRoute.POST, 'POST', url, dt, { description: 'Phone' }, P)
  check('POST with a driver token → 401', p.s === 401, S(p))
  p = await call(lostRoute.POST, 'POST', url, rt, { description: 'Blue phone in a black cover' }, P)
  check('POST rider → 201 created, status reported', p.s === 201 && p.j.success && p.j.created === true && p.j.lostItem.status === 'reported' && p.j.lostItem.description === 'Blue phone in a black cover', S(p))
  const ticketId = p.j.lostItem?.ticketId
  p = await call(lostRoute.POST, 'POST', url, rt, { description: 'Again' }, P)
  check('POST again → 200 created=false, same ticket', p.s === 200 && p.j.created === false && p.j.lostItem.ticketId === ticketId, S(p))
  g = await call(lostRoute.GET, 'GET', url, rt, undefined, P)
  check('GET rider after: canReport false, the report shown', g.j.canReport === false && g.j.lostItem?.ticketId === ticketId && g.j.lostItem?.open === true, S(g))
  g = await call(lostRoute.GET, 'GET', url, dt, undefined, P)
  check('GET driver: the report with the rider\'s first name, no phone, no photo', g.s === 200 && g.j.lostItem?.ticketId === ticketId && g.j.lostItem.riderName === 'QA' && !('photo' in g.j.lostItem) && !/9007900/.test(JSON.stringify(g.j)), S(g))
  g = await call(lostRoute.GET, 'GET', url, dt2, undefined, P)
  check('GET another driver: nothing', g.s === 200 && g.j.lostItem === null, S(g))
  let a = await call(answerRoute.POST, 'POST', `${url}/answer`, dt2, { answer: 'found' }, P)
  check('answer by another driver → 404', a.s === 404 && a.j.code === 'LOST_NOT_FOUND', S(a))
  a = await call(answerRoute.POST, 'POST', `${url}/answer`, rt, { answer: 'found' }, P)
  check('answer with a rider token → 401', a.s === 401, S(a))
  a = await call(answerRoute.POST, 'POST', `${url}/answer`, dt, { answer: 'not_found', note: 'Checked the boot and seats' }, P)
  check('answer by the ride\'s driver → 200 changed, not_found', a.s === 200 && a.j.changed === true && a.j.lostItem.status === 'not_found' && a.j.lostItem.note === 'Checked the boot and seats', S(a))
  // The rider's ticket shows the captain's message and status.
  const rv = await call(riderTicket.GET, 'GET', `/api/user/support/tickets/${ticketId}`, rt, undefined, { id: ticketId })
  check('rider ticket view: lostItem status not_found + the captain\'s message', rv.s === 200 && rv.j.ticket?.lostItem?.status === 'not_found' && rv.j.ticket.messages.some(m => m.sender === 'driver'), S(rv))
  // The driver's own support list / ticket never include the rider's report.
  const dl = await call(driverTickets.GET, 'GET', '/api/auth/driver/support/tickets', dt, undefined, {})
  check('driver support list: the rider\'s lost-item ticket is not there', dl.s === 200 && !(dl.j.tickets || []).some(t => t.category === 'lost_item'), S(dl.j.tickets?.map(t => t.category)))
  const dg = await call(driverTicket.GET, 'GET', `/api/auth/driver/support/tickets/${ticketId}`, dt, undefined, { id: ticketId })
  check('driver support ticket by id: 404 for the rider\'s report', dg.s === 404, S(dg))
  const dr = await call(driverTicket.POST, 'POST', `/api/auth/driver/support/tickets/${ticketId}`, dt, { message: 'hi' }, { id: ticketId })
  check('driver cannot post into the rider\'s ticket thread', dr.s === 404, S(dr))
  const df = await call(driverFeed.GET, 'GET', '/api/auth/driver/notifications', dt, undefined, {})
  const fe = (df.j.notifications || []).find(n => n.rideId === String(L.route._id))
  check('driver feed: the entry carries source lost_item + rideId', df.s === 200 && fe?.source === 'lost_item' && fe?.type === 'personal', S(fe))
}

main()
  .catch(e => { fail++; console.error('FAIL  crashed:', e?.stack || e) })
  .finally(async () => {
    try { await cleanup() } catch (e) { console.error('cleanup failed', e) }
    console.log(`\n${pass} passed, ${fail} failed`)
    await mongoose.disconnect().catch(() => {})
    process.exit(fail ? 1 : 0)
  })
