import Link from 'next/link'
import { Mail, Phone, MapPin } from 'lucide-react'
import { SERVICES } from '@/lib/site-content'
import { activeCities, siteContact, telHref } from '@/lib/site-data'
import { citySlug } from '@/lib/site-fares'
import { Container, PlayButton } from './ui'

const COMPANY = [
  { href: '/fares', label: 'Fares' },
  { href: '/about', label: 'About us' },
  { href: '/captain', label: 'Drive with Gora' },
  { href: '/cities', label: 'Cities' },
  { href: '/contact', label: 'Contact' },
]
const HELP = [
  { href: '/faq', label: 'FAQs' },
  { href: '/safety', label: 'Safety' },
  { href: '/support', label: 'Support & grievances' },
  { href: '/delete-account', label: 'Delete your account' },
  { href: '/privacy', label: 'Privacy Policy' },
  { href: '/terms', label: 'Terms of Service' },
]

function Col({ title, items }: { title: string; items: { href: string; label: string }[] }) {
  return (
    <div>
      <p className="font-display text-base font-bold text-white">{title}</p>
      <ul className="mt-3 space-y-2">
        {items.map(i => (
          <li key={i.href}><Link href={i.href} className="text-sm text-[#B9C6EE] hover:text-white">{i.label}</Link></li>
        ))}
      </ul>
    </div>
  )
}

export async function SiteFooter() {
  const [cities, company] = await Promise.all([activeCities(), siteContact()])
  return (
    <footer className="bg-gora-navy text-white">
      <Container className="pb-28 pt-14 sm:pb-14">
        <div className="grid gap-10 lg:grid-cols-[1.3fr_1fr_1fr_1fr]">
          <div>
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src="/site/logo-full-color.webp" alt="Gora" width={150} height={124} className="h-24 w-auto" loading="lazy" />
            <p className="mt-3 text-xs font-semibold uppercase tracking-[0.25em] text-[#B9C6EE]">Safe · Fast · Reliable</p>
            <div className="mt-6 flex flex-wrap gap-3">
              <PlayButton app="rider" light />
              <PlayButton app="captain" light />
            </div>
          </div>
          <Col title="Services" items={SERVICES.map(s => ({ href: `/${s.slug}`, label: s.title }))} />
          <Col title="Company" items={COMPANY} />
          <Col title="Help & legal" items={HELP} />
        </div>

        <div className="mt-12 grid gap-6 border-t border-white/10 pt-8 text-sm text-[#B9C6EE] md:grid-cols-2">
          <div className="space-y-2">
            {company && <p className="font-semibold text-white">{company.name}</p>}
            {company?.address && <p className="flex items-start gap-2"><MapPin className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />{company.address}</p>}
            {company?.supportEmail && (
              <p className="flex items-center gap-2"><Mail className="h-4 w-4 shrink-0" aria-hidden />
                <a href={`mailto:${company.supportEmail}`} className="hover:text-white">{company.supportEmail}</a></p>
            )}
            {company?.supportPhone && (
              <p className="flex items-center gap-2"><Phone className="h-4 w-4 shrink-0" aria-hidden />
                <a href={telHref(company.supportPhone)} className="hover:text-white">{company.supportPhone}</a></p>
            )}
          </div>
          {cities.length > 0 && (
            <div className="md:text-right">
              <p className="font-semibold text-white">Now in</p>
              <p className="mt-2 flex flex-wrap gap-x-3 gap-y-1 md:justify-end">
                {cities.map(c => <Link key={c} href={`/cities/${citySlug(c)}`} className="hover:text-white">{c}</Link>)}
              </p>
            </div>
          )}
        </div>
        <p className="mt-8 text-xs text-[#8C9BCB]">© {new Date().getFullYear()} {company?.name || 'Gora Cabs'}. All rights reserved.</p>
      </Container>
    </footer>
  )
}
