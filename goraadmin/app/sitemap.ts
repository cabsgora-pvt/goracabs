import type { MetadataRoute } from 'next'
import { SITE_URL, activeCities } from '@/lib/site-data'
import { SERVICES } from '@/lib/site-content'
import { citySlug } from '@/lib/site-fares'

// Rebuilt every 5 minutes so a city the admin opens shows up without a deploy.
export const revalidate = 300

export default async function sitemap(): Promise<MetadataRoute.Sitemap> {
  const page = (path: string, priority: number, changeFrequency: 'weekly' | 'monthly' | 'yearly' = 'monthly') =>
    ({ url: `${SITE_URL}${path}`, changeFrequency, priority })
  const cities = await activeCities()
  return [
    page('/', 1, 'weekly'),
    ...SERVICES.map(s => page(`/${s.slug}`, 0.9)),
    page('/fares', 0.9, 'weekly'),
    page('/captain', 0.9),
    page('/safety', 0.8),
    page('/cities', 0.8, 'weekly'),
    ...Array.from(new Set(cities.map(citySlug))).filter(Boolean).map(slug => page(`/cities/${slug}`, 0.8, 'weekly')),
    page('/faq', 0.7, 'weekly'),
    page('/about', 0.6),
    page('/contact', 0.6),
    page('/download', 0.6),
    page('/support', 0.4, 'yearly'),
    page('/privacy', 0.3, 'yearly'),
    page('/terms', 0.3, 'yearly'),
    page('/delete-account', 0.3, 'yearly'),
  ]
}
