import Link from 'next/link'
import { MapPin, Calculator, Route, Receipt, ShieldCheck } from 'lucide-react'
import { STORE } from '@/lib/site-data'
import { loadSiteFares } from '@/lib/site-fares'
import { fareCheckCities, FREE_KM } from '@/lib/site-fare-calc'
import { pageMeta } from '@/lib/site-meta'
import { Section, Container, Heading, PlayButton, NavyHero, BrandPill, FeatureCard } from '@/components/site/ui'
import { FareCheck } from '@/components/site/fare-check'
import { FareTables } from '@/components/site/fare-tables'

export const revalidate = 300

export const metadata = pageMeta({
  title: 'Fares',
  description: 'Gora Cabs fares in every city: bike, auto and cab rides, parcels, rentals, outstation and hire a driver. Check a fare for your distance.',
  path: '/fares',
})

export default async function FaresPage() {
  const fares = await loadSiteFares()
  const checkCities = fareCheckCities(fares.cities)

  return (
    <>
      <NavyHero art="/site/bg-taxi.webp">
        <div className="grid items-center gap-10 py-12 sm:py-16 lg:grid-cols-[1fr_1fr] lg:gap-12">
          <div>
            <BrandPill />
            <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
              Fare pehle,
              <span className="block text-gora-orange">ride baad mein</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">
              Every rate below comes straight from Gora&apos;s fare settings for that city — the same numbers the app uses. Slide the distance to see what your trip costs.
            </p>
            {fares.cities.length > 0 && (
              <div className="mt-8 flex flex-wrap items-center gap-2 text-sm text-[#C9D6FF]">
                <MapPin className="h-4 w-4" aria-hidden /> Rate cards:
                {fares.cities.map(c => (
                  <a key={c.slug} href={`#${c.slug}`} className="rounded-full bg-white/10 px-3 py-1 font-medium text-white ring-1 ring-white/15 transition hover:bg-white/20">{c.name}</a>
                ))}
              </div>
            )}
          </div>
          {checkCities.length > 0 && (
            <div className="relative mx-auto w-full max-w-lg lg:ml-auto">
              <div aria-hidden className="absolute -inset-4 rounded-[2.5rem] bg-gora-light/20 blur-2xl" />
              <FareCheck cities={checkCities} parcelSizes={fares.parcelSizes} surge={fares.surge} storeUrl={STORE.rider} className="relative" />
            </div>
          )}
        </div>
      </NavyHero>

      <Section>
        <Heading eyebrow="How fares work" title="Fare kaise banta hai" sub="No hidden lines: the app shows the full fare, and any extras, before you book." />
        <div className="mt-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
          <FeatureCard icon={<Calculator className="h-5 w-5" aria-hidden />} title="City rides & parcels"
            text={`Base fare (first ${FREE_KM} km included) + per km after that + per minute of trip time, with a minimum fare for short trips. City rides are booked at the fare you see.`} />
          <FeatureCard icon={<Route className="h-5 w-5" aria-hidden />} title="Outstation"
            text="By the road distance of your route. One-way trips can add a return charge; round trips can include km per day, driver allowance and night halt where set." />
          <FeatureCard icon={<Receipt className="h-5 w-5" aria-hidden />} title="Extras as separate lines"
            text="Tolls, airport/station parking and extra stops show as their own lines when they apply, so you know what each rupee is for." />
          <FeatureCard icon={<ShieldCheck className="h-5 w-5" aria-hidden />} title="An invoice every trip"
            text="Every completed trip has an invoice you can download or share as a PDF from Your trips." />
        </div>
        {fares.surge && (
          <p className="mt-6 rounded-2xl bg-gora-orangeSoft p-4 text-sm text-gora-text">Busy-time pricing can apply to city rides and parcels in some areas and hours. When it does, it is already inside the fare the app shows you.</p>
        )}
      </Section>

      {fares.cities.length > 0 ? (
        <section className="bg-gora-bg py-16 sm:py-20">
          <Container>
            <Heading eyebrow="Rate cards" title="Har shehar ka rate card" />
            <div className="mt-10 grid grid-cols-1 gap-14">
              {fares.cities.map(c => (
                <div key={c.slug} id={c.slug} className="scroll-mt-20">
                  <div className="mb-5 flex flex-wrap items-center justify-between gap-3">
                    <h2 className="flex items-center gap-2 font-display text-2xl font-bold text-gora-ink sm:text-3xl">
                      <MapPin className="h-6 w-6 text-gora-blue" aria-hidden />{c.name}
                    </h2>
                    <Link href={`/cities/${c.slug}`} className="text-sm font-semibold text-gora-blue hover:text-gora-cta">Gora in {c.name} →</Link>
                  </div>
                  <FareTables city={c} surge={fares.surge} />
                </div>
              ))}
            </div>
          </Container>
        </section>
      ) : (
        <Section><p className="text-gora-muted">Open the Gora Cabs app to see the fares at your pickup.</p></Section>
      )}

      <Section>
        <div className="flex flex-col items-start justify-between gap-6 rounded-3xl bg-gora-navy p-8 text-white sm:flex-row sm:items-center">
          <div>
            <p className="font-display text-2xl font-bold">Exact fare for your route</p>
            <p className="mt-1 text-[#C9D6FF]">Enter your pickup and drop in the app to see the fare before you book.</p>
          </div>
          <PlayButton light />
        </div>
      </Section>
    </>
  )
}
