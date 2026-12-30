import { serviceBySlug } from '@/lib/site-content'
import { pageMeta } from '@/lib/site-meta'
import { ServicePage } from '@/components/site/service-page'

export const revalidate = 300

const s = serviceBySlug('bike-taxi')
export const metadata = pageMeta({ title: s.title, description: s.metaDescription, path: '/bike-taxi' })

export default function Page() {
  return <ServicePage slug="bike-taxi" />
}
