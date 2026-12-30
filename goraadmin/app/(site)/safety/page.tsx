import { KeyRound, Siren, Share2, BadgeCheck, ScanFace, UserRound, Contact, PackageSearch, PhoneCall } from 'lucide-react'
import { SAFETY_FEATURES } from '@/lib/site-content'
import { pageMeta } from '@/lib/site-meta'
import { Section, Container, Heading, PhoneFrame, FeatureCard, NavyHero, BrandPill, PlayButton } from '@/components/site/ui'

export const metadata = pageMeta({
  title: 'Safety',
  description: 'Ride PIN, SOS with 112 and emergency contacts, live trip sharing, verified captains and face checks — the safety tools built into every Gora ride.',
  path: '/safety',
})

const ICONS = [KeyRound, Siren, Share2, BadgeCheck, ScanFace, UserRound, Contact, PackageSearch]

const TIPS = [
  'Match the vehicle number and the captain’s photo in the app before you get in.',
  'Share your ride PIN only once you are inside the right vehicle.',
  'Send your live trip link to someone you trust, especially at night.',
  'Keep your phone charged and your emergency contacts saved in the app.',
  'Pay and talk through the app; you never need to share an OTP from your bank.',
]

export default function SafetyPage() {
  return (
    <>
      <NavyHero art="/site/bg-ride.webp">
        <div className="grid items-center gap-10 py-14 sm:py-16 lg:grid-cols-[1.2fr_0.8fr]">
          <div>
            <BrandPill />
            <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
              Har ride pe
              <span className="block text-gora-orange">aapki suraksha</span>
            </h1>
            <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">
              Safety is built into every Gora trip: a PIN to start the ride, SOS one tap away, live sharing for your family and captains checked by our team.
            </p>
          </div>
          <div className="mx-auto w-full max-w-[16rem]">
            <PhoneFrame src="/site/shot-rider-pin.webp" alt="Ride screen with PIN, SOS, Share and Safety buttons" priority />
          </div>
        </div>
      </NavyHero>

      <Section>
        <Heading eyebrow="In the app" title="Safety features" center />
        <div className="mt-10 grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
          {SAFETY_FEATURES.map((f, i) => {
            const Icon = ICONS[i] || BadgeCheck
            return <FeatureCard key={f.title} icon={<Icon className="h-5 w-5" aria-hidden />} title={f.title} text={f.text} />
          })}
        </div>
      </Section>

      <section className="bg-gora-bg py-16 sm:py-20">
        <Container className="grid gap-8 lg:grid-cols-2">
          <div className="rounded-3xl bg-[#FDECEA] p-8 ring-1 ring-[#F5C2BC]">
            <PhoneCall className="h-8 w-8 text-[#C62828]" aria-hidden />
            <h2 className="mt-4 font-display text-2xl font-bold text-gora-ink">In an emergency</h2>
            <p className="mt-2 leading-relaxed text-gora-text">
              If you are in danger, call <a href="tel:112" className="font-bold text-[#C62828] underline">112</a> first. During a ride, tap <strong>SOS</strong> on the ride screen to call 112, share your live location with your emergency contacts and alert the Gora safety team.
            </p>
          </div>
          <div className="rounded-3xl bg-white p-8 ring-1 ring-gray-200">
            <h2 className="font-display text-2xl font-bold text-gora-ink">Tips for every ride</h2>
            <ul className="mt-4 space-y-3">
              {TIPS.map(t => <li key={t} className="flex gap-3 text-gora-text"><span className="mt-2 h-2 w-2 shrink-0 rounded-full bg-gora-orange" aria-hidden />{t}</li>)}
            </ul>
          </div>
        </Container>
      </section>

      <Section>
        <div className="flex flex-col items-start justify-between gap-6 rounded-3xl bg-gora-navy p-8 text-white sm:flex-row sm:items-center">
          <div>
            <h2 className="font-display text-2xl font-bold">Captains are covered too</h2>
            <p className="mt-2 max-w-2xl text-[#C9D6FF]">The Gora Captain app has its own SOS button, and Help Center lets captains ask others nearby for help on the road.</p>
          </div>
          <PlayButton light />
        </div>
      </Section>
    </>
  )
}
