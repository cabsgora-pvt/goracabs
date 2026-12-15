#!/usr/bin/env node
// Turns OFF two-step login (lib/totp) for one admin — for when the phone AND
// the recovery codes are lost, or the server key (ADMIN_TOTP_KEY / JWT_SECRET)
// changed and stored secrets can no longer be read. Needs shell access to the
// server, so it is the last-resort path by design. Writes an audit row.
//
//   node scripts/admin-2fa-reset.js admin@example.com
const fs = require('fs')
const path = require('path')
const { MongoClient } = require('mongodb')

const envFile = path.join(__dirname, '..', '.env.local')
if (fs.existsSync(envFile)) {
  for (const raw of fs.readFileSync(envFile, 'utf8').split(/\r?\n/)) {
    const line = raw.trim()
    if (!line || line.startsWith('#') || !line.includes('=')) continue
    const k = line.slice(0, line.indexOf('=')).trim()
    if (process.env[k] === undefined) process.env[k] = line.slice(line.indexOf('=') + 1).trim().replace(/^["']|["']$/g, '')
  }
}

const email = String(process.argv[2] || '').toLowerCase().trim()
if (!email || !email.includes('@')) { console.error('Usage: node scripts/admin-2fa-reset.js <admin email>'); process.exit(2) }
const uri = process.env.MONGODB_URI
if (!uri) { console.error('MONGODB_URI is not set (.env.local)'); process.exit(2) }

;(async () => {
  const mc = await MongoClient.connect(uri)
  try {
    const db = mc.db()
    const a = await db.collection('admins').findOne({ email }, { projection: { _id: 1, 'totp.enabled': 1 } })
    if (!a) { console.error('No admin with that email'); process.exit(1) }
    if (!a.totp) { console.log('Two-step login was already off for', email); return }
    await db.collection('admins').updateOne({ _id: a._id }, { $unset: { totp: 1 } })
    await db.collection('adminaudits').insertOne({
      email: 'operator (server script)', adminId: a._id, action: 'admin.2fa.reset',
      target: String(a._id), summary: `two-step login turned off for ${email}`, at: new Date(),
    }).catch(() => {})
    console.log('Two-step login is now OFF for', email, '— sign in with the password, then turn it on again.')
  } finally {
    await mc.close()
  }
})().catch(e => { console.error(e.message || e); process.exit(1) })
