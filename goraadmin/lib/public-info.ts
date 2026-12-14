import { connectDB } from '@/lib/mongodb'
import AppConfig from '@/models/AppConfig'
import { getSettingsAsync } from '@/lib/settings'
import { companyInfo, legalLinks, legalVersions, deletionDays, type CompanyInfo } from '@/lib/legal'

export type PublicInfo = {
  company: CompanyInfo
  links: ReturnType<typeof legalLinks>
  versions: { termsVersion: string; privacyVersion: string }
  deletionDays: number
}

/** What the public pages (/privacy, /terms, /support, /delete-account) print:
 *  only company / contact details the admin entered (Settings → General, or
 *  the rider app's Support settings), never anything else from the database. */
export async function loadPublicInfo(): Promise<PublicInfo> {
  let settings: any = {}
  let appSupport: any = {}
  try { settings = (await getSettingsAsync()) || {} } catch { /* fallbacks */ }
  try {
    await connectDB()
    const cfg: any = await AppConfig.findOne({ app: 'user' }).select('support').lean()
    appSupport = cfg?.support || {}
  } catch { /* fallbacks */ }
  return {
    company: companyInfo(settings.general, appSupport),
    links: legalLinks(),
    versions: legalVersions(settings),
    deletionDays: deletionDays(settings),
  }
}

/** '2026-12-14' → '14 December 2026'. */
export function legalDate(ymd: string): string {
  const t = Date.parse(`${ymd}T00:00:00Z`)
  return Number.isFinite(t) ? new Date(t).toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' }) : ymd
}
