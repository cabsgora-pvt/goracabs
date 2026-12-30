import Link from 'next/link'
import {
  ArrowRight, MapPin, KeyRound, Siren, Share2, BadgeCheck, Wallet, Languages, Banknote, Smartphone,
} from 'lucide-react'
import { SERVICES, CITY_RIDE_STEPS } from '@/lib/site-content'
import { activeCities, activeVehicles, captainPass, siteFaqs, rupees, SITE_URL, STORE } from '@/lib/site-data'
import { pageMeta } from '@/lib/site-meta'
import {
  Section, Container, Heading, ButtonLink, TextLink, PlayButton, PhoneFrame, ServiceTile, FeatureCard, Steps, NavyHero, BrandPill,
} from '@/components/site/ui'
import { FaqList } from '@/components/site/faq-list'

export const revalidate = 300

export const metadata = pageMeta({
  description: 'Book a bike, auto or cab, send a parcel, rent by the hour, go outstation or hire a driver for your own car with Gora Cabs. Live tracking, ride PIN and SOS on every trip.',
  path: '/',
})

const SERVICE_LABEL: Record<string, string> = { taxi: 'City rides', delivery: 'Parcel', rental: 'Rental', outstation: 'Outstation' }

const BANNERS = [
  { src: '/site/banner-ride.webp', href: '/cab', alt: 'Jodhpur ki apni ride — Bike, Auto ya Cab, ek tap mein book karo' },
  { src: '/site/banner-outstation.webp', href: '/outstation', alt: 'Outstation trip pe chalo — one-way ya round trip, shehar ke bahar aaram se' },
  { src: '/site/banner-parcel.webp', href: '/parcel-delivery', alt: 'Parcel bhejo, tension nahi — pickup se drop tak app par live track karo' },
  { src: '/site/banner-rental.webp', href: '/rental', alt: 'Rental cab ya apna driver — ghanton ke liye cab, ya apni gaadi ke liye driver' },
]

const LANGUAGES = ['English', 'हिंदी', 'ગુજરાતી', 'मराठी', 'ਪੰਜਾਬੀ', 'বাংলা', 'राजस्थानी']

