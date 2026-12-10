// Captain Pass purchase rules the admin sets (Settings.captainPass; admin:
// Settings → Driver App → Captain Pass Plans → "Terms & GST"):
//
//   gstPercent  GST added ON TOP of every pass price, 0–28. 0 = no GST — the
//               default, since it changes what drivers pay. The driver pays
//               price + GST; Gora's pass revenue (DriverSubscription.price,
//               lib/finance) and the franchise share stay on the price alone;
//               the GST is recorded per purchase (gstPercent / gstAmount).
//   terms       the admin's own terms & conditions, one line each; [] = the
//               driver app shows its built-in terms (true for how passes work).
//
// A Razorpay pass order carries the GST % it was made with (notes.gstPercent),
// so a change while a driver is paying never makes their payment "short".
import Settings from '@/models/Settings'

export const PASS_GST_MAX = 28
export const PASS_TERMS_MAX = 10
export const PASS_TERM_LEN = 200

export type CaptainPassSettings = { gstPercent: number; terms: string[] }
export type PassCharge = { price: number; gstPercent: number; gstAmount: number; total: number }

const DEFAULTS: CaptainPassSettings = { gstPercent: 0, terms: [] }

/** A GST % as stored (0–28, two decimals); anything else is 0. */
function pct(v: unknown): number {
  const n = typeof v === 'number' ? v : typeof v === 'string' && v.trim() !== '' ? Number(v.trim()) : NaN
  if (!Number.isFinite(n) || n < 0 || n > PASS_GST_MAX) return 0
  return Math.round(n * 100) / 100
}

/** Validates what the admin posted. */
export function cleanCaptainPass(v: any): { value: CaptainPassSettings } | { error: string } {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return { error: 'Invalid Captain Pass settings' }
  const raw = v.gstPercent
  const n = raw === '' || raw == null ? 0 : typeof raw === 'number' ? raw : typeof raw === 'string' ? Number(raw.trim()) : NaN
  if (!Number.isFinite(n) || n < 0 || n > PASS_GST_MAX) return { error: `GST on Captain Pass must be a number from 0 to ${PASS_GST_MAX}` }
  const list = v.terms == null ? [] : v.terms
  if (!Array.isArray(list)) return { error: 'Terms must be a list' }
  const terms = list.map((t: unknown) => (typeof t === 'string' ? t.trim() : '')).filter(Boolean)
  if (list.some((t: unknown) => typeof t !== 'string')) return { error: 'Each term must be text' }
  if (terms.length > PASS_TERMS_MAX) return { error: `At most ${PASS_TERMS_MAX} terms` }
  const long = terms.find((t: string) => t.length > PASS_TERM_LEN)
  if (long) return { error: `A term is longer than ${PASS_TERM_LEN} characters: "${long.slice(0, 40)}…"` }
  return { value: { gstPercent: Math.round(n * 100) / 100, terms } }
}

/** What a driver pays for a pass of [price] with [gstPercent] GST, to the paisa. */
export function passCharge(price: number, gstPercent: number): PassCharge {
  const p = Math.max(0, Math.round((Number(price) || 0) * 100) / 100)
  const g = pct(gstPercent)
  const gstAmount = Math.round(p * g) / 100        // p × g / 100, rounded to paise
  const total = Math.round((p + gstAmount) * 100) / 100
  return { price: p, gstPercent: g, gstAmount, total }
}

/**
 * The driver must have seen what they will pay. The app sends `expectedTotal`
 * (the amount on its pay sheet) when it buys from the wallet or starts an
 * online payment:
 *   - sent and different        → GST changed since the page loaded: refuse
 *                                 (PASS_PRICE_CHANGED), nothing is charged;
 *   - not sent while GST is on  → an app from before GST, which shows the price
 *                                 alone: refuse (PASS_UPDATE_APP);
 *   - not sent, no GST          → an older app paying the price it shows: fine.
 */
export function passTotalProblem(charge: PassCharge, expectedTotal: unknown): { error: string; code: string; total: number } | null {
  const missing = expectedTotal === undefined || expectedTotal === null || expectedTotal === ''
  if (missing) {
    return charge.gstAmount > 0
      ? { error: 'Captain Pass now includes GST. Please update the Gora Captain app to buy a pass.', code: 'PASS_UPDATE_APP', total: charge.total }
      : null
  }
  const n = Number(expectedTotal)
  if (!Number.isFinite(n) || Math.round(n * 100) !== Math.round(charge.total * 100)) {
    return { error: 'The pass price has changed. Please check the new price and try again.', code: 'PASS_PRICE_CHANGED', total: charge.total }
  }
  return null
}

/** The GST % a Razorpay pass order was made with (none stamped: 0). */
export function gstPercentFromNotes(notes: any): number {
  return pct(notes?.gstPercent)
}

/**
 * The charge a Captain Pass Razorpay order was MADE for — from the order
 * itself (its amount, notes.price and notes.gstPercent), not today's plan
 * price: an admin changing the price between the order and the payment must
 * neither refuse a payment made at the old price nor record it at the new one.
 * notes.price is stamped by /subscription/order only (order notes are set on
 * the server), and is used only when it gives the order's own amount. Any
 * other order (made before notes.price existed): today's plan price, exactly
 * as before — never a price worked out from the order amount, which would let
 * a cheap order buy a dear plan.
 * Callers still require amount_paid to cover the returned total.
 */
export function passChargeOfOrder(o: any, planPrice: number): PassCharge {
  const g = gstPercentFromNotes(o?.notes)
  const orderPaise = Math.round(Number(o?.amount) || 0)
  const noted = Number(o?.notes?.price)
  if (o?.notes?.price != null && o.notes.price !== '' && Number.isFinite(noted) && noted > 0) {
    const c = passCharge(noted, g)
    if (orderPaise > 0 && Math.round(c.total * 100) === orderPaise) return c
  }
  return passCharge(planPrice, g)
}

let cache: { at: number; value: CaptainPassSettings } | null = null

export async function captainPassSettings(): Promise<CaptainPassSettings> {
  if (cache && Date.now() - cache.at < 10_000) return cache.value
  const s: any = await Settings.findOne({ key: 'global' }).select('captainPass').lean().catch(() => null)
  const c = cleanCaptainPass(s?.captainPass || {})
  const value = 'value' in c ? c.value : DEFAULTS
  cache = { at: Date.now(), value }
  return value
}

export function _clearCaptainPassCache() { cache = null }
