import { serviceBySlug } from '@/lib/site-content'
import { pageMeta } from '@/lib/site-meta'
import { ServicePage } from '@/components/site/service-page'

export const revalidate = 300

const s = serviceBySlug('hire-a-driver')
export const metadata = pageMeta({ title: s.title, description: s.metaDescription, path: '/hire-a-driver' })

export default function Page() {
  return <ServicePage slug="hire-a-driver" />
}
