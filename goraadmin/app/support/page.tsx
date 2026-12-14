import type { Metadata } from 'next'
import { PublicShell, grievanceLines } from '@/components/legal-doc'
import { loadPublicInfo } from '@/lib/public-info'

export const dynamic = 'force-dynamic'
export const metadata: Metadata = { title: 'Support — Gora Cabs', description: 'Contact Gora Cabs support, our Grievance Officer, and account deletion.' }

// Public support page (no login) — the support URL in the store listings and
// in the apps (app-config links.supportUrl). The admin's support tools are
// /support/* behind the admin login (middleware.ts).
export default async function SupportPage() {
  const { company, links } = await loadPublicInfo()
  const path = (u: string) => { try { return new URL(u).pathname } catch { return u } }
  return (
    <PublicShell title="Support" subtitle="Gora Cabs rider app and Gora Captain driver app" company={company} links={links}>
      <section className="mt-8" data-support-contact>
        <h2 className="text-xl font-bold text-gray-900">Contact us</h2>
        <p className="mt-2 text-gray-700">The fastest way is <strong>Help &amp; Support</strong> inside the app: your ride details are attached automatically.</p>
        <ul className="mt-3 space-y-1 text-gray-700">
          {company.supportEmail && <li>Email: <a className="text-[#1C2656] underline" href={`mailto:${company.supportEmail}`}>{company.supportEmail}</a></li>}
          {company.supportPhone && <li>Phone: <a className="text-[#1C2656] underline" href={`tel:${company.supportPhone.replace(/\s/g, '')}`}>{company.supportPhone}</a></li>}
          <li>{company.name}, {company.address}</li>
        </ul>
      </section>
      <section className="mt-8">
        <h2 className="text-xl font-bold text-gray-900">Emergency</h2>
        <p className="mt-2 text-gray-700">If you are in danger, call <a className="font-bold text-red-700 underline" href="tel:112">112</a> first. During a ride, the SOS button in the app also alerts Gora&apos;s safety team.</p>
      </section>
      <section className="mt-8" data-grievance>
        <h2 className="text-xl font-bold text-gray-900">Grievance Officer</h2>
        {grievanceLines(company).map((t, i) => <p key={i} className="mt-1 text-gray-700">{t}</p>)}
        <p className="mt-2 text-gray-700">We acknowledge complaints within 24 hours and resolve them within 15 days.</p>
      </section>
      <section className="mt-8">
        <h2 className="text-xl font-bold text-gray-900">Your account and data</h2>
        <ul className="mt-2 list-disc pl-6 space-y-1 text-gray-700">
          <li><a className="text-[#1C2656] underline" href={path(links.deleteAccountUrl)}>Delete your account</a> (also available inside the app)</li>
          <li><a className="text-[#1C2656] underline" href={path(links.privacyUrl)}>Privacy Policy</a></li>
          <li><a className="text-[#1C2656] underline" href={path(links.termsUrl)}>Terms of Service</a></li>
        </ul>
      </section>
    </PublicShell>
  )
}
