// Building blocks of the public website — the rider app's look: royal blue
// and orange on deep navy, Baloo 2 headings, Poppins text, soft-blue tiles,
// near-black filled buttons.
import Link from 'next/link'
import { ArrowRight } from 'lucide-react'
import { STORE } from '@/lib/site-data'
import type { VehicleKind } from '@/lib/site-vehicles'
import type { ServiceBadge } from '@/lib/site-content'
import { ServicePhoto } from './vehicle-art'

export function Container({ children, className = '' }: { children: React.ReactNode; className?: string }) {
  return <div className={`mx-auto w-full max-w-6xl px-5 sm:px-6 lg:px-8 ${className}`}>{children}</div>
}

export function Section({ children, className = '', id }: { children: React.ReactNode; className?: string; id?: string }) {
  return <section id={id} className={`py-16 sm:py-20 ${className}`}><Container>{children}</Container></section>
}

export function Eyebrow({ children, dark = false }: { children: React.ReactNode; dark?: boolean }) {
  return (
    <p className={`inline-flex items-center gap-2 rounded-full px-3 py-1 text-xs font-semibold uppercase tracking-wider ${
      dark ? 'bg-white/10 text-orange-200 ring-1 ring-white/15' : 'bg-gora-orangeSoft text-gora-cta'}`}>
      {children}
    </p>
  )
}

export function Heading({ eyebrow, title, sub, dark = false, center = false, as = 'h2' }: {
  eyebrow?: string; title: React.ReactNode; sub?: React.ReactNode; dark?: boolean; center?: boolean; as?: 'h1' | 'h2'
}) {
  const H = as
  return (
    <div className={center ? 'mx-auto max-w-2xl text-center' : 'max-w-2xl'}>
      {eyebrow && <Eyebrow dark={dark}>{eyebrow}</Eyebrow>}
      <H className={`mt-3 font-display font-bold leading-tight ${as === 'h1' ? 'text-4xl sm:text-5xl' : 'text-3xl sm:text-4xl'} ${dark ? 'text-white' : 'text-gora-ink'}`}>
        {title}
      </H>
      {sub && <p className={`mt-4 text-base sm:text-lg leading-relaxed ${dark ? 'text-[#D6E0FF]' : 'text-gora-muted'}`}>{sub}</p>}
    </div>
  )
}

type Variant = 'black' | 'white' | 'outline' | 'outlineDark' | 'blue'
const VARIANTS: Record<Variant, string> = {
  black: 'bg-gora-ink text-white hover:bg-black',
  white: 'bg-white text-gora-ink hover:bg-gora-soft',
  outline: 'bg-transparent text-gora-ink ring-1 ring-inset ring-gray-300 hover:ring-gora-ink',
  outlineDark: 'bg-white/5 text-white ring-1 ring-inset ring-white/30 hover:bg-white/10',
  blue: 'bg-gora-blue text-white hover:bg-[#0833AC]',
}

export function ButtonLink({ href, children, variant = 'black', className = '', external = false }: {
  href: string; children: React.ReactNode; variant?: Variant; className?: string; external?: boolean
}) {
  const cls = `inline-flex items-center justify-center gap-2 rounded-2xl px-5 py-3 text-sm font-semibold transition focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange focus-visible:ring-offset-2 ${VARIANTS[variant]} ${className}`
  if (external) return <a href={href} className={cls} target="_blank" rel="noopener noreferrer">{children}</a>
  return <Link href={href} className={cls}>{children}</Link>
}

export function TextLink({ href, children, dark = false }: { href: string; children: React.ReactNode; dark?: boolean }) {
  return (
    <Link href={href} className={`inline-flex items-center gap-1.5 text-sm font-semibold ${dark ? 'text-white hover:text-orange-200' : 'text-gora-blue hover:text-gora-cta'}`}>
      {children} <ArrowRight className="h-4 w-4" aria-hidden />
    </Link>
  )
}

/** "Get it on Google Play" — a plain button (not Google's badge artwork). */
export function PlayButton({ app = 'rider', light = false, className = '' }: { app?: 'rider' | 'captain'; light?: boolean; className?: string }) {
  const name = app === 'rider' ? 'Gora Cabs' : 'Gora Captain'
  return (
    <a
      href={STORE[app]}
      target="_blank"
      rel="noopener noreferrer"
      aria-label={`Get ${name} on Google Play`}
      className={`inline-flex items-center gap-3 rounded-2xl px-4 py-2.5 transition focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange ${
        light ? 'bg-white text-gora-ink hover:bg-gora-soft' : 'bg-gora-ink text-white hover:bg-black'} ${className}`}
    >
      <svg viewBox="0 0 24 24" className="h-6 w-6 shrink-0" aria-hidden>
        <path d="M5 3.5v17a1 1 0 0 0 1.5.86l14-8.5a1 1 0 0 0 0-1.72l-14-8.5A1 1 0 0 0 5 3.5Z" fill="currentColor" />
      </svg>
      <span className="text-left leading-tight">
        <span className="block text-[10px] font-medium uppercase tracking-wide opacity-80">Get it on Google Play</span>
        <span className="block text-sm font-semibold">{name}</span>
      </span>
    </a>
  )
}

