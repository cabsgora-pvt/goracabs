// ─────────────────────────────────────────────────────────────────────────────
// Range checks for money settings an admin types in: zone pricing rows and
// rental packages (…/zones/{id}/pricing, …/rental-packages) and Captain Pass
// plans (/api/subscription-plans). A negative rate, a commission above 100 %
// or a typo'd ₹1,00,00,000 used to be saved as typed and charged as typed.
// A field that is absent, null or '' is not checked (left as the route leaves
// it); anything else must be a finite number in range.
// ─────────────────────────────────────────────────────────────────────────────

/** Highest ₹ any single rate / fare field may hold. */
export const RATE_MAX = 1_000_000
/** Highest ₹ price of a Captain Pass plan. */
export const PLAN_PRICE_MAX = 100_000

const blank = (v: any) => v === undefined || v === null || v === ''

/** Error text for one numeric field, or null when it is fine (or blank). */
export function rangeError(label: string, v: any, min: number, max: number): string | null {
  if (blank(v)) return null
  const n = typeof v === 'number' ? v : typeof v === 'string' && v.trim() !== '' ? Number(v) : NaN
  if (!Number.isFinite(n) || n < min || n > max) return `${label} must be between ${min} and ${max.toLocaleString('en-IN')}`
  return null
}

const PERCENT_FIELDS = new Set(['commissionPercent', 'emptyReturnPercent', 'gstPercent'])

/** Checks every numeric money field of a zone pricing row / rental package:
 *  rates ≥ 0 (≤ RATE_MAX), percentages 0–100. */
export function pricingRowError(row: any, fields: readonly string[], who = 'A vehicle'): string | null {
  if (!row || typeof row !== 'object') return `${who}: invalid row`
  for (const k of [...fields, 'commissionPercent', 'gstPercent']) {
    if (!(k in row)) continue
    const e = rangeError(k, row[k], 0, PERCENT_FIELDS.has(k) ? 100 : RATE_MAX)
    if (e) return `${who}: ${e}`
  }
  return null
}

/** Captain Pass plan: price ₹0–PLAN_PRICE_MAX, 1–3650 days, commission 0–100 %. */
export function planError(b: any): string | null {
  return rangeError('Price', b?.price, 0, PLAN_PRICE_MAX)
    || rangeError('Duration (days)', b?.durationDays, 1, 3650)
    || rangeError('Commission while active (%)', b?.commissionPercentWhileActive, 0, 100)
    || rangeError('Sort order', b?.sortOrder, -100_000, 100_000)
}
