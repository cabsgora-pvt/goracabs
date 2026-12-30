#!/usr/bin/env node
// Website fare check vs the app's own quote. Reads the fare check on the home,
// fares, ride and parcel pages (its first render: city, distance, parcel size)
// and asks POST /api/fare/estimate for a trip of exactly that straight-line
// distance from the zone's centre; the website's price must equal the app's
// (minus any airport/station parking the test point happens to touch).
// Read-only: a fare estimate writes nothing.
//   BASE=http://127.0.0.1:3200 node scripts/test-website-fares.js
// MONGODB_URI comes from the environment or .env.local.
const fs = require('fs')
const path = require('path')
const { MongoClient } = require('mongodb')

const BASE = (process.env.BASE || 'http://127.0.0.1:3200').replace(/\/$/, '')
function mongoUri() {
  if (process.env.MONGODB_URI) return process.env.MONGODB_URI
  const f = path.join(__dirname, '..', '.env.local')
  const m = fs.existsSync(f) && fs.readFileSync(f, 'utf8').match(/^MONGODB_URI=(.+)$/m)
  return m ? m[1].trim().replace(/^["']|["']$/g, '') : 'mongodb://localhost:27017/goraadmin'
}

const TEST_NAME = /\b(probe|test|qa|demo|sea|dummy|sample)\b/i
const citySlug = n => n.toLowerCase().normalize('NFKD').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '')

let pass = 0, fail = 0
const failures = []
function ok(cond, name, extra = '') {
  if (cond) pass++
  else { fail++; failures.push(`${name}${extra ? ` — ${extra}` : ''}`) }
}

// lib/geo distanceKm, and the point `km` away on `bearing` (same sphere).
const R = 6371, rad = d => (d * Math.PI) / 180, deg = r => (r * 180) / Math.PI
function distanceKm(a, b) {
  const dLat = rad(b.lat - a.lat), dLng = rad(b.lng - a.lng)
  const h = Math.sin(dLat / 2) ** 2 + Math.sin(dLng / 2) ** 2 * Math.cos(rad(a.lat)) * Math.cos(rad(b.lat))
  return 2 * R * Math.asin(Math.sqrt(h))
}
function offset(p, km, bearing) {
  const d = km / R, t = rad(bearing), f1 = rad(p.lat), l1 = rad(p.lng)
  const f2 = Math.asin(Math.sin(f1) * Math.cos(d) + Math.cos(f1) * Math.sin(d) * Math.cos(t))
  const l2 = l1 + Math.atan2(Math.sin(t) * Math.sin(d) * Math.cos(f1), Math.cos(d) - Math.sin(f1) * Math.sin(f2))
  return { lat: deg(f2), lng: deg(l2) }
}

/** The first fare check on a page: its attributes and { vehicle: fare | '' }. */
async function fareCheckOn(pagePath) {
  const res = await fetch(BASE + pagePath, { headers: { 'user-agent': 'gora-site-test' } })
  const html = await res.text()
  const i = html.indexOf('data-fare-check=')
  if (i < 0) return null
  const open = html.slice(html.lastIndexOf('<', i), html.indexOf('>', i))
  const a = k => (open.match(new RegExp(`${k}="([^"]*)"`)) || [])[1]
  // Rows run until the block's disclaimer (the first <p> after the list).
  const end = html.indexOf('</ul>', i)
  const rows = {}
  for (const m of html.slice(i, end).matchAll(/data-vehicle="([^"]+)" data-fare="([^"]*)"/g)) rows[m[1].replace(/&amp;/g, '&')] = m[2]
  return { city: a('data-fare-city'), service: a('data-fare-service'), km: Number(a('data-fare-km')), kg: Number(a('data-fare-kg')), rows }
}

let calls = 0
async function estimate(body) {
  // POST /fare/estimate allows 20 a minute per caller.
  if (++calls % 15 === 0) await new Promise(r => setTimeout(r, 61_000))
  const res = await fetch(`${BASE}/api/fare/estimate`, {
    method: 'POST', headers: { 'content-type': 'application/json', 'user-agent': 'gora-site-test' }, body: JSON.stringify(body),
  })
  return res.json()
}

/** The app's quote for a trip of `km` from the zone centre, trying bearings until the drop stays in the zone. */
async function appQuote(zone, service, km, kg) {
  const c = { lat: zone.centerLat, lng: zone.centerLng }
  for (const bearing of [90, 0, 180, 270, 45, 135, 225, 315]) {
    const d = offset(c, km, bearing)
    if (+distanceKm(c, d).toFixed(1) !== km) continue
    const q = await estimate({
      service, pickupLat: c.lat, pickupLng: c.lng, dropLat: d.lat, dropLng: d.lng,
      ...(service === 'delivery' && kg > 0 ? { weightKg: kg } : {}),
    })
    if (q.outOfZone || !q.available) continue
    return q
  }
  return null
}

function compare(label, site, q) {
  const app = {}
  for (const v of q.vehicles || []) {
    if (v.overWeight) { app[v.name] = ''; continue }
    app[v.name] = String((v.fare || 0) - (v.parking || 0))
  }
  ok(JSON.stringify(Object.keys(site).sort()) === JSON.stringify(Object.keys(app).sort()),
    `${label}: same vehicles as the app`, `site ${Object.keys(site).join(',')} / app ${Object.keys(app).join(',')}`)
  for (const [name, fare] of Object.entries(site)) {
    if (!(name in app)) continue
    ok(fare === app[name], `${label}: ${name} ${fare ? `₹${fare}` : '(greyed)'} = app`, `app says ${app[name]}`)
  }
}

;(async () => {
  const client = await MongoClient.connect(mongoUri())
  try {
    const db = client.db()
    const zones = await db.collection('zones').find({ isActive: true }).toArray()
    const bySlug = new Map()
    for (const z of zones) {
      const name = String(z.city || z.name || '').trim()
      if (!name || TEST_NAME.test(name) || bySlug.has(citySlug(name))) continue
      bySlug.set(citySlug(name), z)
    }

    // The first render of each page's fare check: the city it opens on, at
    // its starting distance (and parcel size), for every vehicle it lists.
    const PAGES = ['/', '/fares', '/bike-taxi', '/auto-rickshaw', '/cab', '/parcel-delivery']
    let checked = 0
    for (const page of PAGES) {
      const fc = await fareCheckOn(page)
      ok(!!fc, `${page} has a fare check`)
      if (!fc) continue
      const z = bySlug.get(fc.city)
      ok(!!z, `${page}: opens on an active city`, fc.city)
      if (!z) continue
      const service = fc.service === 'parcel' ? 'delivery' : fc.service === 'ride' ? 'taxi' : null
      ok(!!service, `${page}: opens on rides or parcels`, fc.service)
      if (!service) continue
      if (page === '/parcel-delivery') ok(service === 'delivery' && fc.kg > 0, '/parcel-delivery opens on parcel fares for a parcel size', JSON.stringify({ service, kg: fc.kg }))
      const q = await appQuote(z, service, fc.km, fc.kg)
      ok(!!q, `${page}: the app quotes a ${fc.km} km ${service} in ${fc.city}`)
      if (!q) continue
      // Service pages show only their own vehicles (bike page: bikes), so
      // compare those; the home and fares pages list every vehicle.
      const only = ['/bike-taxi', '/auto-rickshaw', '/cab'].includes(page)
      if (only) q.vehicles = (q.vehicles || []).filter(v => v.name in fc.rows)
      compare(`${page} ${fc.city} ${service} ${fc.km} km${fc.kg ? ` ${fc.kg} kg` : ''}`, fc.rows, q)
      checked++
    }
    ok(checked >= 5, 'fare checks compared', String(checked))
  } finally {
    await client.close()
  }
  console.log(`\nwebsite fares vs app quote against ${BASE}: ${pass} passed, ${fail} failed`)
  for (const f of failures) console.log('  FAIL', f)
  process.exit(fail ? 1 : 0)
})().catch(e => { console.error('ERROR', e); process.exit(2) })
