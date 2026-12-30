#!/usr/bin/env node
// Public website checks (app/(site)). Read-only: only GET requests.
//   BASE=http://127.0.0.1:3200 node scripts/test-website.js
//   BASE=https://goracabs.com   node scripts/test-website.js
// Checks every page, every internal link and image they reference, the SEO
// tags, the admin pages still being behind the login, the legal pages'
// markers, robots.txt / sitemap.xml and the 404 page.
const BASE = (process.env.BASE || 'http://127.0.0.1:3200').replace(/\/$/, '')

const PAGES = [
  '/', '/bike-taxi', '/auto-rickshaw', '/cab', '/rental', '/outstation', '/parcel-delivery', '/hire-a-driver',
  '/fares', '/captain', '/safety', '/faq', '/about', '/contact', '/download',
  '/support', '/privacy', '/terms', '/delete-account',
]
// Admin pages (and the admin's support tools) must still bounce to /login.
const PROTECTED = ['/dashboard', '/users', '/drivers', '/rides', '/services', '/settings/general', '/support/chats', '/zones', '/finance']

let pass = 0, fail = 0
const failures = []
function ok(cond, name, extra = '') {
  if (cond) { pass++ } else { fail++; failures.push(`${name}${extra ? ` — ${extra}` : ''}`) }
}

async function get(path, opts = {}) {
  const res = await fetch(BASE + path, { redirect: 'manual', headers: { 'user-agent': 'gora-site-test' }, ...opts })
  const ct = res.headers.get('content-type') || ''
  const body = ct.includes('text') || ct.includes('json') || ct.includes('xml') ? await res.text() : Buffer.from(await res.arrayBuffer())
  return { status: res.status, location: res.headers.get('location') || '', ct, body, headers: res.headers }
}

