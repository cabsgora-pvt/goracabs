import type { Metadata, Viewport } from 'next'
import { SiteFrame } from '@/components/site/frame'
import { SITE_URL } from '@/lib/site-data'

// The public website (goracabs.com) — the rider app's look. The admin panel
// keeps its own layout under app/(dashboard); both share only the root layout.
export const metadata: Metadata = {
  metadataBase: new URL(SITE_URL),
  title: { default: 'Gora Cabs — Bike, Auto & Cab rides, Parcel, Rentals, Outstation', template: '%s | Gora Cabs' },
  description: 'Book a bike, auto or cab, send a parcel, rent by the hour, go outstation or hire a driver for your car — with live tracking, a ride PIN and SOS on every trip.',
  applicationName: 'Gora Cabs',
  formatDetection: { telephone: false, address: false, email: false },
}

export const viewport: Viewport = { themeColor: '#020820' }

export default function SiteLayout({ children }: { children: React.ReactNode }) {
  return <SiteFrame>{children}</SiteFrame>
}
