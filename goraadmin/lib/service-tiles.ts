// Rider home service tiles the admin can relabel, re-image or hide
// (AppConfig.services, settings → User App → Home service tiles).
//
// An empty list means "not customised": the rider app keeps its bundled tiles.
// A stored tile with imageUrl '' keeps the app's bundled artwork for it.
// Shared by the API (validation) and the admin page (defaults, preview), so
// nothing here may import server-only code.

export const SERVICE_TILE_KEYS = ['bike', 'auto', 'cab', 'rental', 'outstation', 'parcel', 'hire_driver', 'inquiry'] as const
export type ServiceTileKey = typeof SERVICE_TILE_KEYS[number]

// bgColor: the tile's background ('#RRGGBB'), '' = the app's own (soft blue).
export type ServiceTile = { key: ServiceTileKey; label: string; imageUrl: string; active: boolean; bgColor: string }

export const SERVICE_TILE_LABEL_MAX = 30
const IMAGE_URL_MAX = 500

/** The app's bundled tiles, in its home-grid order. `defaultImage` is a copy of
 *  the app's artwork under /public (preview only; never stored). */
export const DEFAULT_SERVICE_TILES: { key: ServiceTileKey; label: string; defaultImage: string }[] = [
  { key: 'bike', label: 'Bike', defaultImage: '/service-tiles/bike.png' },
  { key: 'auto', label: 'Auto', defaultImage: '/service-tiles/auto.png' },
  { key: 'cab', label: 'Cab', defaultImage: '/service-tiles/cab.png' },
  { key: 'rental', label: 'Rental', defaultImage: '/service-tiles/rental.png' },
  { key: 'outstation', label: 'Outstation', defaultImage: '/service-tiles/outstation.png' },
  { key: 'parcel', label: 'Parcel', defaultImage: '/service-tiles/parcel.png' },
  { key: 'hire_driver', label: 'Hire driver', defaultImage: '/service-tiles/hire_driver.png' },
  { key: 'inquiry', label: 'Inquiry', defaultImage: '' },
]

// An uploaded image (/api/upload → "/uploads/<name>.<png|jpg|webp|gif>"; not a
// PDF, which the same endpoint also takes) or a full https link.
const UPLOAD_RE = /^\/uploads\/[A-Za-z0-9_-][A-Za-z0-9._-]*\.(png|jpe?g|webp|gif)$/i
const HTTPS_RE = /^https:\/\/[^\s"'<>\\]+$/i

export function isTileImageUrl(v: string): boolean {
  if (v === '') return true
  if (v.length > IMAGE_URL_MAX) return false
  return (UPLOAD_RE.test(v) && !v.includes('..')) || HTTPS_RE.test(v)
}

/** Validates what the admin posted; returns the cleaned list or why not. */
export function cleanServiceTiles(v: unknown): { services: ServiceTile[] } | { error: string } {
  if (!Array.isArray(v)) return { error: 'Service tiles must be a list' }
  if (v.length > SERVICE_TILE_KEYS.length) return { error: 'Too many service tiles' }
  const seen = new Set<string>()
  const out: ServiceTile[] = []
  for (const raw of v) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return { error: 'Invalid service tile' }
    const t = raw as Record<string, unknown>
    const key = String(t.key ?? '')
    if (!(SERVICE_TILE_KEYS as readonly string[]).includes(key)) return { error: `Unknown service "${key.slice(0, 30)}"` }
    if (seen.has(key)) return { error: `Service "${key}" is listed twice` }
    seen.add(key)
    if (t.label != null && typeof t.label !== 'string') return { error: `Label for ${key} must be text` }
    const label = String(t.label ?? '').trim()
    if (label.length > SERVICE_TILE_LABEL_MAX) return { error: `Label for ${key} is longer than ${SERVICE_TILE_LABEL_MAX} characters` }
    if (t.imageUrl != null && typeof t.imageUrl !== 'string') return { error: `Image for ${key} must be a link` }
    const imageUrl = String(t.imageUrl ?? '').trim()
    if (!isTileImageUrl(imageUrl)) return { error: `Image for ${key} must be an uploaded image or an https:// link` }
    if (t.active != null && typeof t.active !== 'boolean') return { error: `Show/Hide for ${key} must be true or false` }
    const bgColor = String(t.bgColor ?? '').trim()
    if (bgColor && !/^#[0-9a-fA-F]{6}$/.test(bgColor)) return { error: `Background colour for ${key} must look like #E8F0FF` }
    out.push({ key: key as ServiceTileKey, label, imageUrl, active: t.active !== false, bgColor: bgColor.toUpperCase() })
  }
  return { services: out }
}
