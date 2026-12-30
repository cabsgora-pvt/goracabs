import Link from 'next/link'
import { MapPin, CheckCircle2, AlertTriangle, Users, ArrowRight } from 'lucide-react'
import { SERVICES, type ServiceSlug, serviceBySlug } from '@/lib/site-content'
import { activeCities, activeVehicles, STORE } from '@/lib/site-data'
import { loadSiteFares } from '@/lib/site-fares'
import { fareCheckCities, type FareTab } from '@/lib/site-fare-calc'
import { Container, Section, Heading, PlayButton, Steps, NavyHero, BrandPill, ServiceCard, TextLink } from './ui'
import { ServicePhoto, VehiclePhoto } from './vehicle-art'
import { FareCheck } from './fare-check'
import { ServiceRates, type RateService } from './fare-tables'

const ART: Partial<Record<ServiceSlug, string>> = {
  'bike-taxi': '/site/bg-ride.webp', 'auto-rickshaw': '/site/bg-lane.webp', cab: '/site/bg-taxi.webp',
  rental: '/site/bg-taxi.webp', outstation: '/site/bg-fort.webp', 'parcel-delivery': '/site/bg-lane.webp', 'hire-a-driver': '/site/bg-taxi.webp',
}

/** Which fare-check tab a service page shows (rentals and hire show their rate tables instead). */
const FARE_TAB: Partial<Record<ServiceSlug, FareTab>> = {
  'bike-taxi': 'ride', 'auto-rickshaw': 'ride', cab: 'ride', 'parcel-delivery': 'parcel', outstation: 'outstation',
}

/** Which rate table a service page shows. */
const RATES: Record<ServiceSlug, RateService> = {
  'bike-taxi': 'taxi', 'auto-rickshaw': 'taxi', cab: 'taxi', rental: 'rental', outstation: 'outstation',
  'parcel-delivery': 'delivery', 'hire-a-driver': 'hire',
}

