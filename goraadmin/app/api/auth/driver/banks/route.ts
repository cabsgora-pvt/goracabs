export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { cleanTicketAttachments } from '@/lib/support-attachments'

export async function OPTIONS() { return corsOptions() }

// GET /api/auth/driver/banks → { driverName, banks: [...] }
export async function GET(req: NextRequest) {
  try {
    // A live account only: bank details are money (blocked / deleted /
    // revoked session refused).
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload
    await connectDB()
    const driver: any = await Driver.findById(payload.id).lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)

    let banks = driver.bankAccounts || []
    // Migrate the registration bankDetails into the list if none saved yet
    if (banks.length === 0 && driver.bankDetails?.accountNumber) {
      banks = [{
        accountHolderName: driver.bankDetails.accountHolderName || driver.name,
        bankName: driver.bankDetails.bankName,
        accountNumber: driver.bankDetails.accountNumber,
        ifscCode: driver.bankDetails.ifscCode,
      }]
    }
    return withCors({ driverName: driver.name || '', banks, upiId: driver.upiId || '', upiQrUrl: driver.upiQrUrl || '' })
  } catch (e: any) {
    console.error('[api/auth/driver/banks]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}

// POST /api/auth/driver/banks  body: { accountHolderName, bankName, accountNumber, ifscCode }
export async function POST(req: NextRequest) {
  try {
    // A live account only: bank details are money (blocked / deleted /
    // revoked session refused).
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload
    const { accountHolderName, bankName, accountNumber, ifscCode } = await req.json()
    if (!accountHolderName || !bankName || !accountNumber || !ifscCode) {
      return withCors({ error: 'All bank fields are required' }, 400)
    }
    await connectDB()
    const driver: any = await Driver.findById(payload.id)
    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    if (!Array.isArray(driver.bankAccounts)) driver.bankAccounts = []
    driver.bankAccounts.push({ accountHolderName, bankName, accountNumber, ifscCode })
    await driver.save()
    return withCors({ success: true, banks: driver.bankAccounts })
  } catch (e: any) {
    console.error('[api/auth/driver/banks]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}

// A UPI virtual payment address: handle@psp. Letters, digits, . - _ before the
// @ (2-256), a provider name after it (letters first, 2-64).
const UPI_RE = /^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z][a-zA-Z0-9.\-]{1,63}$/

/** Normalised UPI ID, or null when it is not one. */
function normaliseUpiId(v: unknown): string | null {
  const s = String(v ?? '').trim().toLowerCase()
  return UPI_RE.test(s) ? s : null
}

// PUT /api/auth/driver/banks  body: { upiId?, upiQrUrl? }
//   upiId     — set (or clear with '') the UPI ID riders pay cash fares to
//               (the cash-ride QR in the driver app);
//   upiQrUrl  — set (or clear with '') the UPI QR image withdrawals can be
//               paid to: the driver's own uploaded image (POST /api/upload
//               private=1 purpose=upi_qr). A change is flagged to the admin
//               for 7 days, like a new bank account.
export async function PUT(req: NextRequest) {
  try {
    // A live account only: bank details are money (blocked / deleted /
    // revoked session refused).
    const act = await requireActiveDriver(req)
    if (!act.ok) return withCors({ error: act.error, code: act.code }, act.status)
    const payload = act.payload
    const body = await req.json().catch(() => ({}))
    const set: Record<string, any> = {}
    if (body && 'upiId' in body) {
      const raw = String(body?.upiId ?? '').trim()
      const upiId = raw === '' ? '' : normaliseUpiId(raw)
      if (upiId === null) return withCors({ error: 'Enter a valid UPI ID, like name@okhdfcbank', code: 'INVALID_UPI' }, 400)
      set.upiId = upiId
    }
    await connectDB()
    if (body && 'upiQrUrl' in body) {
      const raw = String(body?.upiQrUrl ?? '').trim()
      if (raw === '') { set.upiQrUrl = ''; set.upiQrChangedAt = new Date() }
      else {
        const ok = await cleanTicketAttachments([raw], { type: 'driver', id: String(payload.id) })
        if ('error' in ok) return withCors({ error: 'Upload your UPI QR image from the app', code: 'INVALID_QR' }, 400)
        // C9: a payout QR is a private upload only, never a public /uploads/ link.
        if (!ok.urls[0].startsWith('/api/files/')) return withCors({ error: 'Upload your UPI QR image from the app', code: 'PRIVATE_UPLOAD_REQUIRED' }, 400)
        set.upiQrUrl = ok.urls[0]; set.upiQrChangedAt = new Date()
      }
    }
    if (!Object.keys(set).length) return withCors({ error: 'Nothing to save' }, 400)
    const r = await Driver.updateOne({ _id: payload.id }, { $set: set })
    if (!r.matchedCount) return withCors({ error: 'Driver not found' }, 404)
    const d: any = await Driver.findById(payload.id).select('upiId upiQrUrl').lean()
    return withCors({ success: true, upiId: d?.upiId || '', upiQrUrl: d?.upiQrUrl || '' })
  } catch (e: any) {
    console.error('[api/auth/driver/banks]', e)
    return withCors({ error: e.message || 'Failed' }, 500)
  }
}
