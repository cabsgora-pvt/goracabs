import type { Metadata } from 'next'
import { SiteFrame } from '@/components/site/frame'
import { SERVICES } from '@/lib/site-content'
import { ButtonLink, Container, ServiceCard } from '@/components/site/ui'

export const metadata: Metadata = { title: 'Page not found | Gora Cabs', robots: { index: false } }

export default function NotFound() {
  return (
    <SiteFrame>
      <Container className="py-20 text-center">
        <p className="font-display text-7xl font-extrabold text-gora-blue">404</p>
        <h1 className="mt-2 font-display text-3xl font-bold text-gora-ink">Yeh raasta kahin nahi jaata</h1>
        <p className="mt-3 text-gora-muted">The page you opened does not exist or has moved.</p>
        <div className="mt-8 flex justify-center gap-3">
          <ButtonLink href="/">Go to home</ButtonLink>
          <ButtonLink href="/contact" variant="outline">Contact us</ButtonLink>
        </div>
        <div className="mx-auto mt-14 grid max-w-4xl grid-cols-2 gap-3 text-left sm:grid-cols-4 lg:grid-cols-7">
          {SERVICES.map(s => <ServiceCard key={s.slug} href={`/${s.slug}`} label={s.label} photo={s.photo} badge={s.badge} compact />)}
        </div>
      </Container>
    </SiteFrame>
  )
}
