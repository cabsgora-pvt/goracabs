import Link from 'next/link'
import { Mail, Phone, MapPin, MessageCircleQuestion, ShieldAlert, Scale } from 'lucide-react'
import { siteContact, telHref } from '@/lib/site-data'
import { pageMeta } from '@/lib/site-meta'
import { Section, NavyHero, BrandPill, PlayButton } from '@/components/site/ui'

export const revalidate = 300

export const metadata = pageMeta({
  title: 'Contact',
  description: 'Contact Gora Cabs: in-app Help & Support, email, our office and the Grievance Officer. In an emergency, call 112.',
  path: '/contact',
})

export default async function ContactPage() {
  const company = await siteContact()
  return (
    <>
      <NavyHero>
        <div className="py-14 sm:py-16">
          <BrandPill />
          <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
            Baat karein?
            <span className="block text-gora-orange">Hum yahin hain</span>
          </h1>
          <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">For anything about a ride, the quickest way is Help &amp; Support in the app — your ride details go with your message.</p>
        </div>
      </NavyHero>

      <Section>
        <div className="grid gap-4 md:grid-cols-2 lg:grid-cols-3">
          <div className="rounded-3xl bg-gora-soft p-7">
            <MessageCircleQuestion className="h-7 w-7 text-gora-blue" aria-hidden />
            <h2 className="mt-4 font-display text-xl font-bold text-gora-ink">Help in the app</h2>
            <p className="mt-2 text-sm leading-relaxed text-gora-text">Open <strong>Help &amp; Support</strong> in Gora Cabs or Gora Captain to chat with us or raise a ticket about a trip.</p>
            <div className="mt-5"><PlayButton /></div>
          </div>

          <div className="rounded-3xl bg-white p-7 ring-1 ring-gray-200">
            <Mail className="h-7 w-7 text-gora-blue" aria-hidden />
            <h2 className="mt-4 font-display text-xl font-bold text-gora-ink">Write or call</h2>
            <ul className="mt-3 space-y-2 text-sm">
              {company?.supportEmail && (
                <li className="flex items-center gap-2"><Mail className="h-4 w-4 text-gora-muted" aria-hidden /><a href={`mailto:${company.supportEmail}`} className="font-semibold text-gora-blue">{company.supportEmail}</a></li>
              )}
              {company?.supportPhone && (
                <li className="flex items-center gap-2"><Phone className="h-4 w-4 text-gora-muted" aria-hidden /><a href={telHref(company.supportPhone)} className="font-semibold text-gora-blue">{company.supportPhone}</a></li>
              )}
              {!company?.supportEmail && !company?.supportPhone && <li className="text-gora-muted">Use Help &amp; Support in the app.</li>}
            </ul>
            <p className="mt-4 text-sm text-gora-muted">Partnerships, a new city or press? Write to us at the same address.</p>
          </div>

          <div className="rounded-3xl bg-white p-7 ring-1 ring-gray-200">
            <MapPin className="h-7 w-7 text-gora-blue" aria-hidden />
            <h2 className="mt-4 font-display text-xl font-bold text-gora-ink">Office</h2>
            {company && <p className="mt-3 text-sm font-semibold text-gora-ink">{company.name}</p>}
            {company && <p className="text-sm text-gora-muted">{company.address}</p>}
          </div>

          <div className="rounded-3xl bg-[#FDECEA] p-7 ring-1 ring-[#F5C2BC]">
            <ShieldAlert className="h-7 w-7 text-[#C62828]" aria-hidden />
            <h2 className="mt-4 font-display text-xl font-bold text-gora-ink">Emergency</h2>
            <p className="mt-2 text-sm leading-relaxed text-gora-text">If you are in danger, call <a href="tel:112" className="font-bold text-[#C62828] underline">112</a>. During a ride, tap SOS in the app.</p>
          </div>

          <div className="rounded-3xl bg-white p-7 ring-1 ring-gray-200 lg:col-span-2">
            <Scale className="h-7 w-7 text-gora-blue" aria-hidden />
            <h2 className="mt-4 font-display text-xl font-bold text-gora-ink">Grievances, your data and your account</h2>
            <p className="mt-2 text-sm leading-relaxed text-gora-text">
              Our Grievance Officer’s details are on the <Link href="/support" className="font-semibold text-gora-blue">Support page</Link>. You can also read our <Link href="/privacy" className="font-semibold text-gora-blue">Privacy Policy</Link> and <Link href="/terms" className="font-semibold text-gora-blue">Terms</Link>, or <Link href="/delete-account" className="font-semibold text-gora-blue">delete your account</Link>.
            </p>
          </div>
        </div>
      </Section>
    </>
  )
}
