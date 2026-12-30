import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { withCors, corsOptions } from '@/lib/cors'
import AppConfig from '@/models/AppConfig'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { requireAdmin } from '@/lib/auth'
import { auditAdmin } from '@/lib/admin-audit'
import { getSettingsAsync } from '@/lib/settings'
import { cleanServiceTiles } from '@/lib/service-tiles'
import { cleanParcelSizes, parcelSizesOf } from '@/lib/parcel-sizes'
import { rideInvoiceCompany } from '@/lib/ride-invoice'
import { cleanVersion, cleanVersions, versionsOf } from '@/lib/app-versions'
import { legalLinks, legalVersions } from '@/lib/legal'

// Only these top-level sections of the AppConfig document may be written. The
// dashboard posts the whole doc back (with _id / timestamps / __v) — anything
// outside this list is dropped rather than $set.
const WRITABLE_KEYS = ['banners', 'offers', 'coupons', 'places', 'faqs', 'whyChooseUs', 'support', 'referral', 'version', 'versions', 'services', 'parcel'] as const
const APPS = ['user', 'driver']

export async function OPTIONS() { return corsOptions() }

// Force update: the apps compare their own version with `versions[platform]`
// (C1; older apps: `version` = versions.android): below minVersion — or
// forceUpdate with a newer latestVersion — they block with `message` and a
// button to storeUrl (none when it is empty). lib/app-versions.
const PLATFORM_Q = ['android', 'ios']

// GET /api/app-config?app=user  → returns the config (creates a default doc if none)
//   config.services: the admin's home service tiles ([] = the app keeps its own).
//   config.parcel.sizes: parcel sizes [{key, label, maxKg, note}] — always a
//                    list (the defaults when the admin saved none).
//   config.company:  legal name / GSTIN / address / SAC / GST % for the ride
//                    invoice (settings.general; read-only here, also top-level).
//   config.versions: { android, ios } force-update settings (C1); config.version
//                    = versions.android for installed apps. Also top-level.
//   config.links:    { privacyUrl, termsUrl, supportUrl, deleteAccountUrl } (C1).
//   config.legal:    { privacyUrl, termsUrl, termsVersion, privacyVersion } (C6).
//   &platform=android|ios is accepted (optional); the response is the same.
export async function GET(req: NextRequest) {
  try {
    await connectDB()
    const app = req.nextUrl.searchParams.get('app') || 'user'
    if (!APPS.includes(app)) return withCors({ error: 'Unknown app' }, 400)
    let cfg: any = await AppConfig.findOne({ app }).lean()
    if (!cfg) {
      cfg = (await AppConfig.create({ app })).toObject()
    }
    const platform = req.nextUrl.searchParams.get('platform')
    if (platform && !PLATFORM_Q.includes(platform)) return withCors({ error: 'Unknown platform' }, 400)
    let settings: any = {}
    try { settings = (await getSettingsAsync()) || {} } catch { /* company falls back in the app */ }
    const general: any = settings?.general || {}
    const company = rideInvoiceCompany(general)
    // Public pages served by this site (app/(site)/privacy, /terms, /support, /delete-account).
    const links = legalLinks()
    const legal = { privacyUrl: links.privacyUrl, termsUrl: links.termsUrl, ...legalVersions(settings) }
    const versions = versionsOf(cfg)
    const parcel = app === 'user' ? { parcel: { sizes: parcelSizesOf(cfg.parcel) } } : {}
    return withCors({
      config: { ...cfg, services: Array.isArray(cfg.services) ? cfg.services : [], ...parcel, company, legal, version: versions.android, versions, links },
      company, versions, links, legal,
    })
  } catch (e: any) {
    console.error('[api/app-config]', e)
    return withCors({ error: e.message }, 500)
  }
}

// POST /api/app-config  body: { app, ...sections }  → upsert (admin + password)
export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const pwdDenied = await requireAdminPassword(req); if (pwdDenied) return pwdDenied
    await connectDB()
    let body: any
    try { body = await req.json() } catch { return withCors({ error: 'Invalid request' }, 400) }
    if (!body || typeof body !== 'object' || Array.isArray(body)) return withCors({ error: 'Invalid request' }, 400)
    const app = body.app || 'user'
    if (!APPS.includes(app)) return withCors({ error: 'Unknown app' }, 400)
    const set: Record<string, any> = {}
    for (const k of WRITABLE_KEYS) if (k in body) set[k] = body[k]
    if (!Object.keys(set).length) return withCors({ error: 'Nothing to update' }, 400)
    // versions (per platform) wins over version; either way `version` and
    // versions.android stay equal, and a platform not sent keeps its value.
    if ('versions' in set || 'version' in set) {
      const current = versionsOf(await AppConfig.findOne({ app }).select('version versions').lean())
      let next = current
      if ('versions' in set) {
        const v = cleanVersions(set.versions, current)
        if ('error' in v) return withCors({ error: v.error }, 400)
        next = v.versions
      } else {
        const v = cleanVersion(set.version)
        if ('error' in v) return withCors({ error: v.error }, 400)
        next = { ...current, android: v.version }
      }
      set.versions = next
      set.version = next.android
    }
    if ('parcel' in set) {
      const p = cleanParcelSizes(set.parcel?.sizes)
      if ('error' in p) return withCors({ error: p.error }, 400)
      set.parcel = { sizes: p.sizes }
    }
    if ('services' in set) {
      const t = cleanServiceTiles(set.services)
      if ('error' in t) return withCors({ error: t.error }, 400)
      set.services = t.services
    }
    const cfg = await AppConfig.findOneAndUpdate(
      { app },
      { $set: set },
      { returnDocument: 'after', upsert: true, setDefaultsOnInsert: true },
    ).lean()
    await auditAdmin(req, (await requireAdmin(req)), 'app_config.save', {
      target: app,
      summary: `Saved ${Object.keys(set).join(', ')}`,
      ...('services' in set || 'parcel' in set ? { details: { ...('services' in set ? { services: set.services } : {}), ...('parcel' in set ? { parcel: set.parcel } : {}) } } : {}),
    })
    return withCors({ config: cfg })
  } catch (e: any) {
    return withCors({ error: e?.name === 'ValidationError' || e?.name === 'CastError' ? 'Invalid config' : 'Could not save config' }, 400)
  }
}
