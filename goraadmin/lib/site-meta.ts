import type { Metadata } from 'next'
import { SITE_URL } from './site-data'

/** Title, description, canonical URL and share card for one website page. */
export function pageMeta({ title, description, path }: { title?: string; description: string; path: string }): Metadata {
  const ogTitle = title ? `${title} | Gora Cabs` : 'Gora Cabs — rides, parcels, rentals & outstation'
  return {
    ...(title ? { title } : {}),
    description,
    alternates: { canonical: path },
    openGraph: {
      type: 'website',
      siteName: 'Gora Cabs',
      locale: 'en_IN',
      url: path,
      title: ogTitle,
      description,
      images: [{ url: `${SITE_URL}/site/og.jpg`, width: 1200, height: 630, alt: 'Gora Cabs — Bike, Auto ya Cab, ek tap mein book karo' }],
    },
    twitter: { card: 'summary_large_image', title: ogTitle, description, images: [`${SITE_URL}/site/og.jpg`] },
  }
}
