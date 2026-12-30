import Link from 'next/link'
import { ChevronDown } from 'lucide-react'
import { SERVICES } from '@/lib/site-content'
import { STORE } from '@/lib/site-data'
import { Container } from './ui'
import { MobileMenu } from './mobile-menu'
import { ServicePhoto } from './vehicle-art'

export const NAV = [
  { href: '/fares', label: 'Fares' },
  { href: '/safety', label: 'Safety' },
  { href: '/captain', label: 'Drive with us' },
  { href: '/cities', label: 'Cities' },
  { href: '/faq', label: 'Help' },
] as const

export function Wordmark({ dark = false }: { dark?: boolean }) {
  return (
    <span className="flex items-center gap-2.5">
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src="/site/logo-mark-color.webp" alt="" width={66} height={40} className="h-9 w-auto" />
      <span className={`font-display text-xl font-extrabold tracking-[0.08em] ${dark ? 'text-white' : 'text-gora-blue'}`}>
        GORA <span className="text-gora-orange">CABS</span>
      </span>
    </span>
  )
}

export function SiteHeader() {
  const services = SERVICES.map(s => ({ href: `/${s.slug}`, label: s.label, kind: s.photo[0], badge: s.badge }))
  return (
    <header className="sticky top-0 z-40 border-b border-gray-200/70 bg-white/90 backdrop-blur supports-[backdrop-filter]:bg-white/80">
      <Container className="flex h-16 items-center justify-between gap-4">
        <Link href="/" aria-label="Gora Cabs home" className="rounded-xl focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange">
          <Wordmark />
        </Link>

        <nav aria-label="Main" className="hidden items-center gap-1 lg:flex">
          <div className="group relative">
            <button
              type="button"
              className="inline-flex items-center gap-1 rounded-xl px-3 py-2 text-sm font-semibold text-gora-text hover:bg-gora-soft hover:text-gora-blue focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange"
              aria-haspopup="true"
            >
              Services <ChevronDown className="h-4 w-4 transition group-hover:rotate-180 group-focus-within:rotate-180" aria-hidden />
            </button>
            <div className="invisible absolute left-0 top-full w-[26rem] pt-2 opacity-0 transition group-hover:visible group-hover:opacity-100 group-focus-within:visible group-focus-within:opacity-100">
              <ul className="grid grid-cols-2 gap-1 rounded-3xl bg-white p-3 shadow-xl ring-1 ring-gray-200">
                {services.map(s => (
                  <li key={s.href}>
                    <Link href={s.href} className="flex items-center gap-3 rounded-2xl p-2 text-sm font-semibold text-gora-text hover:bg-gora-soft hover:text-gora-blue focus:outline-none focus-visible:bg-gora-soft">
                      <span className="flex h-11 w-14 shrink-0 items-end justify-center rounded-xl bg-gora-soft px-1.5 pb-1.5 pt-1">
                        <ServicePhoto photo={[s.kind]} badge={s.badge} size="sm" />
                      </span>
                      {s.label}
                    </Link>
                  </li>
                ))}
              </ul>
            </div>
          </div>
          {NAV.map(n => (
            <Link key={n.href} href={n.href} className="rounded-xl px-3 py-2 text-sm font-semibold text-gora-text hover:bg-gora-soft hover:text-gora-blue focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange">
              {n.label}
            </Link>
          ))}
        </nav>

        <div className="flex items-center gap-2">
          <a
            href={STORE.rider}
            target="_blank"
            rel="noopener noreferrer"
            className="hidden rounded-2xl bg-gora-ink px-4 py-2.5 text-sm font-semibold text-white hover:bg-black focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange sm:inline-flex"
          >
            Get the app
          </a>
          <MobileMenu services={services} nav={NAV.map(n => ({ href: n.href, label: n.label }))} storeUrl={STORE.rider} />
        </div>
      </Container>
    </header>
  )
}
