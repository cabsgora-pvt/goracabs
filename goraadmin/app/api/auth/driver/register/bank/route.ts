export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { registrationLocked, LOCKED_CODE } from '@/lib/driver-registration'

export async function OPTIONS() {
  return corsOptions()
}

// The bank step of registration (captain apps before 1.3.0; newer apps never
// call it). B4: a live, usable account only (requireActiveDriver, as
// /banks), and once the registration is submitted or approved this route no
// longer edits bank details at all: 409 REGISTRATION_LOCKED — bank accounts
// are managed in Wallet → Bank accounts (/api/auth/driver/banks).
export async function POST(req: NextRequest) {
  try {
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload

    const { accountHolderName, bankName, branch, accountNumber, ifscCode, accountType } = await req.json()
    if (!accountHolderName || !bankName || !accountNumber || !ifscCode) {
      return withCors({ error: 'Account holder name, bank name, account number and IFSC are required' }, 400)
    }

    await connectDB()
    const current: any = await Driver.findById(payload.id).select('status registrationStep').lean()
    if (!current) return withCors({ error: 'Driver not found' }, 404)
    if (registrationLocked(current)) {
      return withCors({
        error: 'Your registration is already submitted. Please update the app and change bank details in Wallet → Bank accounts.',
        code: LOCKED_CODE,
      }, 409)
    }
    const bankDetails = { accountHolderName, bankName, branch, accountNumber, ifscCode, accountType: accountType === 'current' ? 'current' : 'savings' }
    // Still registering (pending before submit, or rejected): save and submit.
    // The status condition keeps a driver approved / blocked in the meantime
    // from coming back as 'pending'.
    const driver = await Driver.findOneAndUpdate(
      { _id: payload.id, status: { $in: ['pending', 'rejected'] } },
      { bankDetails, bankUpdatedAt: new Date(), registrationStep: 'submitted', status: 'pending' },
      { returnDocument: 'after' }
    ).select('_id').lean()

    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    return withCors({ success: true })
  } catch (error: any) {
    console.error('[api/auth/driver/register/bank]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
