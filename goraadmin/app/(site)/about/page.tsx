import { ShieldCheck, ReceiptIndianRupee, Languages, HeartHandshake, MapPin } from 'lucide-react'
import { activeCities, siteContact } from '@/lib/site-data'
import { pageMeta } from '@/lib/site-meta'
import { Section, Container, Heading, FeatureCard, NavyHero, BrandPill, PlayButton, ButtonLink } from '@/components/site/ui'

export const revalidate = 300

export const metadata = pageMeta({
  title: 'About us',
  description: 'Gora Cabs is a ride and delivery app for Indian cities: bike, auto and cab rides, parcels, rentals, outstation trips and drivers for your own car.',
  path: '/about',
})

export default async function AboutPage() {
  const [cities, company] = await Promise.all([activeCities(), siteContact()])
  return (
    <>
      <NavyHero art="/site/bg-fort.webp">
        <div className="py-14 sm:py-16">
          <BrandPill />
          <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
            Apne shehar ki
            <span className="block text-gora-orange">apni ride</span>
          </h1>
          <p className="mt-5 max-w-2xl text-lg leading-relaxed text-[#D6E0FF]">
            Gora Cabs is a ride and delivery app for Indian cities. One app books a bike, an auto or a cab, sends a parcel, rents a vehicle by the hour, plans an outstation trip or finds a driver for your own car.
          </p>
        </div>
      </NavyHero>

      <Section>
        <div className="grid items-center gap-12 lg:grid-cols-2">
          <div>
            <Heading eyebrow="Who we are" title="Riders aur captains, ek platform pe" />
            <div className="mt-6 space-y-4 text-lg leading-relaxed text-gora-muted">
              <p>Riders use the <strong className="text-gora-ink">Gora Cabs</strong> app to book. Captains — local drivers with their own bikes, autos and cars — use the <strong className="text-gora-ink">Gora Captain</strong> app to receive those trips, navigate and get paid.</p>
              <p>Our team checks every captain’s documents before they can take a ride, watches over safety alerts and answers support requests from both apps.</p>
            </div>
          </div>
          <div className="mx-auto">
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src="/site/logo-mark-color.webp" alt="The Gora logo: one road loop carrying a scooter, an auto, a car, a parcel and a driver" width={410} height={248} className="h-auto w-72 sm:w-96" loading="lazy" />
            <p className="mt-4 text-center text-sm font-semibold uppercase tracking-[0.3em] text-gora-muted">Safe · Fast · Reliable</p>
          </div>
        </div>
      </Section>

      <section className="bg-gora-bg py-16 sm:py-20">
        <Container>
          <Heading eyebrow="What we care about" title="Hamare usool" center />
          <div className="mt-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            <FeatureCard icon={<ShieldCheck className="h-5 w-5" aria-hidden />} title="Safety first" text="A PIN starts every ride, SOS is one tap away and captains are verified before they drive." />
            <FeatureCard icon={<ReceiptIndianRupee className="h-5 w-5" aria-hidden />} title="Clear fares" text="You see the fare before you book. Extras like tolls or parking show as their own lines." />
            <FeatureCard icon={<Languages className="h-5 w-5" aria-hidden />} title="Your language" text="Both apps work in English, Hindi, Gujarati, Marathi, Punjabi, Bengali and Rajasthani." />
            <FeatureCard icon={<HeartHandshake className="h-5 w-5" aria-hidden />} title="Fair to captains" text="Captains see what a trip pays before accepting, and pay no commission while their Captain Pass is active." />
          </div>
        </Container>
      </section>

      <Section>
        <div className="grid gap-6 lg:grid-cols-2">
          {cities.length > 0 && (
            <div className="rounded-3xl bg-gora-soft p-8">
              <h2 className="font-display text-2xl font-bold text-gora-ink">Where we are</h2>
              <div className="mt-4 flex flex-wrap gap-2">
                {cities.map(c => <span key={c} className="inline-flex items-center gap-1.5 rounded-full bg-white px-3.5 py-1.5 text-sm font-semibold text-gora-blue"><MapPin className="h-4 w-4" aria-hidden />{c}</span>)}
              </div>
            </div>
          )}
          {company && (
            <div className="rounded-3xl bg-white p-8 ring-1 ring-gray-200">
              <h2 className="font-display text-2xl font-bold text-gora-ink">Company</h2>
              <p className="mt-3 font-semibold text-gora-ink">{company.name}</p>
              <p className="text-gora-muted">{company.address}</p>
              <div className="mt-6 flex flex-wrap gap-3">
                <ButtonLink href="/contact" variant="outline">Contact us</ButtonLink>
                <PlayButton />
              </div>
            </div>
          )}
        </div>
      </Section>
    </>
  )
}