/** A phone with a real screenshot of the app. */
export function PhoneFrame({ src, alt, className = '', priority = false }: { src: string; alt: string; className?: string; priority?: boolean }) {
  return (
    <div className={`relative rounded-[2.4rem] bg-gora-ink p-2.5 shadow-2xl shadow-black/30 ring-1 ring-white/10 ${className}`}>
      <div className="overflow-hidden rounded-[1.9rem] bg-white">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src={src} alt={alt} width={540} height={1200} className="block h-auto w-full" loading={priority ? 'eager' : 'lazy'} decoding="async" />
      </div>
    </div>
  )
}

/** A service card: realistic vehicle photo on soft blue, name, Hinglish line. */
export function ServiceCard({ href, label, photo, badge, sub, compact = false }: {
  href: string; label: string; photo: VehicleKind[]; badge?: ServiceBadge; sub?: string; compact?: boolean
}) {
  return (
    <Link href={href} className="group relative flex flex-col overflow-hidden rounded-3xl bg-gradient-to-b from-gora-soft via-[#F3F6FF] to-white p-3 ring-1 ring-gora-blue/10 transition duration-300 hover:-translate-y-1 hover:shadow-xl hover:shadow-gora-blue/15 hover:ring-gora-blue/25 focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange sm:p-4">
      <span className={`flex w-full items-end justify-center transition duration-300 group-hover:scale-[1.03] ${compact ? 'aspect-[1.5]' : 'aspect-[1.55]'}`}>
        <ServicePhoto photo={photo} badge={badge} />
      </span>
      <span className="mt-3 flex items-center justify-between gap-2">
        <span className={`font-display font-bold leading-tight text-gora-ink ${compact ? 'text-base' : 'text-lg sm:text-xl'}`}>{label}</span>
        <span className="hidden h-8 w-8 shrink-0 items-center justify-center rounded-full bg-white text-gora-blue ring-1 ring-gora-blue/15 transition group-hover:bg-gora-blue group-hover:text-white sm:flex">
          <ArrowRight className="h-4 w-4" aria-hidden />
        </span>
      </span>
      {sub && !compact && <span className="mt-0.5 text-sm leading-snug text-gora-muted">{sub}</span>}
    </Link>
  )
}

/**
 * A promo banner in the rider app's banner style — navy to royal blue, the
 * white GORA CABS pill, a two-line Hinglish headline, chips — with the real
 * vehicle photos standing on a soft light glow.
 */
export function PromoBanner({ href, title, sub, chips, photo, badge }: {
  href: string; title: [string, string]; sub: string; chips: string[]; photo: VehicleKind[]; badge?: ServiceBadge
}) {
  return (
    <Link href={href} className="group relative grid min-h-[13.5rem] grid-cols-[1.15fr_1fr] items-center overflow-hidden rounded-3xl bg-gradient-to-br from-gora-navy via-[#0B2A8F] to-gora-blue p-5 text-white shadow-sm ring-1 ring-black/5 transition duration-300 hover:-translate-y-0.5 hover:shadow-xl hover:shadow-gora-blue/20 focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange sm:p-6">
      <div aria-hidden className="pointer-events-none absolute -bottom-16 right-[-8%] h-64 w-[62%] rounded-full bg-white/80 blur-3xl" />
      <div aria-hidden className="pointer-events-none absolute -left-10 -top-16 h-40 w-40 rounded-full bg-gora-light/30 blur-2xl" />
      <div className="relative">
        <BrandPill />
        <p className="mt-3 font-display text-2xl font-extrabold leading-[1.05] sm:text-[1.7rem]">
          {title[0]}<span className="block text-gora-orange">{title[1]}</span>
        </p>
        <p className="mt-2 text-xs leading-snug text-[#D6E0FF] sm:text-sm">{sub}</p>
        <div className="mt-3 flex flex-wrap gap-1.5">
          {chips.map(c => <span key={c} className="rounded-full bg-white/10 px-2.5 py-1 text-[11px] font-semibold ring-1 ring-white/20">{c}</span>)}
        </div>
      </div>
      <div className="relative aspect-[1.25] w-full transition duration-300 group-hover:scale-[1.04]">
        <ServicePhoto photo={photo} badge={badge} />
      </div>
    </Link>
  )
}

