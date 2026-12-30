import {
  Power, Route, BadgePercent, Landmark, Home, Activity, LifeBuoy, PlayCircle, Languages, Car, FileCheck2,
} from 'lucide-react'
import { activeCities, activeVehicles, captainPass, requiredDocuments, siteFaqs, rupees } from '@/lib/site-data'
import { pageMeta } from '@/lib/site-meta'
import { Section, Container, Heading, PlayButton, PhoneFrame, FeatureCard, Steps, NavyHero } from '@/components/site/ui'
import { FaqList, FaqJsonLd } from '@/components/site/faq-list'

export const revalidate = 300

export const metadata = pageMeta({
  title: 'Drive with Gora Captain',
  description: 'Join Gora Captain with your bike, auto or car. Go online when you want, see your estimated earning before you accept, and pay 0% commission with Captain Pass.',
  path: '/captain',
})

const PERKS = [
  { icon: Power, title: 'Your hours', text: 'Tap GO when you want to drive and go offline when you are done.' },
  { icon: Route, title: 'Know before you accept', text: 'Every request shows the pickup, the drop and your estimated earning.' },
  { icon: BadgePercent, title: 'Captain Pass', text: 'Buy a pass from your wallet or online and pay 0% commission on rides for the days of the pass in your city.' },
  { icon: Landmark, title: 'Withdraw to bank or UPI', text: 'Tap Withdraw in your wallet and choose your bank account or UPI. The money is sent after Gora approves the request.' },
  { icon: Home, title: 'Go Home', text: 'Heading home? Turn on Go Home for taxi and parcel rides towards your destination, a set number of times a day.' },
  { icon: Activity, title: 'Ride check & peak areas', text: 'Ride check tests your internet, location, documents, wallet and zone. Busy areas show as Peak areas on the map.' },
  { icon: LifeBuoy, title: 'Help on the road', text: 'Stuck? Ask through Help Center and captains near you get your request.' },
  { icon: PlayCircle, title: 'Training videos', text: 'Learn the app at your own pace from Account → Safety & help → Training videos.' },
  { icon: Languages, title: 'Your language', text: 'Use the app in English, हिंदी, ગુજરાતી, मराठी, ਪੰਜਾਬੀ, বাংলা or राजस्थानी.' },
]

