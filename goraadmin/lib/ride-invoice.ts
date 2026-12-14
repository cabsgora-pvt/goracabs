// What the rider app prints on a ride's tax invoice (GET /api/app-config →
// config.company). From settings.general, edited on Settings → General.
//
// gstPercent is ONLY the breakdown printed on the invoice: ride fares are
// GST-inclusive, so the app shows taxable value = total / (1 + r) and splits
// the rest into CGST + SGST. It never changes a fare. It is its own setting
// (general.rideGstPercent, default 5 — passenger transport, SAC 996412), not
// general.invoiceGstPercent, which is the GST on zone admin subscriptions.

export const RIDE_SAC = '996412'
export const RIDE_GST_DEFAULT = 5
export const RIDE_GST_MAX = 28

/** The stored rate, or the default when unset / not a valid number. */
export function rideGstPercent(general: any): number {
  const raw = general?.rideGstPercent
  if (raw === undefined || raw === null || raw === '') return RIDE_GST_DEFAULT
  const n = Number(raw)
  return Number.isFinite(n) && n >= 0 && n <= RIDE_GST_MAX ? n : RIDE_GST_DEFAULT
}

/** Checks a posted rate: '' / missing = unset (default applies). */
export function cleanRideGstPercent(raw: unknown): { value: number | undefined } | { error: string } {
  if (raw === undefined || raw === null || (typeof raw === 'string' && raw.trim() === '')) return { value: undefined }
  const n = typeof raw === 'number' ? raw : typeof raw === 'string' ? Number(raw.trim()) : NaN
  if (!Number.isFinite(n) || n < 0 || n > RIDE_GST_MAX) return { error: `GST % on ride fares must be a number from 0 to ${RIDE_GST_MAX}` }
  return { value: Math.round(n * 100) / 100 }
}

// taxInvoice (contract C2): only a company with a GSTIN can issue a tax
// invoice. Without one the apps print a plain RECEIPT: taxInvoice false and
// gstPercent 0, so no GST rate, amount or CGST/SGST split is shown anywhere.
export function rideInvoiceCompany(general: any) {
  const g = general || {}
  const s = (v: any) => (typeof v === 'string' ? v.trim() : '')
  const gstin = s(g.companyGstin).toUpperCase()
  const taxInvoice = !!gstin
  return {
    name: s(g.companyLegalName),
    gstin,
    address: s(g.companyAddress),
    sac: RIDE_SAC,
    gstPercent: taxInvoice ? rideGstPercent(g) : 0,
    taxInvoice,
  }
}