export default async function HomePage() {
  const [cities, vehicles, pass, faqs] = await Promise.all([activeCities(), activeVehicles(), captainPass(), siteFaqs('rider')])
  const cheapest = pass.plans[0]
  const org = {
    '@context': 'https://schema.org',
    '@type': 'Organization',
    name: 'Gora Cabs',
    url: SITE_URL,
    logo: `${SITE_URL}/icon.png`,
    sameAs: [STORE.rider, STORE.captain],
  }

  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(org) }} />

      {/* ── Hero ── */}
      <NavyHero art="/site/bg-lane.webp">
        <div className="grid items-center gap-12 py-14 sm:py-16 lg:grid-cols-[1.1fr_0.9fr] lg:py-20">
          <div>
            <BrandPill />
            <h1 className="mt-6 font-display text-[2.5rem] font-extrabold leading-[1.05] sm:text-6xl">
              Bike, Auto ya Cab{"\u00a0"}—
              <span className="block text-gora-orange">ek tap mein book karo</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">
              Rides, parcels, rentals, outstation trips and a driver for your own car. Live tracking, a ride PIN and SOS on every trip.
            </p>
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <PlayButton light />
              <ButtonLink href="/captain" variant="outlineDark">Drive with Gora <ArrowRight className="h-4 w-4" aria-hidden /></ButtonLink>
            </div>
            {cities.length > 0 && (
              <div className="mt-8 flex flex-wrap items-center gap-2 text-sm text-[#C9D6FF]">
                <MapPin className="h-4 w-4" aria-hidden /> Now in
                {cities.map(c => <span key={c} className="rounded-full bg-white/10 px-3 py-1 font-medium text-white ring-1 ring-white/15">{c}</span>)}
              </div>
            )}
          </div>
          <div className="relative mx-auto w-full max-w-[19rem] sm:max-w-sm lg:mx-0 lg:ml-auto lg:max-w-[26rem]">
            <PhoneFrame src="/site/shot-rider-home.webp" alt="Gora Cabs app home screen with the Services grid" className="relative z-10 w-[78%]" priority />
            <PhoneFrame src="/site/shot-rider-pin.webp" alt="Gora Cabs ride screen showing the ride PIN, SOS and the captain's details" className="absolute -right-2 top-16 hidden w-[62%] rotate-3 opacity-95 sm:block" />
          </div>
        </div>
      </NavyHero>

      {/* ── Services grid (the app's home tiles) ── */}
      <Section id="services">
        <Heading eyebrow="Services" title="Ek app, har safar" sub="Everything you can book in the Gora Cabs app — the same tiles you see on its home screen." center />
        <div className="mx-auto mt-10 grid max-w-4xl grid-cols-4 gap-x-3 gap-y-6 sm:gap-x-6">
          {SERVICES.map(s => <ServiceTile key={s.slug} href={`/${s.slug}`} icon={s.icon} label={s.label} />)}
          <ServiceTile href="/contact" icon="/site/icon-inquiry.webp" label="Inquiry" />
        </div>
      </Section>

      {/* ── The app's own banners ── */}
      <section className="pb-16 sm:pb-20">
        <Container>
          <div className="grid gap-4 sm:grid-cols-2">
            {BANNERS.map(b => (
              <Link key={b.src} href={b.href} className="group block overflow-hidden rounded-3xl shadow-sm ring-1 ring-black/5 focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange">
                {/* eslint-disable-next-line @next/next/no-img-element */}
                <img src={b.src} alt={b.alt} width={1260} height={600} className="h-auto w-full transition duration-300 group-hover:scale-[1.02]" loading="lazy" decoding="async" />
              </Link>
            ))}
          </div>
        </Container>
      </section>

      {/* ── How it works ── */}
      <section className="bg-gora-bg py-16 sm:py-20">
        <Container className="grid items-center gap-12 lg:grid-cols-2">
          <div className="order-2 mx-auto w-full max-w-[17rem] lg:order-1">
            <PhoneFrame src="/site/shot-rider-choose.webp" alt="Choose a ride: Mini Cabs and Prime Sedan with seats, arrival time and fare" />
          </div>
          <div className="order-1 lg:order-2">
            <Heading eyebrow="How it works" title="Book karna aasaan hai" sub="See the fare and the nearest captain before you confirm." />
            <div className="mt-8"><Steps steps={CITY_RIDE_STEPS} /></div>
            <div className="mt-8"><PlayButton /></div>
          </div>
        </Container>
      </section>

      {/* ── Vehicles (admin's live vehicle types) ── */}
      {vehicles.length > 0 && (
        <Section>
          <Heading eyebrow="Vehicles" title="Har zarurat ke liye gaadi" sub="Pick by the number of seats. The app shows each vehicle's fare and arrival time for your trip." />
          <div className="mt-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            {vehicles.map(v => (
              <div key={v.name} className="flex items-center gap-4 rounded-3xl bg-white p-4 ring-1 ring-gray-200/80 shadow-sm">
                <div className="flex h-24 w-32 shrink-0 items-center justify-center rounded-2xl bg-gora-soft">
                  {/* eslint-disable-next-line @next/next/no-img-element */}
                  <img src={v.image} alt="" width={480} height={300} className="h-auto w-[92%]" loading="lazy" decoding="async" />
                </div>
                <div className="min-w-0">
                  <p className="font-display text-lg font-bold text-gora-ink">{v.name}</p>
                  {v.seats > 0 && <p className="text-sm text-gora-muted">{v.seats} {v.seats === 1 ? 'seat' : 'seats'}{v.tagline ? ` · ${v.tagline}` : ''}</p>}
                  <div className="mt-2 flex flex-wrap gap-1.5">
                    {v.services.filter(s => SERVICE_LABEL[s]).map(s => (
                      <span key={s} className="rounded-full bg-gora-orangeSoft px-2.5 py-0.5 text-xs font-semibold text-gora-cta">{SERVICE_LABEL[s]}</span>
                    ))}
                  </div>
                </div>
              </div>
            ))}
          </div>
        </Section>
      )}

      {/* ── Safety ── */}
      <section className="relative overflow-hidden bg-gora-navy py-16 text-white sm:py-20">
        <div aria-hidden className="pointer-events-none absolute -right-32 top-0 h-96 w-96 rounded-full bg-gora-blue/40 blur-3xl" />
        <Container className="relative grid items-center gap-12 lg:grid-cols-[1.2fr_0.8fr]">
          <div>
            <Heading dark eyebrow="Safety" title="Har ride pe aapki suraksha" sub="Safety tools are built into every trip, not hidden in a menu." />
            <div className="mt-8 grid gap-4 sm:grid-cols-2">
              <FeatureCard dark icon={<KeyRound className="h-5 w-5" aria-hidden />} title="Ride PIN" text="The ride starts only with your 4-digit PIN — share it once you are in the right vehicle." />
              <FeatureCard dark icon={<Siren className="h-5 w-5" aria-hidden />} title="SOS" text="Call 112, alert your emergency contacts with your live location and reach the Gora safety team." />
              <FeatureCard dark icon={<Share2 className="h-5 w-5" aria-hidden />} title="Share your trip" text="Send family a live tracking link. They can follow your ride without the app." />
              <FeatureCard dark icon={<BadgeCheck className="h-5 w-5" aria-hidden />} title="Verified captains" text="Licence, RC, insurance and Aadhaar are checked by Gora before a captain can take rides." />
            </div>
            <div className="mt-8"><TextLink href="/safety" dark>All safety features</TextLink></div>
          </div>
          <div className="mx-auto w-full max-w-[16rem]">
            <PhoneFrame src="/site/shot-rider-pin.webp" alt="Ride screen with the PIN, SOS button, Share and Safety buttons" />
          </div>
        </Container>
      </section>

      {/* ── Pay & language ── */}
      <Section>
        <div className="grid gap-6 lg:grid-cols-2">
          <div className="rounded-3xl bg-gora-soft p-8">
            <Wallet className="h-8 w-8 text-gora-blue" aria-hidden />
            <h2 className="mt-4 font-display text-2xl font-bold text-gora-ink">Pay your way</h2>
            <ul className="mt-4 space-y-3 text-gora-text">
              <li className="flex gap-3"><Banknote className="h-5 w-5 shrink-0 text-gora-blue" aria-hidden />Cash to the captain at the end of the trip</li>
              <li className="flex gap-3"><Wallet className="h-5 w-5 shrink-0 text-gora-blue" aria-hidden />Your Gora wallet</li>
              <li className="flex gap-3"><Smartphone className="h-5 w-5 shrink-0 text-gora-blue" aria-hidden />Online payment, shown in the app where it is available in your city</li>
            </ul>
            <p className="mt-4 text-sm text-gora-muted">Every trip has an invoice you can download or share as a PDF.</p>
          </div>
          <div className="rounded-3xl bg-gora-orangeSoft p-8">
            <Languages className="h-8 w-8 text-gora-cta" aria-hidden />
            <h2 className="mt-4 font-display text-2xl font-bold text-gora-ink">Apni bhasha mein</h2>
            <p className="mt-2 text-gora-text">The Gora Cabs app speaks {LANGUAGES.length} languages:</p>
            <div className="mt-4 flex flex-wrap gap-2">
              {LANGUAGES.map(l => <span key={l} className="rounded-full bg-white px-3.5 py-1.5 text-sm font-semibold text-gora-ink ring-1 ring-orange-200">{l}</span>)}
            </div>
          </div>
        </div>
      </Section>

      {/* ── Cities ── */}
      {cities.length > 0 && (
        <section className="pb-16 sm:pb-20">
          <Container>
            <div className="flex flex-col items-start justify-between gap-6 rounded-3xl bg-white p-8 ring-1 ring-gray-200 sm:flex-row sm:items-center">
              <div>
                <h2 className="font-display text-2xl font-bold text-gora-ink">Abhi in shehron mein</h2>
                <div className="mt-3 flex flex-wrap gap-2">
                  {cities.map(c => <span key={c} className="inline-flex items-center gap-1.5 rounded-full bg-gora-soft px-3.5 py-1.5 text-sm font-semibold text-gora-blue"><MapPin className="h-4 w-4" aria-hidden />{c}</span>)}
                </div>
              </div>
              <TextLink href="/cities">See cities</TextLink>
            </div>
          </Container>
        </section>
      )}

      {/* ── Captain ── */}
      <section className="bg-gradient-to-br from-gora-orangeSoft to-white py-16 sm:py-20">
        <Container className="grid items-center gap-12 lg:grid-cols-2">
          <div>
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src="/site/captain-logo.webp" alt="Gora Captain" width={700} height={399} className="h-20 w-auto" loading="lazy" />
            <h2 className="mt-6 font-display text-3xl font-bold leading-tight text-gora-ink sm:text-4xl">Gora Captain banke, apne time pe chalao</h2>
            <p className="mt-4 text-lg leading-relaxed text-gora-muted">
              Have a bike, auto or car? Join Gora Captain, go online when you want and see the pickup, drop and your estimated earning on every request before you accept.
            </p>
            {cheapest && (
              <p className="mt-5 inline-flex flex-wrap items-center gap-2 rounded-2xl bg-white px-4 py-3 text-sm font-semibold text-gora-ink ring-1 ring-orange-200">
                Captain Pass: 0% commission while it is active — from {rupees(cheapest.price)} for {cheapest.label}
                {pass.gstPercent > 0 && <span className="font-normal text-gora-muted">+ {pass.gstPercent}% GST</span>}
              </p>
            )}
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <PlayButton app="captain" />
              <ButtonLink href="/captain" variant="outline">How to join <ArrowRight className="h-4 w-4" aria-hidden /></ButtonLink>
            </div>
          </div>
          <div className="mx-auto w-full max-w-[16rem]">
            <PhoneFrame src="/site/shot-captain-online.webp" alt="Gora Captain app online on the map of Jodhpur, with ride preferences and Go Home" />
          </div>
        </Container>
      </section>

      {/* ── FAQ ── */}
      {faqs.length > 0 && (
        <Section>
          <div className="grid gap-10 lg:grid-cols-[0.8fr_1.2fr]">
            <div>
              <Heading eyebrow="Help" title="Aapke sawaal" sub="Quick answers from the help screen in the app." />
              <div className="mt-6"><TextLink href="/faq">All FAQs</TextLink></div>
            </div>
            <FaqList faqs={faqs.slice(0, 6)} />
          </div>
        </Section>
      )}

      {/* ── Final call to action ── */}
      <NavyHero art="/site/bg-fort.webp">
        <div className="flex flex-col items-start justify-between gap-8 py-14 lg:flex-row lg:items-center">
          <div>
            <h2 className="font-display text-3xl font-bold sm:text-4xl">Apni agli ride, <span className="text-gora-orange">Gora ke saath</span></h2>
            <p className="mt-3 text-[#D6E0FF]">Download the app and book your first ride in a few taps.</p>
          </div>
          <div className="flex flex-wrap gap-3">
            <PlayButton light />
            <PlayButton app="captain" light />
          </div>
        </div>
      </NavyHero>
    </>
  )
}