export default async function CaptainPage() {
  const [pass, docs, vehicles, cities, faqs] = await Promise.all([
    captainPass(), requiredDocuments(), activeVehicles(), activeCities(), siteFaqs('driver'),
  ])
  const kinds = Array.from(new Set(vehicles.map(v => v.name)))

  return (
    <>
      <FaqJsonLd faqs={faqs} />
      <NavyHero art="/site/bg-taxi.webp">
        <div className="grid items-center gap-12 py-14 sm:py-16 lg:grid-cols-[1.15fr_0.85fr]">
          <div>
            <span className="inline-flex rounded-2xl bg-white/95 px-4 py-2">
              {/* eslint-disable-next-line @next/next/no-img-element */}
              <img src="/site/captain-logo.webp" alt="Gora Captain" width={700} height={399} className="h-12 w-auto" />
            </span>
            <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
              Gora Captain banke,
              <span className="block text-gora-orange">apne time pe chalao</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">
              Drive your bike, auto or car with Gora. Pick your hours, see what a trip pays before you accept, and keep your fare with Captain Pass.
            </p>
            <div className="mt-8 flex flex-wrap gap-3"><PlayButton app="captain" light /></div>
            {cities.length > 0 && <p className="mt-6 text-sm text-[#C9D6FF]">Captains are joining in {cities.join(', ')}.</p>}
          </div>
          <div className="relative mx-auto w-full max-w-[19rem] sm:max-w-sm lg:ml-auto lg:max-w-[24rem]">
            <PhoneFrame src="/site/shot-captain-online.webp" alt="Gora Captain online and finding rides near you" className="relative z-10 w-[78%]" priority />
            <PhoneFrame src="/site/shot-captain-earnings.webp" alt="Gora Captain earnings for the day with a weekly chart" className="absolute -right-2 top-16 hidden w-[62%] rotate-3 sm:block" />
          </div>
        </div>
      </NavyHero>

      <Section>
        <Heading eyebrow="Why Gora Captain" title="Captains ke liye bana app" />
        <div className="mt-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
          {PERKS.map(p => <FeatureCard key={p.title} icon={<p.icon className="h-5 w-5" aria-hidden />} title={p.title} text={p.text} />)}
        </div>
      </Section>

      {pass.plans.length > 0 && (
        <section className="bg-gora-orangeSoft/70 py-16 sm:py-20">
          <Container>
            <Heading eyebrow="Captain Pass" title="0% commission, pass ke din tak" sub="While your pass is active, Gora takes no commission on your rides in your city. A new pass starts when the current one ends, so you never lose days." />
            <div className="mt-10 grid gap-4 sm:grid-cols-3">
              {pass.plans.map(p => (
                <div key={`${p.days}-${p.price}`} className="rounded-3xl bg-white p-6 text-center ring-1 ring-orange-200">
                  <p className="font-display text-lg font-bold text-gora-muted">{p.label}</p>
                  <p className="mt-2 font-display text-4xl font-extrabold text-gora-ink">{rupees(p.price)}</p>
                  {pass.gstPercent > 0 && <p className="mt-1 text-sm text-gora-muted">+ {pass.gstPercent}% GST</p>}
                </div>
              ))}
            </div>
            <p className="mt-6 text-sm text-gora-muted">
              Without a pass, Gora’s commission applies to each ride. On cash rides the rider pays you the full fare, so the commission is taken from your wallet — keep enough balance to keep getting rides. Prices are set by Gora and shown in the app before you buy.
            </p>
          </Container>
        </section>
      )}

      <Section>
        <div className="grid gap-10 lg:grid-cols-2">
          <div>
            <Heading eyebrow="How to join" title="Shuru kaise karein" />
            <div className="mt-8">
              <Steps steps={[
                'Install Gora Captain from Google Play.',
                'Sign in with your mobile number and the OTP.',
                'Add your details and vehicle, and upload your documents.',
                'Gora’s team checks your documents.',
                'Once approved, tap GO and start getting rides.',
              ]} />
            </div>
            <div className="mt-8"><PlayButton app="captain" /></div>
          </div>
          <div className="space-y-4">
            {kinds.length > 0 && (
              <div className="rounded-3xl bg-gora-soft p-6">
                <p className="flex items-center gap-2 font-display text-lg font-bold text-gora-ink"><Car className="h-5 w-5 text-gora-blue" aria-hidden />Vehicles on Gora</p>
                <div className="mt-3 flex flex-wrap gap-2">{kinds.map(k => <span key={k} className="rounded-full bg-white px-3 py-1 text-sm font-semibold text-gora-ink">{k}</span>)}</div>
              </div>
            )}
            {docs.length > 0 && (
              <div className="rounded-3xl bg-white p-6 ring-1 ring-gray-200">
                <p className="flex items-center gap-2 font-display text-lg font-bold text-gora-ink"><FileCheck2 className="h-5 w-5 text-gora-blue" aria-hidden />Documents you need</p>
                <ul className="mt-3 grid gap-2 sm:grid-cols-2">
                  {docs.map(d => <li key={d} className="rounded-2xl bg-gora-bg px-3 py-2 text-sm font-medium text-gora-text">{d}</li>)}
                </ul>
                <p className="mt-3 text-sm text-gora-muted">Keep them valid: with an expired document you cannot go online until you upload the renewed one.</p>
              </div>
            )}
            <div className="rounded-3xl bg-white p-6 ring-1 ring-gray-200">
              <p className="font-display text-lg font-bold text-gora-ink">More than one vehicle?</p>
              <p className="mt-1 text-sm text-gora-muted">Add it in My vehicles — the same kind you already drive (car with car, bike with bike, auto with auto). Gora checks its documents before you can use it.</p>
            </div>
          </div>
        </div>
      </Section>

      {faqs.length > 0 && (
        <section className="bg-gora-bg py-16 sm:py-20">
          <Container className="grid gap-10 lg:grid-cols-[0.8fr_1.2fr]">
            <Heading eyebrow="Captain FAQs" title="Captains ke sawaal" sub="The same answers as in the Gora Captain help screen." />
            <FaqList faqs={faqs} />
          </Container>
        </section>
      )}
    </>
  )
}
