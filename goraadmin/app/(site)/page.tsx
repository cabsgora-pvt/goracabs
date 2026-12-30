import Link from 'next/link'
import {
  ArrowRight, MapPin, KeyRound, Siren, Share2, BadgeCheck, Wallet, Languages, Banknote, Smartphone, Users, IndianRupee,
} from 'lucide-react'
import { SERVICES, CITY_RIDE_STEPS } from '@/lib/site-content'
import { activeCities, activeVehicles, captainPass, siteFaqs, rupees, SITE_URL, STORE } from '@/lib/site-data'
import { loadSiteFares, citySlug, type CityFares } from '@/lib/site-fares'
import { fareCheckCities } from '@/lib/site-fare-calc'
import { pageMeta } from '@/lib/site-meta'
import {
  Section, Container, Heading, ButtonLink, TextLink, PlayButton, PhoneFrame, ServiceCard, FeatureCard, Steps, NavyHero, BrandPill, AppQr, PromoBanner,
} from '@/components/site/ui'
import { VehiclePhoto } from '@/components/site/vehicle-art'
import { FareCheck } from '@/components/site/fare-check'
import { FaqList } from '@/components/site/faq-list'

export const revalidate = 300

export const metadata = pageMeta({
  description: 'Book a bike, auto or cab, send a parcel, rent by the hour, go outstation or hire a driver for your own car with Gora Cabs. Live tracking, ride PIN and SOS on every trip.',
  path: '/',
})

const SERVICE_LABEL: Record<string, string> = { taxi: 'City rides', delivery: 'Parcel', rental: 'Rental', outstation: 'Outstation' }

/** What a city's rate card offers, in the app's words. */
function offers(c: CityFares | undefined): string[] {
  if (!c) return []
  return [
    c.taxi.length && 'City rides', c.delivery.length && 'Parcel', c.rental.length && 'Rental',
    c.outstation.length && 'Outstation', c.hire.length && 'Hire driver',
  ].filter(Boolean) as string[]
}

const BANNERS: React.ComponentProps<typeof PromoBanner>[] = [
  { href: '/cab', title: ['Shehar ki apni ride', 'Bike, Auto ya Cab'], sub: 'Fare dekho, ek tap mein book karo', chips: ['Bike', 'Auto', 'Cab'], photo: ['sedan', 'bike', 'auto'] },
  { href: '/outstation', title: ['Outstation', 'trip pe chalo'], sub: 'One-way ya round trip — shehar ke bahar, aaram se', chips: ['One-way', 'Round trip'], photo: ['suv'], badge: 'route' },
  { href: '/parcel-delivery', title: ['Parcel bhejo,', 'tension nahi'], sub: 'Pickup se drop tak, app par live track karo', chips: ['Live tracking', 'Delivery PIN'], photo: ['bike', 'auto'], badge: 'package' },
  { href: '/rental', title: ['Rental cab ya', 'apna driver'], sub: 'Ghanton ke liye cab, ya apni gaadi ke liye driver', chips: ['Rental', 'Hire driver'], photo: ['cab'], badge: 'clock' },
]

const LANGUAGES = ['English', 'हिंदी', 'ગુજરાતી', 'मराठी', 'ਪੰਜਾਬੀ', 'বাংলা', 'राजस्थानी']

