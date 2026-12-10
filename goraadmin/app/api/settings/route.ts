import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { getSettings, invalidateSettingsCache, readSettingsFile } from '@/lib/settings'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { maskSettings, unmaskSettings, maskSecret, isMasked, SECRET_PATHS } from '@/lib/settings-secrets'
import { cleanRideGstPercent } from '@/lib/ride-invoice'
import { cleanFreeCancelSeconds } from '@/lib/fares-policy'

// Secrets are masked (bullets + last 4) on the way out; a masked value posted
// back is replaced with the stored one (lib/settings-secrets).

// The sections POST may change. Each page sends only its own section(s); every
// other key is ignored. franchise / driverPlans / captainPass / parking have
// their own routes (confirmations, audit, driver notices).
const SECTIONS = ['general', 'payment', 'maps', 'sms', 'mail', 'firebase', 'services', 'driverApp', 'support', 'fares'] as const

const isPlain = (v: any) => !!v && typeof v === 'object' && !Array.isArray(v)
const blank = (v: any) => v === undefined || v === null || v === ''
function getPath(o: any, p: string): any {
  return p.split('.').reduce((a, k) => (a && typeof a === 'object' ? a[k] : undefined), o)
}
function setPathCreate(o: any, p: string, v: any) {
  const parts = p.split('.')
  let cur = o
  for (const k of parts.slice(0, -1)) {
    if (!isPlain(cur[k])) cur[k] = {}
    cur = cur[k]
  }
  cur[parts[parts.length - 1]] = v
}

export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    let settings: any = await Settings.findOne({ key: 'global' }).lean()
    if (!settings) {
      // First run: seed Mongo from the legacy JSON file.
      const fallback = getSettings()
      const created: any = await Settings.create({ key: 'global', ...fallback })
      settings = created.toObject ? created.toObject() : created
    }
    const out = maskSettings(settings)
    // A secret Mongo leaves empty still works from data/settings.json (lib/
    // settings): show it masked too, so saving the page untouched posts the
    // mask (kept) and not '' (which would now clear it).
    const cleared = new Set<string>(Array.isArray(settings.cleared) ? settings.cleared : [])
    const file = readSettingsFile()
    for (const p of SECRET_PATHS) {
      if (!blank(getPath(settings, p)) || cleared.has(p)) continue
      const fv = getPath(file, p)
      if (typeof fv === 'string' && fv) setPathCreate(out, p, maskSecret(fv))
    }
    delete out.cleared
    return NextResponse.json(out)
  } catch (e) {
    console.error('[settings GET]', e)
    return NextResponse.json({ error: 'Failed to read settings' }, { status: 500 })
  }
}

export async function POST(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    // Changing settings needs the admin's password again (panel prompts for it).
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    await connectDB()
    const body = await req.json().catch(() => null)
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      return NextResponse.json({ error: 'Invalid settings' }, { status: 400 })
    }
    // Only the sections named in the request (SECTIONS), each merged into what
    // is stored: a page saving its own section can no longer put back another
    // page's old values (franchise, Captain Pass modes and parking have their
    // own routes and are never taken from here).
    const rest: any = {}
    for (const s of SECTIONS) {
      if (!(s in body)) continue
      if (!isPlain(body[s])) return NextResponse.json({ error: `Invalid ${s} settings` }, { status: 400 })
      rest[s] = body[s]
    }
    if (!Object.keys(rest).length) return NextResponse.json({ error: 'Nothing to save' }, { status: 400 })
    const current: any = await Settings.findOne({ key: 'global' }).lean()

    // Secrets: '' sent for one that is set now (in Mongo, or still from the
    // JSON file) is an explicit clear, recorded in `cleared` so lib/settings
    // does not fall back to the file; a new real value un-clears it; a masked
    // value is the unchanged stored one.
    const file = readSettingsFile()
    const cleared = new Set<string>(Array.isArray(current?.cleared) ? current.cleared : [])
    for (const p of SECRET_PATHS) {
      if (!(p.split('.')[0] in rest)) continue
      const raw = getPath(rest, p)
      if (raw === undefined || raw === null || isMasked(raw)) continue
      if (raw === '') {
        const now = !blank(getPath(current, p)) ? getPath(current, p) : getPath(file, p)
        if (!blank(now)) cleared.add(p)
      } else {
        cleared.delete(p)
      }
    }
    unmaskSettings(rest, current || {})

    for (const s of Object.keys(rest)) rest[s] = { ...(isPlain(current?.[s]) ? current[s] : {}), ...rest[s] }

    // GST % printed on ride invoices (breakdown only, never a fare): 0–28, or
    // blank for the default (lib/ride-invoice).
    if (rest.general && 'rideGstPercent' in rest.general) {
      const r = cleanRideGstPercent(rest.general.rideGstPercent)
      if ('error' in r) return NextResponse.json({ error: r.error }, { status: 400 })
      if (r.value === undefined) delete rest.general.rideGstPercent
      else rest.general.rideGstPercent = r.value
    }
    // The money switches (settings.fares) are saved one at a time from
    // different pages: merged into what is stored (above), then checked.
    if (rest.fares && 'freeCancelSeconds' in rest.fares) {
      const fc = cleanFreeCancelSeconds(rest.fares.freeCancelSeconds)
      if ('error' in fc) return NextResponse.json({ error: fc.error }, { status: 400 })
      rest.fares.freeCancelSeconds = fc.value
    }

    const set: any = { ...rest }
    const unset: any = {}
    if (cleared.size) set.cleared = Array.from(cleared)
    else if (current?.cleared) unset.cleared = 1
    const settings = await Settings.findOneAndUpdate(
      { key: 'global' },
      { $set: set, ...(Object.keys(unset).length ? { $unset: unset } : {}), $setOnInsert: { key: 'global' } },
      { upsert: true, new: true }
    ).lean() as any
    invalidateSettingsCache()
    const out = maskSettings(settings)
    delete out.cleared
    return NextResponse.json({ success: true, settings: out })
  } catch (e) {
    console.error('[settings POST]', e)
    // No file fallback any more: re-reading the body here used to write `{}`
    // over data/settings.json.
    return NextResponse.json({ error: 'Failed to save settings' }, { status: 500 })
  }
}