/** A QR code that opens the app's Play Store listing (scanned with a phone camera). */
export function AppQr({ app = 'rider', dark = false, className = '' }: { app?: 'rider' | 'captain'; dark?: boolean; className?: string }) {
  const name = app === 'rider' ? 'Gora Cabs' : 'Gora Captain'
  return (
    <a href={STORE[app]} target="_blank" rel="noopener noreferrer"
      className={`group inline-flex items-center gap-3 rounded-2xl p-2 pr-4 transition focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange ${dark ? 'bg-white/10 ring-1 ring-white/15 hover:bg-white/15' : 'bg-white ring-1 ring-gray-200 hover:ring-gora-blue/40'} ${className}`}>
      <span className="rounded-xl bg-white p-1.5">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src={app === 'rider' ? '/site/qr-rider.svg' : '/site/qr-captain.svg'} alt={`QR code: ${name} on Google Play`} width={88} height={88} className="h-[88px] w-[88px]" loading="lazy" />
      </span>
      <span className="leading-tight">
        <span className={`block text-xs font-medium ${dark ? 'text-[#C9D6FF]' : 'text-gora-muted'}`}>Scan to download</span>
        <span className={`block font-display text-lg font-bold ${dark ? 'text-white' : 'text-gora-ink'}`}>{name}</span>
      </span>
    </a>
  )
}

export function FeatureCard({ icon, title, text, dark = false }: { icon: React.ReactNode; title: string; text: string; dark?: boolean }) {
  return (
    <div className={`rounded-3xl p-6 ${dark ? 'bg-white/5 ring-1 ring-white/10' : 'bg-white ring-1 ring-gray-200/80 shadow-sm'}`}>
      <div className={`flex h-11 w-11 items-center justify-center rounded-2xl ${dark ? 'bg-white/10 text-orange-300' : 'bg-gora-soft text-gora-blue'}`}>{icon}</div>
      <h3 className={`mt-4 font-display text-lg font-bold ${dark ? 'text-white' : 'text-gora-ink'}`}>{title}</h3>
      <p className={`mt-1.5 text-sm leading-relaxed ${dark ? 'text-[#C9D6FF]' : 'text-gora-muted'}`}>{text}</p>
    </div>
  )
}

export function Steps({ steps, dark = false }: { steps: string[]; dark?: boolean }) {
  return (
    <ol className="space-y-4">
      {steps.map((s, i) => (
        <li key={i} className="flex gap-4">
          <span className={`flex h-9 w-9 shrink-0 items-center justify-center rounded-full font-display text-base font-bold ${dark ? 'bg-gora-orange text-white' : 'bg-gora-blue text-white'}`}>{i + 1}</span>
          <span className={`pt-1.5 leading-relaxed ${dark ? 'text-[#EEF2FF]' : 'text-gora-text'}`}>{s}</span>
        </li>
      ))}
    </ol>
  )
}

/** The navy → royal-blue ground of the app banners, with optional city art fading in on the right. */
export function NavyHero({ children, art, className = '' }: { children: React.ReactNode; art?: string; className?: string }) {
  return (
    <section className={`relative overflow-hidden bg-gradient-to-br from-gora-navy via-[#071a63] to-gora-blue text-white ${className}`}>
      {art && (
        // Faded in with a mask, not a coloured overlay: the section behind is a
        // diagonal gradient, so any solid overlay colour leaves a visible seam.
        <div aria-hidden className="pointer-events-none absolute inset-y-0 right-0 hidden w-[60%] lg:block"
          style={{ maskImage: 'linear-gradient(to right, transparent, #000 45%)', WebkitMaskImage: 'linear-gradient(to right, transparent, #000 45%)' }}>
          <div className="absolute inset-0 bg-cover bg-center opacity-40" style={{ backgroundImage: `url(${art})` }} />
        </div>
      )}
      <div aria-hidden className="pointer-events-none absolute -left-24 -top-24 h-72 w-72 rounded-full bg-gora-light/25 blur-3xl" />
      <Container className="relative">{children}</Container>
    </section>
  )
}

/** The white "GORA CABS" pill from the app banners. */
export function BrandPill({ label = 'GORA CABS' }: { label?: string }) {
  return (
    <span className="inline-flex items-center gap-2.5 rounded-full bg-white py-1.5 pl-2 pr-4 shadow-sm">
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src="/site/logo-mark-navy.webp" alt="" width={44} height={25} className="h-6 w-auto" />
      <span className="font-display text-sm font-extrabold tracking-[0.12em] text-gora-blue">{label}</span>
    </span>
  )
}
