export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { missingRequiredDocs } from '@/lib/doc-types'
import { registrationLocked, LOCKED_CODE } from '@/lib/driver-registration'
import { uploadRef, isPrivateUpload } from '@/lib/ride-view'
import { expiredOnArrival, DOC_EXPIRED_DATE } from '@/lib/doc-expiry'

export async function OPTIONS() {
  return corsOptions()
}

// POST { documents: [{ name, type (document key), number?, frontUrl, backUrl?, expiryDate? }], finish? }
// Every REQUIRED document the admin set up (Settings → Driver App →
// Registration documents) for this driver's vehicle type must be complete —
// photo(s), number and expiry as that document asks — or nothing is saved.
// It used to accept whatever the app sent.
//
// An expiry date that is today or already past (IST) is refused for every
// document type that asks for one (400 DOC_EXPIRED_DATE {docs: [{type, name,
// expiryDate}]}): such a captain would be blocked right after approval.
// Document types without an expiry are not checked.
//
// finish: true (current driver app — registration has no bank step any more):
// the registration is submitted for review right here. Without it (older app
// builds) the driver goes on to the bank step as before.
/** 400 DOC_EXPIRED_DATE for the documents about to be stored, or null. */
async function expiredRefusal(docs: any[]) {
  const expired = await expiredOnArrival(docs)
  if (!expired.length) return null
  return withCors({
    error: expired.length === 1
      ? `${expired[0].name}: the expiry date ${expired[0].expiryDate} is today or already past. Upload the renewed document with its new expiry date.`
      : `These documents have an expiry date that is today or already past: ${expired.map(e => `${e.name} (${e.expiryDate})`).join(', ')}. Upload the renewed documents with their new expiry dates.`,
    code: DOC_EXPIRED_DATE, docs: expired, missing: expired.map(e => e.type),
  }, 400)
}

export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const { documents, finish } = await req.json()
    if (!documents || !Array.isArray(documents) || documents.length === 0) {
      return withCors({ error: 'Documents are required' }, 400)
    }

    // Every image must be a file uploaded through /api/upload.
    const docsIn: any[] = []
    for (const doc of documents.slice(0, 30)) {
      const front = uploadRef(doc?.frontUrl || doc?.fileUrl, req)
      if (!front) return withCors({ error: `${doc?.name || 'Document'}: upload the photo again`, code: 'BAD_FILE_URL' }, 400)
      // C9: KYC images are private uploads only — a public /uploads/ link is refused.
      if (!isPrivateUpload(front)) return withCors({ error: `${doc?.name || 'Document'}: upload the photo again`, code: 'PRIVATE_UPLOAD_REQUIRED' }, 400)
      let back: string | undefined
      if (doc?.backUrl) {
        const b2 = uploadRef(doc.backUrl, req)
        if (!b2) return withCors({ error: `${doc?.name || 'Document'}: upload the back photo again`, code: 'BAD_FILE_URL' }, 400)
        if (!isPrivateUpload(b2)) return withCors({ error: `${doc?.name || 'Document'}: upload the back photo again`, code: 'PRIVATE_UPLOAD_REQUIRED' }, 400)
        back = b2
      }
      docsIn.push({
        name: String(doc.name || '').slice(0, 80),
        type: doc.type ? String(doc.type).slice(0, 60) : undefined,
        number: doc.number != null ? String(doc.number).slice(0, 60) : undefined,
        fileUrl: front,
        frontUrl: front,
        backUrl: back,
        expiryDate: doc.expiryDate ? String(doc.expiryDate).slice(0, 10) : undefined,
        status: 'pending',
        uploadedAt: new Date(),
      })
    }

    await connectDB()
    const current: any = await Driver.findById(payload.id).select('status registrationStep documents selectedVehicleTypeName vehicleType driverOnly').lean()
    if (!current) return withCors({ error: 'Driver not found' }, 404)

    // Under review / approved (lib/driver-registration.ts): documents may only
    // be ADDED — a type not on file yet, or one an admin rejected. A verified
    // or pending document is never replaced, and the driver's status and
    // registration step are left alone.
    if (registrationLocked(current)) {
      const existing: any[] = current.documents || []
      const keyOf = (d: any) => String(d.type || d.name || '').toLowerCase()
      const byKey = new Map<string, any>(existing.map(d => [keyOf(d), d]))
      const added = docsIn.filter(d => { const e = byKey.get(keyOf(d)); return !e || e.status === 'rejected' })
      if (!added.length) {
        return withCors({ error: 'Your documents are already submitted. Contact support to change a document.', code: LOCKED_CODE }, 409)
      }
      const refused = await expiredRefusal(added)
      if (refused) return refused
      const addedKeys = new Set(added.map(keyOf))
      const merged = [...existing.filter(d => !addedKeys.has(keyOf(d))), ...added]
      const missing = await missingRequiredDocs(merged, current.selectedVehicleTypeName || current.vehicleType, !!current.driverOnly)
      const incomplete = missing.filter(m => addedKeys.has(String(m.key).toLowerCase()))
      if (incomplete.length) {
        return withCors({ error: `Please complete: ${incomplete.map(m => m.name).join(', ')}`, missing: incomplete.map(m => m.key) }, 400)
      }
      await Driver.updateOne({ _id: payload.id }, { $set: { documents: merged } })
      return withCors({
        success: true, registrationStep: current.registrationStep,
        added: added.map(d => d.type || d.name),
        ignored: docsIn.filter(d => !addedKeys.has(keyOf(d))).map(d => d.type || d.name),
      })
    }

    const missing = await missingRequiredDocs(docsIn, current.selectedVehicleTypeName || current.vehicleType, !!current.driverOnly)
    if (missing.length) {
      return withCors({ error: `Please upload: ${missing.map(m => m.name).join(', ')}`, missing: missing.map(m => m.key) }, 400)
    }
    const refused = await expiredRefusal(docsIn)
    if (refused) return refused

    const driver = await Driver.findByIdAndUpdate(
      payload.id,
      finish === true
        ? { documents: docsIn, registrationStep: 'submitted', status: 'pending' }
        : { documents: docsIn, registrationStep: 'bank' },
      { returnDocument: 'after' }
    ).select('_id').lean()

    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    return withCors({ success: true, registrationStep: finish === true ? 'submitted' : 'bank' })
  } catch (error: any) {
    console.error('[api/auth/driver/register/documents]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
