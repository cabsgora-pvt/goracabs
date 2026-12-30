import Link from 'next/link'
import { notFound } from 'next/navigation'
import { MapPin, Users } from 'lucide-react'
import { activeCities, activeVehicles, STORE } from '@/lib/site-data'
import { SERVICES, type ServiceInfo } from '@/lib/site-content'
import { loadSiteFares, citySlug, type CityFares } from '@/lib/site-fares'
import { fareCheckCities } from '@/lib/site-fare-calc'
import { pageMeta } from '@/lib/site-meta'
import { Section, Container, Heading, PlayButton, NavyHero, BrandPill, ServiceCard, TextLink, AppQr } from '@/components/site/ui'
import { VehiclePhoto } from '@/components/site/vehicle-art'
import { FareCheck } from '@/components/site/fare-check'
import { FareTables } from '@/components/site/fare-tables'

export const revalidate = 300
// A city the admin opens later gets its page on first visit.
export const dynamicParams = true

export async function generateStaticParams() {
  const cities = await activeCities()
  return Array.from(new Set(cities.map(citySlug))).filter(Boolean).map(slug => ({ slug }))
}

async function cityName(slug: string): Promise<string | null> {
  const cities = await activeCities()
  return cities.find(c => citySlug(c) === slug) ?? null
}

export async function generateMetadata({ params }: { params: { slug: string } }) {
  const name = await cityName(params.slug)
  if (!name) return { title: 'City not found', robots: { index: false } }
  return pageMeta({
    title: `${name}: rides, parcels & fares`,
    description: `Book a ride, send a parcel and more with Gora Cabs in ${name}. See the fares for every vehicle and get the app.`,
    path: `/cities/${params.slug}`,
  })
}

/** Which service pages this city's rate card backs (taxi pages by vehicle kind). */
function servicesIn(f: CityFares | undefined): ServiceInfo[] {
  if (!f) return SERVICES
  return SERVICES.filter(s => {
    if (s.serviceKey === 'taxi') return f.taxi.some(r => !s.kinds || s.kinds.includes(r.kind))
    if (s.serviceKey === 'delivery') return f.delivery.length > 0
    if (s.serviceKey === 'rental') return f.rental.length > 0
    if (s.serviceKey === 'outstation') return f.outstation.length > 0
    return f.hire.length > 0
  })
}

export default async function CityPage({ params }: { params: { slug: string } }) {
  const name = await cityName(params.slug)
  if (!name) notFound()
  const [fares, vehicles] = await Promise.all([loadSiteFares(), activeVehicles()])
  const f = fares.cities.find(c => c.slug === params.slug)
  const check = fareCheckCities(f ? [f] : [])
  const services = servicesIn(f)
  // Vehicles with a fare in this city (any service), in the admin's order.
  const priced = new Set(f ? [...f.taxi, ...f.delivery, ...f.outstation, ...f.rental].map(r => r.name) : [])
  const fleet = f ? vehicles.filter(v => priced.has(v.name)) : vehicles

  return (
    <>
      <NavyHero art="/site/bg-fort.webp">
        <div className="grid items-center gap-10 py-12 sm:py-16 lg:grid-cols-[1fr_1fr] lg:gap-12">
          <div>
            <BrandPill />
            <p className="mt-6 inline-flex items-center gap-1.5 text-sm font-semibold uppercase tracking-wider text-orange-200"><MapPin className="h-4 w-4" aria-hidden />{name}</p>
            <h1 className="mt-2 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
              {name} mein
              <span className="block text-gora-orange">Gora ke saath chalo</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">
              {services.length > 0 && f
                ? `In ${name} you can book: ${services.map(s => s.title.toLowerCase()).join(', ')}.`
                : `Open the Gora Cabs app in ${name} to see the services near you.`}{' '}
              The app shows the fare before you book.
            </p>
            <div className="mt-8 flex flex-wrap items-center gap-3">
              <PlayButton light />
              <AppQr dark className="hidden lg:inline-flex" />
            </div>
          </div>
          {check.length > 0 && (
            <div className="relative mx-auto w-full max-w-lg lg:ml-auto">
              <div aria-hidden className="absolute -inset-4 rounded-[2.5rem] bg-gora-light/20 blur-2xl" />
              <FareCheck cities={check} parcelSizes={fares.parcelSizes} surge={fares.surge} storeUrl={STORE.rider} title={`Fare check · ${name}`} className="relative" />
            </div>
          )}
        </div>
      </NavyHero>

      {services.length > 0 && (
        <Section>
          <Heading eyebrow="Services" title={`${name} mein kya book karein`} />
          <div className="mt-8 grid grid-cols-2 gap-3 sm:grid-cols-3 sm:gap-4 lg:grid-cols-4">
            {services.map(s => <ServiceCard key={s.slug} href={`/${s.slug}`} label={s.title} photo={s.photo} badge={s.badge} sub={`${s.headline[0]} ${s.headline[1]}`} />)}
          </div>
        </Section>
      )}

      {fleet.length > 0 && (
        <section className="pb-16 sm:pb-20">
          <Container>
            <h2 className="font-display text-2xl font-bold text-gora-ink sm:text-3xl">Vehicles in {name}</h2>
            <div className="mt-6 grid grid-cols-2 gap-3 sm:grid-cols-3 sm:gap-4 lg:grid-cols-5">
              {fleet.map(v => (
                <div key={v.name} className="rounded-3xl bg-gradient-to-b from-gora-soft to-white p-4 ring-1 ring-gora-blue/10">
                  <div className="flex aspect-[1.45] items-end justify-center">
                    <VehiclePhoto kind={v.kind} alt={v.name} className={v.kind === 'bike' ? 'w-[70%]' : v.kind === 'auto' ? 'w-[62%]' : 'w-full'} />
                  </div>
                  <p className="mt-3 font-display text-lg font-bold text-gora-ink">{v.name}</p>
                  {v.seats > 0 && <p className="flex items-center gap-1.5 text-sm text-gora-muted"><Users className="h-4 w-4" aria-hidden />{v.seats} {v.seats === 1 ? 'seat' : 'seats'}</p>}
                </div>
              ))}
            </div>
          </Container>
        </section>
      )}

      {f && (
        <section className="bg-gora-bg py-16 sm:py-20">
          <Container>
            <Heading eyebrow="Fares" title={`${name} rate card`} sub="The rates the app charges here, straight from Gora's fare settings." />
            <div className="mt-10"><FareTables city={f} surge={fares.surge} /></div>
            <div className="mt-8"><TextLink href="/fares">Fares in every city</TextLink></div>
          </Container>
        </section>
      )}

      <Section>
        <div className="flex flex-col items-start justify-between gap-6 rounded-3xl bg-gora-navy p-8 text-white sm:flex-row sm:items-center">
          <div>
            <p className="font-display text-2xl font-bold">Drive in {name}?</p>
            <p className="mt-1 text-[#C9D6FF]">Join Gora Captain with your bike, auto or car and take trips when you want.</p>
          </div>
          <div className="flex flex-wrap gap-3">
            <PlayButton app="captain" light />
            <Link href="/captain" className="inline-flex items-center rounded-2xl px-5 py-3 text-sm font-semibold text-white ring-1 ring-inset ring-white/30 hover:bg-white/10">How to join</Link>
          </div>
        </div>
      </Section>
    </>
  )
}
