import fs from 'fs'
import path from 'path'

// ─────────────────────────────────────────────────────────────────────────────
// Platform settings. The admin panel writes them to Mongo (Settings{key:'global'});
// data/settings.json is the legacy store. They had diverged, so the source of
// truth is now Mongo, with the JSON file used only for fields Mongo leaves empty
// (null / undefined / '') — e.g. a Maps key that was only ever saved to the file.
// A secret the admin explicitly cleared (Settings.cleared) is the exception: it
// stays empty even if the file has a value.
//
//   getSettingsAsync()  Mongo-first merged view, cached in memory for CACHE_MS.
//   getSettings()       sync, for legacy callers: the last merged view if one is
//                       cached (and refreshes it in the background), else the
//                       JSON file. Prefer the async variant in new code.
//   invalidateSettingsCache()  call after writing Settings.
// ─────────────────────────────────────────────────────────────────────────────

const settingsPath = path.join(process.cwd(), 'data', 'settings.json')
const CACHE_MS = 30_000

let cache: { value: any; at: number } | null = null
let inflight: Promise<any> | null = null

function readFile(): any {
  try { return JSON.parse(fs.readFileSync(settingsPath, 'utf-8')) } catch { return {} }
}

/** The legacy JSON file as is (for the settings route: which secrets the file
 *  still supplies). */
export function readSettingsFile(): any { return readFile() }

function getPath(o: any, p: string): any {
  return p.split('.').reduce((a, k) => (a && typeof a === 'object' ? a[k] : undefined), o)
}
function setPath(o: any, p: string, v: any) {
  const parts = p.split('.')
  let cur = o
  for (const k of parts.slice(0, -1)) {
    if (!cur[k] || typeof cur[k] !== 'object') return   // nothing there to blank
    cur = cur[k]
  }
  cur[parts[parts.length - 1]] = v
}

function isEmpty(v: any) { return v === undefined || v === null || v === '' }
function isPlainObject(v: any) {
  return !!v && typeof v === 'object' && !Array.isArray(v) && !(v instanceof Date) && !v._bsontype
}

/** base ⊕ over: values from `over` win unless empty; nested objects merge. */
function mergeSettings(base: any, over: any): any {
  if (!isPlainObject(over)) return isEmpty(over) ? base : over
  const out: any = isPlainObject(base) ? { ...base } : {}
  for (const [k, v] of Object.entries(over)) {
    if (isPlainObject(v)) out[k] = mergeSettings(out[k], v)
    else if (!isEmpty(v)) out[k] = v
  }
  return out
}

async function load(): Promise<any> {
  const file = readFile()
  let db: any = null
  try {
    const { connectDB } = await import('./mongodb')
    const Settings = (await import('@/models/Settings')).default as any
    await connectDB()
    db = await Settings.findOne({ key: 'global' }).lean()
  } catch {
    // Mongo unreachable: the file (and the last cache) stand in.
    if (cache) return cache.value
  }
  if (db) {
    const { _id, __v, createdAt, updatedAt, key, cleared, ...rest } = db
    const merged = mergeSettings(file, rest)
    // A secret the admin cleared in Settings (POST /api/settings records the
    // path in `cleared`) stays empty: the file's old value must not come back.
    if (Array.isArray(cleared)) {
      for (const p of cleared) if (typeof p === 'string' && isEmpty(getPath(rest, p))) setPath(merged, p, '')
    }
    return merged
  }
  return file
}

export async function getSettingsAsync(): Promise<any> {
  if (cache && Date.now() - cache.at < CACHE_MS) return cache.value
  if (!inflight) {
    inflight = load()
      .then(v => { cache = { value: v, at: Date.now() }; return v })
      .finally(() => { inflight = null })
  }
  return inflight
}

export function getSettings(): any {
  if (cache) {
    if (Date.now() - cache.at >= CACHE_MS) getSettingsAsync().catch(() => {})
    return cache.value
  }
  getSettingsAsync().catch(() => {})
  return readFile()
}

export function invalidateSettingsCache() { cache = null }
