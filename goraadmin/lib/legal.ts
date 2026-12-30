// ─────────────────────────────────────────────────────────────────────────────
// Legal pages and consent (store-readiness round, contracts C1 / C6).
//
// • Versions: the Terms and the Privacy Policy text lives in app/(site)/terms and
//   app/(site)/privacy. Each text change bumps its version here (a date). An admin can
//   raise the version from Settings → General (general.termsVersion /
//   general.privacyVersion) to ask everyone to accept again; the later of the
//   two wins, so an old saved value never hides a newer text.
// • Company: the public pages (/support, /privacy, /terms, /delete-account)
//   read the company details from Settings → General. An empty field shows a
//   neutral fallback (the name/address the rider app's invoice already falls
//   back to) — never an invented person.
// • Links: absolute https URLs of those pages, for app-config.
// ─────────────────────────────────────────────────────────────────────────────

export const LEGAL_TEXT_VERSIONS = { terms: '2026-12-14', privacy: '2026-12-14' } as const

export const COMPANY_FALLBACK = { name: 'Gora Cabs & Travels Pvt Ltd', address: 'Jodhpur, Rajasthan' } as const

/** Deletion requests are processed after this many days unless set in
 *  settings.accountDeletion.autoDays (1–30). */
export const DELETION_DAYS_DEFAULT = 7

const VER_RE = /^\d{4}-\d{2}-\d{2}$/
const str = (v: any) => (typeof v === 'string' ? v.trim() : '')

function later(builtin: string, override: any): string {
  const o = str(override)
  return VER_RE.test(o) && o > builtin ? o : builtin
}

/** The versions in force: the built-in text version, or a later one the admin set. */
export function legalVersions(settings: any): { termsVersion: string; privacyVersion: string } {
  const g = settings?.general || {}
  return {
    termsVersion: later(LEGAL_TEXT_VERSIONS.terms, g.termsVersion),
    privacyVersion: later(LEGAL_TEXT_VERSIONS.privacy, g.privacyVersion),
  }
}

/** Checks an admin-entered version: '' clears it, else YYYY-MM-DD. */
export function cleanLegalVersion(raw: unknown): { value: string } | { error: string } {
  const s = typeof raw === 'string' ? raw.trim() : ''
  if (!s) return { value: '' }
  if (!VER_RE.test(s) || !Number.isFinite(Date.parse(s))) return { error: 'Legal versions must be a date like 2026-12-14' }
  return { value: s }
}

export function publicSiteUrl(): string {
  return (process.env.PUBLIC_SITE_URL || 'https://goracabs.com').replace(/\/$/, '')
}

/** C1 links: absolute https URLs of the public pages on this site. */
export function legalLinks() {
  const site = publicSiteUrl()
  return {
    privacyUrl: `${site}/privacy`,
    termsUrl: `${site}/terms`,
    supportUrl: `${site}/support`,
    deleteAccountUrl: `${site}/delete-account`,
  }
}

export type CompanyInfo = {
  name: string; address: string; gstin: string
  supportEmail: string; supportPhone: string
  grievance: { name: string; email: string; phone: string }
  nameIsFallback: boolean; addressIsFallback: boolean
}

/** Company details for the public pages, from settings.general (+ the rider
 *  app's support contact when General has none). Empty → neutral fallback. */
/** The sample number scripts/seed.js used to write into Settings → General.
 *  It is nobody's phone, so the public pages never print it. */
function realPhone(v: string): string {
  return v.replace(/\D/g, '').endsWith('9876543210') ? '' : v
}

export function companyInfo(general: any, appSupport: any = {}): CompanyInfo {
  const g = general || {}
  const name = str(g.companyLegalName)
  const address = str(g.companyAddress)
  const supportEmail = str(g.supportEmail) || str(appSupport?.email)
  const supportPhone = realPhone(str(g.supportPhone)) || realPhone(str(appSupport?.phone))
  const go = g.grievanceOfficer && typeof g.grievanceOfficer === 'object' ? g.grievanceOfficer : {}
  return {
    name: name || COMPANY_FALLBACK.name,
    address: address || COMPANY_FALLBACK.address,
    gstin: str(g.companyGstin).toUpperCase(),
    supportEmail,
    supportPhone,
    grievance: {
      name: str(go.name),                       // never invented: '' → the page says "Grievance Officer"
      email: str(go.email) || supportEmail,
      phone: realPhone(str(go.phone)) || supportPhone,
    },
    nameIsFallback: !name,
    addressIsFallback: !address,
  }
}

/** Checks the grievance officer block posted from Settings → General. */
export function cleanGrievanceOfficer(raw: any): { value: { name: string; email: string; phone: string } } | { error: string } {
  const o = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : {}
  const name = str(o.name).slice(0, 80)
  const email = str(o.email).slice(0, 120)
  const phone = str(o.phone).slice(0, 20)
  if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return { error: 'Grievance officer email is not valid' }
  if (phone && !/^\+?[\d\s-]{8,16}$/.test(phone)) return { error: 'Grievance officer phone is not valid' }
  return { value: { name, email, phone } }
}

export function deletionDays(settings: any): number {
  const n = Number(settings?.accountDeletion?.autoDays)
  return Number.isInteger(n) && n >= 1 && n <= 30 ? n : DELETION_DAYS_DEFAULT
}
