// ─────────────────────────────────────────────────────────────────────────────
// Force-update settings per platform (contract C1).
//
// AppConfig.versions = { android: V, ios: V }, V = { latestVersion, minVersion,
// forceUpdate, message, storeUrl }. Older docs only have `version` (Android —
// the only platform the apps shipped on): it becomes versions.android on read,
// and iOS gets the defaults. `version` is always kept equal to versions.android
// for installed apps (rider ≤1.7.8, driver ≤1.6.7) that read only it.
// ─────────────────────────────────────────────────────────────────────────────

export type PlatformVersion = { latestVersion: string; minVersion: string; forceUpdate: boolean; message: string; storeUrl: string }
export const PLATFORMS = ['android', 'ios'] as const
export type Platform = typeof PLATFORMS[number]

export const VERSION_DEFAULT: PlatformVersion = { latestVersion: '1.0.0', minVersion: '1.0.0', forceUpdate: false, message: '', storeUrl: '' }
const VER_RE = /^\d{1,4}(\.\d{1,4}){0,3}$/

/** Checks one platform's settings from the admin. */
export function cleanVersion(v: any): { version: PlatformVersion } | { error: string } {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return { error: 'Invalid version settings' }
  const latestVersion = String(v.latestVersion ?? '1.0.0').trim()
  const minVersion = String(v.minVersion ?? '1.0.0').trim()
  if (!VER_RE.test(latestVersion) || !VER_RE.test(minVersion)) return { error: 'Versions must look like 1.4.0' }
  const storeUrl = String(v.storeUrl ?? '').trim()
  if (storeUrl && !/^https:\/\/[^\s]+$/i.test(storeUrl)) return { error: 'Store link must start with https://' }
  return { version: { latestVersion, minVersion, forceUpdate: v.forceUpdate === true, message: String(v.message ?? '').slice(0, 300), storeUrl: storeUrl.slice(0, 300) } }
}

/** A stored value read leniently: anything broken falls back to the default. */
function readVersion(v: any): PlatformVersion {
  const c = cleanVersion(v)
  return 'error' in c ? { ...VERSION_DEFAULT } : c.version
}

/** { android, ios } of a stored AppConfig doc (migrating old docs). */
export function versionsOf(cfg: any): Record<Platform, PlatformVersion> {
  const vs = cfg?.versions && typeof cfg.versions === 'object' ? cfg.versions : {}
  return {
    android: readVersion(vs.android && typeof vs.android === 'object' ? vs.android : cfg?.version),
    ios: readVersion(vs.ios),
  }
}

/** Checks a `versions` save; a platform left out keeps its stored value. */
export function cleanVersions(raw: any, current: Record<Platform, PlatformVersion>): { versions: Record<Platform, PlatformVersion> } | { error: string } {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return { error: 'Invalid version settings' }
  const out = { ...current }
  for (const p of PLATFORMS) {
    if (!(p in raw)) continue
    const c = cleanVersion(raw[p])
    if ('error' in c) return { error: `${p === 'ios' ? 'iOS' : 'Android'}: ${c.error}` }
    out[p] = c.version
  }
  return { versions: out }
}