const attr = (html, re) => { const m = html.match(re); return m ? m[1] : '' }
const all = (html, re) => Array.from(html.matchAll(re)).map(m => m[1])
const decode = s => s.replace(/&amp;/g, '&').replace(/&#x27;/g, "'").replace(/&quot;/g, '"')

;(async () => {
  const links = new Set()
  const images = new Set()

  const fareChecks = []

  for (const p of PAGES) {
    const r = await get(p)
    ok(r.status === 200, `${p} returns 200`, `got ${r.status} ${r.location}`)
    if (r.status !== 200) continue
    const html = r.body
    const title = decode(attr(html, /<title>([^<]*)<\/title>/))
    ok(/Gora Cabs/.test(title), `${p} title mentions Gora Cabs`, title)
    ok(!/Gora Cabs.*\|.*Gora Cabs/.test(title), `${p} title has the brand once`, title)
    ok(!!attr(html, /<meta name="description" content="([^"]+)"/), `${p} has a meta description`)
    const h1s = (html.match(/<h1[\s>]/g) || []).length
    ok(h1s === 1, `${p} has exactly one h1`, `found ${h1s}`)
    ok(/<html lang="en"/.test(html), `${p} html lang`)
    ok(/id="main"/.test(html), `${p} has the main landmark`)
    ok(/Skip to content/.test(html), `${p} has a skip link`)
    // Site chrome
    ok(/aria-label="Main"/.test(html) && /<footer/.test(html), `${p} has the site header and footer`)
    // Never print junk or the old placeholders
    const text = html.replace(/<script[\s\S]*?<\/script>/g, '').replace(/<style[\s\S]*?<\/style>/g, '')
    for (const bad of ['undefined', 'NaN', '[object Object]', '98765 43210', '9876543210', 'support@goracabs.com', 'lorem ipsum']) {
      ok(!text.includes(bad), `${p} does not show "${bad}"`)
    }
    if (!['/support', '/privacy', '/terms', '/delete-account'].includes(p)) {
      ok(attr(html, /<link rel="canonical" href="([^"]+)"/) === `https://goracabs.com${p === '/' ? '' : p}` ||
         attr(html, /<link rel="canonical" href="([^"]+)"/) === `https://goracabs.com${p}`, `${p} canonical URL`, attr(html, /<link rel="canonical" href="([^"]+)"/))
      ok(/<meta property="og:image" content="https:\/\/goracabs\.com\/site\/og\.jpg"/.test(html), `${p} og:image`)
    }
    // Every image has an alt attribute
    const imgs = html.match(/<img\b[^>]*>/g) || []
    ok(imgs.every(t => /\balt="/.test(t)), `${p} every <img> has alt`, imgs.filter(t => !/\balt="/.test(t)).slice(0, 2).join(' '))
    // JSON-LD parses
    for (const j of all(html, /<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)) {
      let parsed = null
      try { parsed = JSON.parse(j) } catch { /* */ }
      ok(!!parsed && parsed['@context'] === 'https://schema.org', `${p} JSON-LD is valid`)
    }
    // Fare check: every price it prints is a whole positive rupee amount
    // ('' = the vehicle is greyed out or priced in the app only).
    if (/data-fare-check=/.test(html)) {
      fareChecks.push(p)
      const fares = all(html, /data-fare="([^"]*)"/g)
      ok(fares.length > 0, `${p} fare check lists vehicles`)
      ok(fares.every(f => f === '' || /^[1-9]\d*$/.test(f)), `${p} fare check prices are whole rupees`, fares.join(','))
      ok(!/₹0(?![.\d])/.test(text), `${p} never shows ₹0`)
    }
    for (const h of all(html, /href="(\/[^"#?]*)/g)) if (!h.startsWith('/_next')) links.add(h)
    for (const s of all(html, /src="(\/site\/[^"]+)"/g)) images.add(s)
    for (const s of all(html, /url\((\/site\/[^)]+)\)/g)) images.add(s)
    // Store links point at the two real listings only
    for (const h of all(html, /href="(https:\/\/play\.google\.com[^"]+)"/g)) {
      ok(/id=com\.gora\.gora_cabs$|id=com\.goracaptain\.app$/.test(decode(h)), `${p} Play link is one of ours`, h)
    }
  }

  // Page-specific content
  const home = (await get('/')).body
  ok(home.includes('ek tap mein book karo'), 'home hero headline')
  ok(['Bike taxi', 'Auto rickshaw', 'Cab rides', 'Rentals by the hour', 'Outstation trips', 'Parcel delivery', 'Hire a driver', 'Fares'].every(l => home.includes(`>${l}<`)), 'home shows the 7 service cards and the Fares card')
  ok(/src="\/site\/vehicles\/(bike|auto|cab|sedan|suv)\.webp"/.test(home), 'home uses the realistic vehicle photos')
  ok(!/\/site\/(icon|vehicle)-[a-z_]+\.webp/.test(home), 'home no longer uses the cartoon icons')
  ok(fareChecks.includes('/') && fareChecks.includes('/fares'), 'home and /fares have the fare check', fareChecks.join(' '))
  ok(['/bike-taxi', '/auto-rickshaw', '/cab', '/parcel-delivery', '/outstation'].every(p => fareChecks.includes(p)), 'ride, parcel and outstation pages have a fare check', fareChecks.join(' '))
  const faresPage = (await get('/fares')).body
  ok(/rate card/i.test(faresPage) && /Base \(2 km\)/.test(faresPage), '/fares shows rate cards')
  ok(home.includes('ride PIN') || home.includes('Ride PIN'), 'home mentions the ride PIN')
  const captain = (await get('/captain')).body
  ok(/Captain Pass/.test(captain), 'captain page explains Captain Pass')
  ok(/Install Gora Captain from Google Play/.test(captain), 'captain page has join steps')
  const privacy = (await get('/privacy')).body
  ok(/data-legal-version="\d{4}-\d{2}-\d{2}"/.test(privacy), 'privacy keeps its version marker')
  ok(/Digital Personal Data Protection Act/.test(privacy), 'privacy text unchanged (DPDP section present)')
  const terms = (await get('/terms')).body
  ok(/data-legal-version="\d{4}-\d{2}-\d{2}"/.test(terms), 'terms keeps its version marker')
  ok(/Do not send illegal, dangerous or restricted items/.test(terms), 'terms parcel clause present')
  const support = (await get('/support')).body
  ok(/data-support-contact/.test(support) && /data-grievance/.test(support), 'support keeps contact + grievance blocks')
  const del = (await get('/delete-account')).body
  ok(/<form|button/.test(del), 'delete-account still has its form')

  // Internal links resolve
  for (const l of links) {
    const r = await get(l)
    const okStatus = r.status === 200 || (l === '/admin' && r.status === 307)
    ok(okStatus, `link ${l} resolves`, `got ${r.status} ${r.location}`)
  }
  ok(links.size >= 25, 'pages link to at least 25 internal URLs', String(links.size))
  // The city pages were removed: nothing links to them, old URLs redirect.
  ok(![...links].some(l => l.startsWith('/cities')), 'no page links to /cities', [...links].filter(l => l.startsWith('/cities')).join(' '))
  const oldCities = await get('/cities')
  ok(oldCities.status === 308 && oldCities.location.replace(/^https?:\/\/[^/]+/, '') === '/', '/cities redirects home', `${oldCities.status} ${oldCities.location}`)
  const oldCity = await get('/cities/jodhpur')
  ok(oldCity.status === 308 && /\/fares$/.test(oldCity.location), '/cities/<city> redirects to /fares', `${oldCity.status} ${oldCity.location}`)

  // Images exist and are images
  for (const s of images) {
    const r = await get(s)
    ok(r.status === 200 && /image\//.test(r.ct), `image ${s}`, `${r.status} ${r.ct}`)
  }
  ok(images.size >= 20, 'pages use at least 20 site images', String(images.size))

  // Admin stays protected; /admin is a shortcut
  for (const p of PROTECTED) {
    const r = await get(p)
    ok(r.status === 307 && /\/login$/.test(r.location), `${p} still needs admin login`, `${r.status} ${r.location}`)
  }
  const adm = await get('/admin')
  ok(adm.status === 307 && /\/dashboard$/.test(adm.location), '/admin → /dashboard', `${adm.status} ${adm.location}`)
  const login = await get('/login')
  ok(login.status === 200, '/login page still opens')

  // robots / sitemap / icons / 404
  const robots = await get('/robots.txt')
  ok(robots.status === 200 && /Disallow: \/api\//.test(robots.body) && /Disallow: \/dashboard/.test(robots.body) && /Sitemap: https:\/\/goracabs\.com\/sitemap\.xml/.test(robots.body), 'robots.txt')
  const sm = await get('/sitemap.xml')
  ok(sm.status === 200 && PAGES.every(p => sm.body.includes(`<loc>https://goracabs.com${p === '/' ? '' : p}</loc>`) || (p === '/' && sm.body.includes('<loc>https://goracabs.com/</loc>'))), 'sitemap lists every page')
  ok(!/dashboard|login|zone-panel/.test(sm.body), 'sitemap has no admin URLs')
  ok(!/\/cities/.test(sm.body), 'sitemap has no city pages')
  const icon = await get('/icon.png')
  ok(icon.status === 200 && /image\/png/.test(icon.ct), 'favicon /icon.png')
  const nf = await get('/no-such-page-xyz')
  ok(nf.status === 404, '404 status for an unknown page', String(nf.status))
  ok(typeof nf.body === 'string' && nf.body.includes('Yeh raasta kahin nahi jaata'), '404 page is the branded one')
  // Security headers still on the website
  const hh = (await get('/')).headers
  ok(/frame-ancestors 'none'/.test(hh.get('content-security-policy') || ''), 'CSP frame-ancestors on the website')
  // nginx adds the header too, so a proxied response carries it twice ("nosniff, nosniff")
  ok(/^nosniff(,\s*nosniff)*$/.test(hh.get('x-content-type-options') || ''), 'nosniff on the website')

  console.log(`\nwebsite checks against ${BASE}: ${pass} passed, ${fail} failed`)
  for (const f of failures) console.log('  FAIL', f)
  process.exit(fail ? 1 : 0)
})().catch(e => { console.error('ERROR', e); process.exit(2) })
