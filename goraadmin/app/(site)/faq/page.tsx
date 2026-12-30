import Link from 'next/link'
import { siteFaqs } from '@/lib/site-data'
import { pageMeta } from '@/lib/site-meta'
import { Section, Heading, NavyHero, BrandPill } from '@/components/site/ui'
import { FaqList, FaqJsonLd } from '@/components/site/faq-list'

export const revalidate = 300

export const metadata = pageMeta({
  title: 'FAQs',
  description: 'Answers about booking, fares, payment, the ride PIN, cancelling, safety, Captain Pass, withdrawals and documents on Gora Cabs and Gora Captain.',
  path: '/faq',
})

export default async function FaqPage() {
  const [rider, captain] = await Promise.all([siteFaqs('rider'), siteFaqs('driver')])
  return (
    <>
      <FaqJsonLd faqs={[...rider, ...captain]} />
      <NavyHero>
        <div className="py-14 sm:py-16">
          <BrandPill />
          <h1 className="mt-6 font-display text-4xl font-extrabold leading-[1.05] sm:text-6xl">
            Madad chahiye?
            <span className="block text-gora-orange">Yahan jawab hai</span>
          </h1>
          <p className="mt-5 max-w-xl text-lg leading-relaxed text-[#D6E0FF]">The same answers you find under Help in the apps.</p>
          <nav aria-label="FAQ sections" className="mt-8 flex flex-wrap gap-3">
            <a href="#riders" className="rounded-2xl bg-white px-4 py-2.5 text-sm font-semibold text-gora-ink hover:bg-gora-soft">For riders</a>
            <a href="#captains" className="rounded-2xl bg-white/10 px-4 py-2.5 text-sm font-semibold text-white ring-1 ring-white/25 hover:bg-white/20">For captains</a>
          </nav>
        </div>
      </NavyHero>

      <Section id="riders">
        <div className="grid gap-10 lg:grid-cols-[0.7fr_1.3fr]">
          <Heading eyebrow="Gora Cabs" title="For riders" />
          {rider.length ? <FaqList faqs={rider} /> : <p className="text-gora-muted">Open Help in the Gora Cabs app.</p>}
        </div>
      </Section>

      <section id="captains" className="bg-gora-bg py-16 sm:py-20">
        <div className="mx-auto grid max-w-6xl gap-10 px-5 sm:px-6 lg:grid-cols-[0.7fr_1.3fr] lg:px-8">
          <Heading eyebrow="Gora Captain" title="For captains" />
          {captain.length ? <FaqList faqs={captain} /> : <p className="text-gora-muted">Open Help in the Gora Captain app.</p>}
        </div>
      </section>

      <Section>
        <div className="rounded-3xl bg-gora-soft p-8">
          <h2 className="font-display text-2xl font-bold text-gora-ink">Still need help?</h2>
          <p className="mt-2 text-gora-text">
            The fastest way is <strong>Help &amp; Support</strong> inside the app — your ride details are attached automatically. You can also <Link href="/contact" className="font-semibold text-gora-blue">contact us</Link> or read about <Link href="/support" className="font-semibold text-gora-blue">grievances and your data</Link>.
          </p>
        </div>
      </Section>
    </>
  )
}
