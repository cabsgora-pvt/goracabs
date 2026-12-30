import { MapPin } from 'lucide-react'
import { activeCities } from '@/lib/site-data'
import { SERVICES } from '@/lib/site-content'
import { pageMeta } from '@/lib/site-meta'
import { Section, Heading, ButtonLink, PlayButton, NavyHero, BrandPill, ServiceTile } from '@/components/site/ui'

export const revalidate = 300

export const metadata = pageMeta({
  title: 'Cities',
  description: 'The cities where you can book Gora Cabs rides, parcels, rentals and outstation trips today.',
  path: '/cities',
})

export default async function CitiesPage() {
  const cities = await activeCities()
  return (
    <>
      <NavyHero art="/site/bg-fort.webp">
        <div className="py-14 sm:py-16">
          <BrandPill />
          <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
            Gora abhi
            <span className="block text-gora-orange">in shehron mein</span>
          </h1>
          <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">Open the app in any of these cities to see the services and vehicles available near you.</p>
        </div>
      </NavyHero>

      <Section>
        {cities.length > 0 ? (
          <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            {cities.map(c => (
              <div key={c} className="flex items-center gap-4 rounded-3xl bg-white p-6 ring-1 ring-gray-200 shadow-sm">
                <span className="flex h-12 w-12 items-center justify-center rounded-2xl bg-gora-soft text-gora-blue"><MapPin className="h-6 w-6" aria-hidden /></span>
                <div>
                  <h2 className="font-display text-xl font-bold text-gora-ink">{c}</h2>
                  <p className="text-sm text-gora-muted">Book in the Gora Cabs app</p>
                </div>
              </div>
            ))}
          </div>
        ) : (
          <p className="text-gora-muted">Open the Gora Cabs app to see if Gora is available where you are.</p>
        )}
        <p className="mt-6 text-sm text-gora-muted">Services and vehicles can differ from city to city; the app shows what is available at your pickup.</p>
        <div className="mt-8 flex flex-wrap gap-3">
          <PlayButton />
          <ButtonLink href="/contact" variant="outline">Want Gora in your city? Tell us</ButtonLink>
        </div>
      </Section>

      <section className="bg-gora-bg py-16 sm:py-20">
        <div className="mx-auto max-w-6xl px-5 sm:px-6 lg:px-8">
          <Heading title="What you can book" center />
          <div className="mx-auto mt-10 grid max-w-4xl grid-cols-4 gap-x-3 gap-y-6 sm:grid-cols-7 sm:gap-x-5">
            {SERVICES.map(s => <ServiceTile key={s.slug} href={`/${s.slug}`} icon={s.icon} label={s.label} />)}
          </div>
        </div>
      </section>
    </>
  )
}
