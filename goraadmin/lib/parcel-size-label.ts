// Server only (reads the AppConfig model): the parcel size name a booking stores.
import AppConfig from '@/models/AppConfig'
import { parcelSizesOf } from './parcel-sizes'

/**
 * What a booking stores as `packageSize`: the name of the size whose key the
 * app sent ("medium" → "Medium"), looked up in the admin's current list. Old
 * apps' S / M / L and anything unknown are kept as sent (trimmed, ≤ 30).
 */
export async function packageSizeLabel(raw: any): Promise<string> {
  const v = String(raw ?? '').trim().slice(0, 30)
  if (!v) return ''
  try {
    const cfg: any = await AppConfig.findOne({ app: 'user' }).select('parcel').lean()
    const hit = parcelSizesOf(cfg?.parcel).find(s => s.key === v)
    return hit ? hit.label : v
  } catch {
    return v
  }
}
