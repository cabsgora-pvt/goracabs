import type { MetadataRoute } from 'next'
import { SITE_URL } from '@/lib/site-data'

// The public website is indexable; the admin panel, zone panel, APIs and
// private ride-tracking links are not.
export default function robots(): MetadataRoute.Robots {
  return {
    rules: [{
      userAgent: '*',
      allow: '/',
      disallow: ['/api/', '/login', '/dashboard', '/zone-panel', '/zone-invoice', '/track/', '/_next/'],
    }],
    sitemap: `${SITE_URL}/sitemap.xml`,
    host: SITE_URL,
  }
}
