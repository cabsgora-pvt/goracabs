import crypto from 'crypto'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'

// Overridable only so the payment paths can be tested against a local fake;
// unset everywhere real, where it is Razorpay itself.
const RAZORPAY_API = process.env.RAZORPAY_API_BASE || 'https://api.razorpay.com'

export interface RazorpayActiveConfig {
  enabled: boolean
  mode: 'test' | 'live'
  keyId: string
  keySecret: string
}

// Reads Razorpay config from the DB Settings doc and returns the ACTIVE
// key pair based on the selected mode (test/live). Secret never leaves server.
export async function getRazorpayConfig(): Promise<RazorpayActiveConfig> {
  await connectDB()
  const s: any = await Settings.findOne({ key: 'global' }).lean()
  const rp = s?.payment?.razorpay || {}
  const mode: 'test' | 'live' = rp.mode === 'live' ? 'live' : 'test'
  const keyId = mode === 'live' ? rp.liveKeyId : rp.testKeyId
  const keySecret = mode === 'live' ? rp.liveKeySecret : rp.testKeySecret
  return {
    enabled: !!rp.enabled && !!keyId && !!keySecret,
    mode,
    keyId: keyId || '',
    keySecret: keySecret || '',
  }
}

// ── Who may pay online in the active mode (task 5 / contract C8) ──
//   • test mode in PRODUCTION: refused for real accounts — a test-card payment
//     must never become real wallet money or a "paid" ride. Allowed for
//     reviewer demo accounts (their money is not real anyway).
//   • live mode: refused for demo accounts (403 DEMO_ACCOUNT) — no live
//     payments from a reviewer account.
// Settings → Payment shows a red warning while test mode is selected.
export type PaymentRefusal = { status: number; code: string; error: string }
export function razorpayModeRefusal(mode: string, isDemo: boolean, nodeEnv: string | undefined = process.env.NODE_ENV): PaymentRefusal | null {
  if (isDemo && mode === 'live') return { status: 403, code: 'DEMO_ACCOUNT', error: 'This is a demo account: real payments and payouts are turned off.' }
  if (!isDemo && mode !== 'live' && nodeEnv === 'production') {
    return { status: 503, code: 'PAYMENTS_TEST_MODE', error: 'Online payment is not available right now. Please pay by cash or wallet.' }
  }
  return null
}
/** razorpayModeRefusal for the active Settings mode. */
export async function razorpayGate(isDemo: boolean): Promise<PaymentRefusal | null> {
  const cfg = await getRazorpayConfig()
  return razorpayModeRefusal(cfg.mode, isDemo)
}

// Create a Razorpay order via REST API (no SDK needed). amount is in rupees.
export async function createRazorpayOrder(
  amountRupees: number,
  receipt: string,
  notes: Record<string, string> = {}
): Promise<{ ok: boolean; order?: any; keyId?: string; error?: string }> {
  const cfg = await getRazorpayConfig()
  if (!cfg.enabled) return { ok: false, error: 'Razorpay is not enabled' }

  const auth = Buffer.from(`${cfg.keyId}:${cfg.keySecret}`).toString('base64')
  try {
    const res = await fetch(`${RAZORPAY_API}/v1/orders`, {
      method: 'POST',
      headers: { Authorization: `Basic ${auth}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        amount: Math.round(amountRupees * 100), // paise
        currency: 'INR',
        receipt,
        notes,
      }),
    })
    const data = await res.json()
    if (!res.ok) {
      console.log(`[Razorpay] order failed mode=${cfg.mode} keyId=${cfg.keyId ? cfg.keyId.slice(0, 12) + '…' : 'EMPTY'} status=${res.status} resp=${JSON.stringify(data)}`)
      return { ok: false, error: data?.error?.description || 'Failed to create order' }
    }
    console.log(`[Razorpay] order OK mode=${cfg.mode} keyId=${cfg.keyId.slice(0, 12)}… orderId=${data.id}`)
    return { ok: true, order: data, keyId: cfg.keyId }
  } catch (e: any) {
    console.log(`[Razorpay] order exception: ${e?.message}`)
    return { ok: false, error: e?.message || 'Razorpay request failed' }
  }
}

// Verify the payment signature returned by Razorpay checkout.
export async function verifyRazorpaySignature(
  orderId: string,
  paymentId: string,
  signature: string
): Promise<boolean> {
  const cfg = await getRazorpayConfig()
  if (!cfg.keySecret) return false
  const expected = crypto
    .createHmac('sha256', cfg.keySecret)
    .update(`${orderId}|${paymentId}`)
    .digest('hex')
  // constant-time compare
  try {
    return crypto.timingSafeEqual(Buffer.from(expected), Buffer.from(signature))
  } catch {
    return false
  }
}

// Reads an order back from Razorpay (GET /v1/orders/:id). Used to learn what a
// verified payment actually captured — the amount and the notes we stamped on
// the order when we created it — instead of trusting a figure from the client.
export async function fetchRazorpayOrder(
  orderId: string
): Promise<{ ok: boolean; order?: any; error?: string }> {
  const cfg = await getRazorpayConfig()
  if (!cfg.enabled) return { ok: false, error: 'Razorpay is not enabled' }
  const auth = Buffer.from(`${cfg.keyId}:${cfg.keySecret}`).toString('base64')
  try {
    const res = await fetch(`${RAZORPAY_API}/v1/orders/${encodeURIComponent(orderId)}`, {
      headers: { Authorization: `Basic ${auth}` },
    })
    const data = await res.json()
    if (!res.ok) return { ok: false, error: data?.error?.description || `HTTP ${res.status}` }
    return { ok: true, order: data }
  } catch (e: any) {
    return { ok: false, error: e?.message || 'Razorpay request failed' }
  }
}
