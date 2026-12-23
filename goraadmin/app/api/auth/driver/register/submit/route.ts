export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { missingRequiredDocs } from '@/lib/doc-types'

export async function OPTIONS() {
  return corsOptions()
}

// POST → submits a registration for review without bank details.
// Registration no longer asks for a bank account. A driver whose documents
// were saved by an older app build sits at registrationStep 'bank'; the
// current app calls this to finish. The saved documents must still be
// complete. Bank details can be added later (withdrawals ask for them).
export async function POST(req: NextRequest) {
  try {
    // B6: a live account (blocked / deleted / revoked sessions refused).
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload
    await connectDB()
    const d: any = await Driver.findById(payload.id).select('status registrationStep documents selectedVehicleTypeName vehicleType driverOnly').lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    if (d.registrationStep === 'submitted') return withCors({ success: true, registrationStep: 'submitted' })
    if (d.registrationStep !== 'bank') return withCors({ error: 'Please finish the earlier registration steps first' }, 400)
    const missing = await missingRequiredDocs(d.documents || [], d.selectedVehicleTypeName || d.vehicleType, !!d.driverOnly)
    if (missing.length) {
      return withCors({ error: `Please upload: ${missing.map(m => m.name).join(', ')}`, missing: missing.map(m => m.key) }, 400)
    }
    // Only a driver still registering (pending, or rejected and resubmitting)
    // goes (back) to 'pending'. One an admin already approved keeps that
    // status; only the step is closed.
    const res = await Driver.updateOne(
      { _id: payload.id, registrationStep: 'bank', status: { $in: ['pending', 'rejected'] } },
      { $set: { registrationStep: 'submitted', status: 'pending' } },
    )
    if (!res.modifiedCount) await Driver.updateOne({ _id: payload.id, registrationStep: 'bank', status: 'approved' }, { $set: { registrationStep: 'submitted' } })
    return withCors({ success: true, registrationStep: 'submitted' })
  } catch (error: any) {
    console.error('[api/auth/driver/register/submit]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