export default async function HomePage() {
  const [cities, vehicles, pass, faqs, fares] = await Promise.all([activeCities(), activeVehicles(), captainPass(), siteFaqs('rider'), loadSiteFares()])
  const cheapest = pass.plans[0]
  const checkCities = fareCheckCities(fares.cities)
  const fareBy = new Map(fares.cities.map(c => [c.slug, c]))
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

      {/* ── Hero: headline + the fare check ── */}
      <NavyHero art="/site/bg-lane.webp">
        <div className="grid items-center gap-10 py-12 sm:py-16 lg:grid-cols-[1.05fr_0.95fr] lg:gap-12 lg:py-20">
          <div>
            <BrandPill />
            <h1 className="mt-6 font-display text-[2.5rem] font-extrabold leading-[1.05] sm:text-6xl">
              Bike, Auto ya Cab{"\u00a0"}—
              <span className="block text-gora-orange">ek tap mein book karo</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">
              Rides, parcels, rentals, outstation trips and a driver for your own car. See the fare before you book, with live tracking, a ride PIN and SOS on every trip.
            </p>
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <PlayButton light />
              <ButtonLink href="/captain" variant="outlineDark">Drive with Gora <ArrowRight className="h-4 w-4" aria-hidden /></ButtonLink>
            </div>
            <ul className="mt-8 grid max-w-xl grid-cols-2 gap-2 text-sm sm:grid-cols-4">
              {[
                { icon: IndianRupee, label: 'Fare first' },
                { icon: KeyRound, label: 'Ride PIN' },
                { icon: Share2, label: 'Share trip' },
                { icon: Siren, label: 'SOS' },
              ].map(t => (
                <li key={t.label} className="flex items-center gap-2 rounded-2xl bg-white/[0.07] px-3 py-2.5 font-semibold text-white ring-1 ring-white/10">
                  <t.icon className="h-4 w-4 shrink-0 text-gora-orange" aria-hidden />{t.label}
                </li>
              ))}
            </ul>
            {cities.length > 0 && (
              <div className="mt-6 flex flex-wrap items-center gap-2 text-sm text-[#C9D6FF]">
                <MapPin className="h-4 w-4" aria-hidden /> Now in
                {cities.map(c => (
                  <Link key={c} href={`/cities/${citySlug(c)}`} className="rounded-full bg-white/10 px-3 py-1 font-medium text-white ring-1 ring-white/15 transition hover:bg-white/20">{c}</Link>
                ))}
              </div>
            )}
          </div>
          {checkCities.length > 0 ? (
            <div className="relative mx-auto w-full max-w-lg lg:ml-auto">
              <div aria-hidden className="absolute -inset-4 rounded-[2.5rem] bg-gora-light/20 blur-2xl" />
              <FareCheck cities={checkCities} parcelSizes={fares.parcelSizes} surge={fares.surge} storeUrl={STORE.rider} className="relative" />
            </div>
          ) : (
            <div className="relative mx-auto w-full max-w-[19rem] sm:max-w-sm lg:mx-0 lg:ml-auto lg:max-w-[26rem]">
              <PhoneFrame src="/site/shot-rider-home.webp" alt="Gora Cabs app home screen with the Services grid" className="relative z-10 w-[78%]" priority />
              <PhoneFrame src="/site/shot-rider-pin.webp" alt="Gora Cabs ride screen showing the ride PIN, SOS and the captain's details" className="absolute -right-2 top-16 hidden w-[62%] rotate-3 opacity-95 sm:block" />
            </div>
          )}
        </div>
      </NavyHero>

      {/* ── The fleet: the admin's live vehicle types, as photographed in the app ── */}
      {vehicles.length > 0 && (
        <section className="relative bg-white pt-14 sm:pt-16">
          <Container>
            <div className="flex flex-wrap items-end justify-between gap-4">
              <Heading eyebrow="Vehicles" title="Bike se SUV tak, har safar ke liye" sub="Pick by seats and budget. The app shows each vehicle's fare and how far the nearest captain is." />
              <TextLink href="/fares">Compare fares</TextLink>
            </div>
          </Container>
          <div className="mx-auto mt-8 max-w-6xl">
            <ul className="flex snap-x snap-mandatory gap-4 overflow-x-auto px-5 pb-4 sm:px-6 lg:grid lg:grid-cols-[repeat(auto-fit,minmax(10.5rem,1fr))] lg:overflow-visible lg:px-8 [scrollbar-width:none] [&::-webkit-scrollbar]:hidden">
              {vehicles.map(v => (
                <li key={v.name} className="w-[15.5rem] shrink-0 snap-start lg:w-auto">
                  <div className="group h-full rounded-3xl bg-gradient-to-b from-gora-soft via-[#F3F6FF] to-white p-4 ring-1 ring-gora-blue/10 transition hover:-translate-y-1 hover:shadow-xl hover:shadow-gora-blue/10">
                    <div className="flex aspect-[1.45] items-end justify-center">
                      <VehiclePhoto kind={v.kind} alt={v.name}
                        className={`transition duration-300 group-hover:scale-[1.04] ${v.kind === 'bike' ? 'w-[70%]' : v.kind === 'auto' ? 'w-[62%]' : 'w-full'}`} />
                    </div>
                    <p className="mt-3 font-display text-lg font-bold text-gora-ink">{v.name}</p>
                    {v.seats > 0 && <p className="flex items-center gap-1.5 text-sm text-gora-muted"><Users className="h-4 w-4" aria-hidden />{v.seats} {v.seats === 1 ? 'seat' : 'seats'}</p>}
                    <div className="mt-2 flex flex-wrap gap-1.5">
                      {v.services.filter(x => SERVICE_LABEL[x]).map(x => (
                        <span key={x} className="rounded-full bg-white px-2 py-0.5 text-[11px] font-semibold text-gora-blue ring-1 ring-gora-blue/15">{SERVICE_LABEL[x]}</span>
                      ))}
                    </div>
                  </div>
                </li>
              ))}
            </ul>
          </div>
        </section>
      )}

      {/* ── Services ── */}
      <Section id="services">
        <Heading eyebrow="Services" title="Ek app, har safar" sub="Everything you can book in the Gora Cabs app." center />
        <div className="mt-10 grid grid-cols-2 gap-3 sm:gap-4 lg:grid-cols-4">
          {SERVICES.map(x => (
            <ServiceCard key={x.slug} href={`/${x.slug}`} label={x.title} photo={x.photo} badge={x.badge} sub={`${x.headline[0]} ${x.headline[1]}`} />
          ))}
          <Link href="/fares" className="group relative flex flex-col justify-between overflow-hidden rounded-3xl bg-gora-navy p-4 text-white transition duration-300 hover:-translate-y-1 hover:shadow-xl hover:shadow-gora-navy/30 focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange sm:p-5">
            <div aria-hidden className="pointer-events-none absolute -right-10 -top-10 h-40 w-40 rounded-full bg-gora-blue/60 blur-2xl" />
            <span className="relative flex h-12 w-12 items-center justify-center rounded-2xl bg-gora-orange text-white"><IndianRupee className="h-6 w-6" aria-hidden /></span>
            <span className="relative mt-6">
              <span className="block font-display text-lg font-bold sm:text-xl">Fares</span>
              <span className="mt-0.5 block text-sm leading-snug text-[#C9D6FF]">Har gaadi ka rate, har shehar ka</span>
              <span className="mt-3 inline-flex items-center gap-1.5 text-sm font-semibold text-gora-orange">See fares <ArrowRight className="h-4 w-4 transition group-hover:translate-x-0.5" aria-hidden /></span>
            </span>
          </Link>
        </div>
      </Section>

      {/* ── The app's own banners ── */}
      <section className="pb-16 sm:pb-20">
        <Container>
          <div className="grid gap-4 md:grid-cols-2">
            {BANNERS.map(b => <PromoBanner key={b.href} {...b} />)}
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
            <div className="flex flex-wrap items-end justify-between gap-4">
              <Heading eyebrow="Cities" title="Abhi in shehron mein" />
              <TextLink href="/cities">All cities</TextLink>
            </div>
            <div className="mt-8 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
              {cities.map(c => {
                const f = fareBy.get(citySlug(c))
                const list = offers(f)
                return (
                  <Link key={c} href={`/cities/${citySlug(c)}`} className="group flex items-start gap-4 rounded-3xl bg-white p-5 ring-1 ring-gray-200 shadow-sm transition hover:-translate-y-0.5 hover:shadow-lg hover:ring-gora-blue/30 focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange">
                    <span className="flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl bg-gora-soft text-gora-blue transition group-hover:bg-gora-blue group-hover:text-white"><MapPin className="h-6 w-6" aria-hidden /></span>
                    <span className="min-w-0 flex-1">
                      <span className="flex items-center justify-between gap-2">
                        <span className="font-display text-xl font-bold text-gora-ink">{c}</span>
                        <ArrowRight className="h-4 w-4 text-gora-blue transition group-hover:translate-x-0.5" aria-hidden />
                      </span>
                      <span className="mt-1 block text-sm text-gora-muted">{list.length ? list.join(' · ') : 'Book in the Gora Cabs app'}</span>
                    </span>
                  </Link>
                )
              })}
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
            <div className="mt-5 grid max-w-md grid-cols-3 gap-3">
              {([['bike', 'Bike'], ['auto', 'Auto'], ['cab', 'Car']] as const).map(([k, l]) => (
                <div key={k} className="rounded-2xl bg-white p-2.5 text-center ring-1 ring-orange-100">
                  <div className="flex aspect-[1.5] items-end justify-center"><VehiclePhoto kind={k} className={k === 'cab' ? 'w-full' : 'w-[70%]'} /></div>
                  <p className="mt-1 text-sm font-semibold text-gora-ink">{l}</p>
                </div>
              ))}
            </div>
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
          <div className="flex flex-wrap gap-3 lg:hidden">
            <PlayButton light />
            <PlayButton app="captain" light />
          </div>
          <div className="hidden gap-4 lg:flex">
            <AppQr dark />
            <AppQr app="captain" dark />
          </div>
        </div>
      </NavyHero>
    </>
  )
}
