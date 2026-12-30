import Link from 'next/link'
import { MapPin, CheckCircle2, AlertTriangle } from 'lucide-react'
import { SERVICES, type ServiceSlug, serviceBySlug } from '@/lib/site-content'
import { activeCities, activeVehicles } from '@/lib/site-data'
import { Container, Section, Heading, PlayButton, Steps, NavyHero, BrandPill, ServiceTile } from './ui'

const ART: Partial<Record<ServiceSlug, string>> = {
  'bike-taxi': '/site/bg-ride.webp', 'auto-rickshaw': '/site/bg-lane.webp', cab: '/site/bg-taxi.webp',
  rental: '/site/bg-taxi.webp', outstation: '/site/bg-fort.webp', 'parcel-delivery': '/site/bg-lane.webp', 'hire-a-driver': '/site/bg-taxi.webp',
}

export async function ServicePage({ slug }: { slug: ServiceSlug }) {
  const s = serviceBySlug(slug)
  const [cities, all] = await Promise.all([activeCities(), activeVehicles()])
  // Vehicles that offer this service; the city-ride pages split taxi by kind.
  const vehicles = slug === 'hire-a-driver' ? [] : all.filter(v =>
    v.services.includes(s.serviceKey) && (!s.vehicleArt || s.vehicleArt.test(v.image)))
  const others = SERVICES.filter(x => x.slug !== slug)

  return (
    <>
      <NavyHero art={ART[slug]}>
        <div className="grid items-center gap-10 py-14 sm:py-16 lg:grid-cols-[1.2fr_0.8fr]">
          <div>
            <BrandPill />
            <p className="mt-6 text-sm font-semibold uppercase tracking-wider text-orange-200">{s.title}</p>
            <h1 className="mt-2 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
              {s.headline[0]}
              <span className="block text-gora-orange">{s.headline[1]}</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">{s.intro}</p>
            <div className="mt-8 flex flex-wrap items-center gap-3"><PlayButton light /></div>
            {cities.length > 0 && (
              <p className="mt-6 flex flex-wrap items-center gap-2 text-sm text-[#C9D6FF]">
                <MapPin className="h-4 w-4" aria-hidden /> Available in the Gora Cabs app in {cities.join(', ')}
              </p>
            )}
          </div>
          <div className="mx-auto flex aspect-[1.2] w-full max-w-sm items-center justify-center rounded-[2rem] bg-white/95 shadow-2xl shadow-black/30">
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src={s.icon} alt="" width={320} height={242} className="w-[80%] h-auto" />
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
            <h2 className="font-display text-2xl font-bold text-gora-ink">Vehicles for {s.label.toLowerCase()}</h2>
            <div className="mt-6 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
              {vehicles.map(v => (
                <div key={v.name} className="flex items-center gap-4 rounded-3xl bg-gora-soft/70 p-4">
                  {/* eslint-disable-next-line @next/next/no-img-element */}
                  <img src={v.image} alt="" width={480} height={300} className="h-20 w-auto" loading="lazy" />
                  <div>
                    <p className="font-display text-lg font-bold text-gora-ink">{v.name}</p>
                    {v.seats > 0 && <p className="text-sm text-gora-muted">{v.seats} {v.seats === 1 ? 'seat' : 'seats'}</p>}
                  </div>
                </div>
              ))}
            </div>
          </Container>
        </section>
      )}

      <section className="bg-gora-bg py-16 sm:py-20">
        <Container className="grid gap-10 lg:grid-cols-2">
          <div>
            <Heading eyebrow="How to book" title="Kaise book karein" />
            <div className="mt-8"><Steps steps={s.steps} /></div>
          </div>
          <div className="flex flex-col justify-center rounded-3xl bg-gora-navy p-8 text-white">
            <p className="font-display text-2xl font-bold">Get the Gora Cabs app</p>
            <p className="mt-2 text-[#C9D6FF]">{s.title} and every other Gora service live in one app.</p>
            <div className="mt-6"><PlayButton light /></div>
          </div>
        </Container>
      </section>

      <Section>
        <h2 className="font-display text-2xl font-bold text-gora-ink">More from Gora</h2>
        <div className="mt-6 grid grid-cols-3 gap-4 sm:grid-cols-6">
          {others.map(o => <ServiceTile key={o.slug} href={`/${o.slug}`} icon={o.icon} label={o.label} />)}
        </div>
        <p className="mt-8 text-sm text-gora-muted">Questions? See the <Link href="/faq" className="font-semibold text-gora-blue">FAQs</Link> or <Link href="/contact" className="font-semibold text-gora-blue">contact us</Link>.</p>
      </Section>
    </>
  )
}
