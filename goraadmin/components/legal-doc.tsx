// Public pages (/privacy, /terms, /support, /delete-account) — linked
// from both apps and the store listings. Plain server-rendered HTML, no login,
// and nothing from the database except the company / contact details the
// admin entered (lib/public-info).
import type { CompanyInfo } from '@/lib/legal'

export type LegalTable = { head: string[]; rows: string[][] }
export type LegalBlock = string | { list: string[] } | { table: LegalTable }
export type LegalSection = { h: string; p: LegalBlock[] }
export type PublicLinks = { privacyUrl: string; termsUrl: string; supportUrl: string; deleteAccountUrl: string }


function Block({ b }: { b: LegalBlock }) {
  if (typeof b === 'string') return <p className="mt-2 leading-relaxed text-gray-700">{b}</p>
  if ('list' in b) {
    return <ul className="mt-2 list-disc pl-6 space-y-1 text-gray-700">{b.list.map((t, i) => <li key={i} className="leading-relaxed">{t}</li>)}</ul>
  }
  return (
    <div className="mt-3 overflow-x-auto">
      <table className="w-full text-sm border border-gray-200">
        <thead className="bg-gray-50"><tr>{b.table.head.map(h => <th key={h} className="text-left font-semibold p-2 border-b border-gray-200">{h}</th>)}</tr></thead>
        <tbody>{b.table.rows.map((r, i) => (
          <tr key={i} className="align-top">{r.map((c, j) => <td key={j} className="p-2 border-b border-gray-100 text-gray-700">{c}</td>)}</tr>
        ))}</tbody>
      </table>
    </div>
  )
}

/** Page frame of the public pages, inside the website layout (app/(site)),
 *  which adds the site header and the footer with the company details. */
export function PublicShell({ title, subtitle, children }: {
  title: string; subtitle?: string; children: React.ReactNode; company?: CompanyInfo; links?: PublicLinks
}) {
  return (
    <div className="bg-white text-gray-800">
      <div className="border-b border-gray-100 bg-gora-soft/60">
        <div className="mx-auto max-w-3xl px-5 py-10 sm:py-12">
          <p className="text-sm font-semibold text-gora-blue">Gora Cabs</p>
          <h1 className="mt-1 font-display text-3xl font-bold text-gora-ink sm:text-4xl">{title}</h1>
          {subtitle && <p className="mt-1 text-sm text-gray-500">{subtitle}</p>}
        </div>
      </div>
      <div className="mx-auto max-w-3xl px-5 pb-16 pt-2">
        {children}
      </div>
    </div>
  )
}

export function LegalDoc({ title, version, updated, intro, groups, company, links }: {
  title: string
  version: string
  updated: string
  intro: LegalBlock[]
  groups: { name: string; sections: LegalSection[] }[]
  company: CompanyInfo
  links: PublicLinks
}) {
  return (
    <PublicShell title={title} subtitle={`Version ${version} · Last updated ${updated}`} company={company} links={links}>
      <div className="mt-6" data-legal-version={version}>{intro.map((b, i) => <Block key={i} b={b} />)}</div>
      {groups.map(g => (
        <section key={g.name} className="mt-10">
          <h2 className="font-display text-2xl font-bold text-gora-ink border-b pb-2">{g.name}</h2>
          {g.sections.map(s => (
            <div key={s.h} className="mt-6">
              <h3 className="font-semibold text-gray-900">{s.h}</h3>
              {s.p.map((b, i) => <Block key={i} b={b} />)}
            </div>
          ))}
        </section>
      ))}
    </PublicShell>
  )
}

/** The grievance officer block (IT Rules 2021 / DPDP Act 2023). Never invents a person. */
export function grievanceLines(c: CompanyInfo): string[] {
  const g = c.grievance
  return [
    `Grievance Officer${g.name ? `: ${g.name}` : ''}, ${c.name}, ${c.address}.`,
    ...(g.email ? [`Email: ${g.email}`] : []),
    ...(g.phone ? [`Phone: ${g.phone}`] : []),
    ...(!g.email && !g.phone ? ['Write to us through Help & Support in the app.'] : []),
  ]
}