export async function ServicePage({ slug }: { slug: ServiceSlug }) {
  const s = serviceBySlug(slug)
  const [cities, all, fares] = await Promise.all([activeCities(), activeVehicles(), loadSiteFares()])
  // Vehicles that offer this service; the city-ride pages split taxi by kind.
  const vehicles = slug === 'hire-a-driver' ? [] : all.filter(v =>
    v.services.includes(s.serviceKey) && (!s.kinds || s.kinds.includes(v.kind)))
  const others = SERVICES.filter(x => x.slug !== slug)
  const tab = FARE_TAB[slug]
  const checkCities = tab ? fareCheckCities(fares.cities, { tabs: [tab], kinds: s.kinds }) : []
  const service = RATES[slug]
  const hasRates = fares.cities.some(c => {
    if (service === 'taxi') return c.taxi.some(r => !s.kinds || s.kinds.includes(r.kind))
    return (service === 'delivery' ? c.delivery : service === 'rental' ? c.rental : service === 'outstation' ? c.outstation : c.hire).length > 0
  })

  return (
    <>
      <NavyHero art={ART[slug]}>
        <div className="grid items-center gap-10 py-14 sm:py-16 lg:grid-cols-[1.1fr_0.9fr]">
          <div>
            <BrandPill />
            <p className="mt-6 text-sm font-semibold uppercase tracking-wider text-orange-200">{s.title}</p>
            <h1 className="mt-2 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
              {s.headline[0]}
              <span className="block text-gora-orange">{s.headline[1]}</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">{s.intro}</p>
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <PlayButton light />
              {(checkCities.length > 0 || hasRates) && (
                <a href="#fares" className="inline-flex items-center gap-2 rounded-2xl bg-white/5 px-5 py-3 text-sm font-semibold text-white ring-1 ring-inset ring-white/30 transition hover:bg-white/10 focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange">
                  See fares <ArrowRight className="h-4 w-4" aria-hidden />
                </a>
              )}
            </div>
            {cities.length > 0 && (
              <p className="mt-6 flex flex-wrap items-center gap-2 text-sm text-[#C9D6FF]">
                <MapPin className="h-4 w-4" aria-hidden /> Available in the Gora Cabs app in {cities.join(', ')}
              </p>
            )}
          </div>
          <div className="relative mx-auto w-full max-w-md">
            <div aria-hidden className="absolute inset-x-6 bottom-2 top-10 rounded-[2.5rem] bg-gora-light/30 blur-2xl" />
            <div className="relative overflow-hidden rounded-[2rem] bg-gradient-to-b from-white via-white to-gora-soft px-6 pb-8 pt-10 shadow-2xl shadow-black/30">
              <div aria-hidden className="absolute inset-x-0 bottom-0 h-16 bg-gradient-to-t from-[#dfe6fb] to-transparent" />
              <div className="relative aspect-[1.45]"><ServicePhoto photo={s.photo} badge={s.badge} size="lg" priority /></div>
            </div>
          </div>
        </div>
      </NavyHero>

      <Section>
        <Heading eyebrow={`Why ${s.label}`} title={`${s.title} with Gora`} />
        <div className="mt-10 grid gap-4 sm:grid-cols-2">
          {s.highlights.map(h => (
            <div key={h.title} className="flex gap-4 rounded-3xl bg-white p-6 ring-1 ring-gray-200/80 shadow-sm">
              <CheckCircle2 className="mt-0.5 h-6 w-6 shrink-0 text-gora-blue" aria-hidden />
              <div>
                <h3 className="font-display text-lg font-bold text-gora-ink">{h.title}</h3>
                <p className="mt-1 text-sm leading-relaxed text-gora-muted">{h.text}</p>
              </div>
            </div>
          ))}
        </div>
        {s.notes?.map(n => (
          <p key={n} className="mt-6 flex gap-3 rounded-2xl bg-gora-orangeSoft p-4 text-sm text-gora-text">
            <AlertTriangle className="h-5 w-5 shrink-0 text-gora-cta" aria-hidden />{n}
          </p>
        ))}
      </Section>

      {vehicles.length > 0 && (
        <section className="pb-16 sm:pb-20">
          <Container>
            <h2 className="font-display text-2xl font-bold text-gora-ink sm:text-3xl">Vehicles for {s.label.toLowerCase()}</h2>
            <div className="mt-6 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
              {vehicles.map(v => (
                <div key={v.name} className="rounded-3xl bg-gradient-to-b from-gora-soft to-white p-5 ring-1 ring-gora-blue/10">
                  <div className="mx-auto flex aspect-[1.7] w-full max-w-[17rem] items-end justify-center">
                    <VehiclePhoto kind={v.kind} alt={v.name} className={v.kind === 'bike' || v.kind === 'auto' ? 'w-[62%]' : 'w-[88%]'} />
                  </div>
                  <p className="mt-3 font-display text-xl font-bold text-gora-ink">{v.name}</p>
                  <p className="flex items-center gap-1.5 text-sm text-gora-muted">
                    {v.seats > 0 && <><Users className="h-4 w-4" aria-hidden />{v.seats} {v.seats === 1 ? 'seat' : 'seats'}</>}
                    {v.tagline && <span>{v.seats > 0 ? '· ' : ''}{v.tagline}</span>}
                  </p>
                </div>
              ))}
            </div>
          </Container>
        </section>
      )}

      {(checkCities.length > 0 || hasRates) && (
        <section id="fares" className="scroll-mt-20 bg-gora-bg py-16 sm:py-20">
          <Container>
            <Heading eyebrow="Fares" title={`${s.title} fares`} sub="The rates the app charges in each city, straight from Gora's fare settings. The app shows your exact fare before you book." />
            <div className={`mt-10 grid grid-cols-1 items-start gap-6 ${checkCities.length > 0 ? 'lg:grid-cols-[minmax(0,0.9fr)_minmax(0,1.1fr)]' : ''}`}>
              {checkCities.length > 0 && (
                <FareCheck cities={checkCities} parcelSizes={fares.parcelSizes} surge={fares.surge} storeUrl={STORE.rider} title={`${s.label} fare check`} />
              )}
              <ServiceRates service={service} cities={fares.cities} surge={fares.surge} kinds={s.kinds} title={`${s.label} rates by city`} />
            </div>
            <div className="mt-8"><TextLink href="/fares">All fares, every city</TextLink></div>
          </Container>
        </section>
      )}

      <section className="py-16 sm:py-20">
        <Container className="grid gap-10 lg:grid-cols-2">
          <div>
            <Heading eyebrow="How to book" title="Kaise book karein" />
            <div className="mt-8"><Steps steps={s.steps} /></div>
          </div>
          <div className="relative flex flex-col justify-center overflow-hidden rounded-3xl bg-gora-navy p-8 text-white">
            <div aria-hidden className="pointer-events-none absolute -right-20 -top-20 h-64 w-64 rounded-full bg-gora-blue/50 blur-3xl" />
            <p className="relative font-display text-2xl font-bold">Get the Gora Cabs app</p>
            <p className="relative mt-2 text-[#C9D6FF]">{s.title} and every other Gora service live in one app.</p>
            <div className="relative mt-6"><PlayButton light /></div>
          </div>
        </Container>
      </section>

      <section className="bg-gora-bg py-16 sm:py-20">
        <Container>
          <h2 className="font-display text-2xl font-bold text-gora-ink sm:text-3xl">More from Gora</h2>
          <div className="mt-6 grid grid-cols-2 gap-3 sm:grid-cols-3 sm:gap-4 lg:grid-cols-6">
            {others.map(o => <ServiceCard key={o.slug} href={`/${o.slug}`} label={o.label} photo={o.photo} badge={o.badge} compact />)}
          </div>
          <p className="mt-8 text-sm text-gora-muted">Questions? See the <Link href="/faq" className="font-semibold text-gora-blue">FAQs</Link> or <Link href="/contact" className="font-semibold text-gora-blue">contact us</Link>.</p>
        </Container>
      </section>
    </>
  )
}
