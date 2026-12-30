import { pageMeta } from '@/lib/site-meta'
import { Section, NavyHero, BrandPill, PlayButton, PhoneFrame, AppQr } from '@/components/site/ui'

export const metadata = pageMeta({
  title: 'Download the apps',
  description: 'Get Gora Cabs to book rides, parcels, rentals and outstation trips, or Gora Captain to drive with Gora — on Google Play.',
  path: '/download',
})

export default function DownloadPage() {
  return (
    <>
      <NavyHero>
        <div className="py-14 sm:py-16">
          <BrandPill />
          <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
            Apps download
            <span className="block text-gora-orange">karein</span>
          </h1>
          <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">Two apps: one to ride, one to drive. Both are free on Google Play.</p>
        </div>
      </NavyHero>
      <Section>
        <div className="grid gap-6 lg:grid-cols-2">
          <div className="grid items-center gap-6 rounded-3xl bg-gora-soft p-8 xl:grid-cols-[1fr_10rem]">
            <div>
              <h2 className="font-display text-3xl font-bold text-gora-ink">Gora Cabs</h2>
              <p className="mt-2 text-gora-text">For riders: bike, auto and cab rides, parcels, rentals, outstation trips and a driver for your car.</p>
              <div className="mt-6 flex flex-wrap items-center gap-3"><PlayButton /><AppQr className="hidden sm:inline-flex" /></div>
            </div>
            <PhoneFrame src="/site/shot-rider-home.webp" alt="Gora Cabs home screen" className="mx-auto w-40" />
          </div>
          <div className="grid items-center gap-6 rounded-3xl bg-gora-orangeSoft p-8 xl:grid-cols-[1fr_10rem]">
            <div>
              <h2 className="font-display text-3xl font-bold text-gora-ink">Gora Captain</h2>
              <p className="mt-2 text-gora-text">For drivers with a bike, auto or car: get trip requests, navigate, collect and track your earnings.</p>
              <div className="mt-6 flex flex-wrap items-center gap-3"><PlayButton app="captain" /><AppQr app="captain" className="hidden sm:inline-flex" /></div>
            </div>
            <PhoneFrame src="/site/shot-captain-online.webp" alt="Gora Captain online screen" className="mx-auto w-40" />
          </div>
        </div>
      </Section>
    </>
  )
}
