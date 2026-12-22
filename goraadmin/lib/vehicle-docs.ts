// Documents for a vehicle a driver adds after registration (My vehicles →
// Add): the admin's active, required document types of category 'vehicle'
// that apply to the vehicle's type (Driver Documents → vehicle types). Each
// is the driver's own upload; both sides when the type asks for a back.
import DocumentType from '@/models/DocumentType'
import Upload from '@/models/Upload'
import { appliesTo } from './doc-types'
import { expiryDay, expiryEnd } from './doc-expiry'
import { PRIVATE_PREFIX } from './private-files'

export type VehicleDoc = { type: string; name: string; frontUrl: string; backUrl?: string; number?: string; expiry?: Date | null }

/** The vehicle documents the admin asks for a vehicle of this type. */
export async function requiredVehicleDocs(vehicleTypeName: string): Promise<any[]> {
  const rows: any[] = await DocumentType.find({ isActive: true, required: { $ne: false }, category: 'vehicle' }).sort({ order: 1 }).lean()
  return rows.filter(t => appliesTo(t, vehicleTypeName))
}

const NAME_RE = /^[0-9]{10,16}-[0-9a-f]{12}\.(png|jpe?g|webp|gif|pdf)$/i

/** Is `url` this driver's own uploaded image / PDF? */
async function ownUpload(url: string, driverId: string): Promise<boolean> {
  const name = url.startsWith(PRIVATE_PREFIX) ? url.slice(PRIVATE_PREFIX.length) : url.startsWith('/uploads/') ? url.slice('/uploads/'.length) : ''
  if (!NAME_RE.test(name)) return false
  const up: any = await Upload.findOne({ name }).select('ownerType ownerId mime').lean()
  return !!up && up.ownerType === 'driver' && String(up.ownerId) === String(driverId)
    && /^(image\/|application\/pdf)/.test(String(up.mime || ''))
}

/**
 * The posted documents checked against what the vehicle type needs:
 * { docs } to store on the vehicle, or { missing } (the types not given
 * properly) / { error }.
 */
export async function checkVehicleDocs(raw: any, vehicleTypeName: string, driverId: string):
  Promise<{ docs: VehicleDoc[] } | { missing: { type: string; name: string }[]; error: string }> {
  const required = await requiredVehicleDocs(vehicleTypeName)
  const posted: any[] = Array.isArray(raw) ? raw.slice(0, 20) : []
  const docs: VehicleDoc[] = []
  const missing: { type: string; name: string }[] = []
  const expiredNames: string[] = []
  const today = new Date(Date.now() + 330 * 60_000).toISOString().slice(0, 10)
  for (const t of required) {
    const p = posted.find(x => String(x?.type || '') === t.key)
    const frontUrl = String(p?.frontUrl ?? p?.url ?? '').trim()
    const backUrl = String(p?.backUrl ?? '').trim()
    const number = String(p?.number ?? '').trim().slice(0, 40)
    let ok = !!p && !!frontUrl && await ownUpload(frontUrl, driverId)
    if (ok && t.needsBack) ok = !!backUrl && await ownUpload(backUrl, driverId)
    if (ok && t.needsNumber !== false) ok = number.length >= 3
    let expiry: Date | null = null
    if (ok && t.needsExpiry) {
      // The app sends dd-MM-yyyy (its date picker); yyyy-MM-dd is read too
      // (lib/doc-expiry). It must be after today (IST): a document ending
      // today would block the captain tomorrow (2026-12-22; was: today
      // allowed). A past or unreadable date is not accepted. Stored as the
      // instant that day ends.
      const day = expiryDay(String(p?.expiry ?? p?.expiryDate ?? '').trim())
      ok = !!day && day > today
      if (!ok && day) expiredNames.push(t.name)
      expiry = ok && day ? new Date(expiryEnd(day)) : null
    }
    if (!ok) { missing.push({ type: t.key, name: t.name }); continue }
    docs.push({ type: t.key, name: t.name, frontUrl, ...(t.needsBack ? { backUrl } : {}), ...(t.needsNumber !== false ? { number } : {}), ...(t.needsExpiry ? { expiry } : {}) })
  }
  if (missing.length) {
    return {
      missing,
      error: `Upload these documents for the vehicle: ${missing.map(m => m.name).join(', ')}`
        + (expiredNames.length ? `. The expiry date of ${expiredNames.join(', ')} is today or already past — upload the renewed document.` : ''),
    }
  }
  return { docs }
}
