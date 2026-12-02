// Parcel package sizes the rider picks from (Admin → Settings → User app →
// Parcel sizes). Each size is a weight limit: the rider app quotes and books
// the parcel at the size's maxKg (the delivery per-kg charge uses it). An
// empty / missing list means these defaults.

export type ParcelSize = { key: string; label: string; maxKg: number; note: string }

export const DEFAULT_PARCEL_SIZES: ParcelSize[] = [
  { key: 'small', label: 'Small', maxKg: 5, note: 'Documents, keys, phone' },
  { key: 'medium', label: 'Medium', maxKg: 10, note: 'Shoebox, laptop, bag' },
]

export const PARCEL_SIZE_LIMITS = { min: 1, max: 6, minKg: 1, maxKg: 50, label: 20, note: 60 } as const

/** The sizes to serve: the saved list when it has any, else the defaults. */
export function parcelSizesOf(saved: any): ParcelSize[] {
  const list = Array.isArray(saved?.sizes) ? saved.sizes : []
  const c = cleanParcelSizes(list)
  return 'sizes' in c && c.sizes.length ? c.sizes : DEFAULT_PARCEL_SIZES
}

/**
 * The admin's list, checked: 1–6 sizes, a label (≤ 20) and a whole-kg limit
 * (1–50) each, an optional note (≤ 60), kg limits strictly increasing so
 * "Small" is never heavier than "Medium". Keys come from the labels.
 */
export function cleanParcelSizes(v: any): { sizes: ParcelSize[] } | { error: string } {
  if (!Array.isArray(v)) return { error: 'Parcel sizes must be a list' }
  if (v.length < PARCEL_SIZE_LIMITS.min) return { error: 'Add at least one parcel size' }
  if (v.length > PARCEL_SIZE_LIMITS.max) return { error: `At most ${PARCEL_SIZE_LIMITS.max} parcel sizes` }
  const out: ParcelSize[] = []
  const keys = new Set<string>()
  for (const s of v) {
    const label = String(s?.label ?? '').trim()
    if (!label) return { error: 'Every parcel size needs a name' }
    if (label.length > PARCEL_SIZE_LIMITS.label) return { error: `Size name "${label.slice(0, 20)}…" is too long (max ${PARCEL_SIZE_LIMITS.label})` }
    const kg = Number(s?.maxKg)
    if (!Number.isFinite(kg) || kg < PARCEL_SIZE_LIMITS.minKg || kg > PARCEL_SIZE_LIMITS.maxKg || Math.round(kg) !== kg) {
      return { error: `${label}: weight limit must be a whole number of kg from ${PARCEL_SIZE_LIMITS.minKg} to ${PARCEL_SIZE_LIMITS.maxKg}` }
    }
    const note = String(s?.note ?? '').trim()
    if (note.length > PARCEL_SIZE_LIMITS.note) return { error: `${label}: note is too long (max ${PARCEL_SIZE_LIMITS.note})` }
    if (out.length && kg <= out[out.length - 1].maxKg) return { error: 'List sizes from lightest to heaviest (each limit above the one before)' }
    let key = label.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '') || `size_${out.length + 1}`
    while (keys.has(key)) key = `${key}_${out.length + 1}`
    keys.add(key)
    out.push({ key, label, maxKg: kg, note })
  }
  return { sizes: out }
}

