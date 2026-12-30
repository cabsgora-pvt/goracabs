// Realistic vehicle photos for the public website (the same renders the rider
// app shows, from Vehicles → Types). No 'use client' and no server-only
// imports, so both server pages and client widgets can use these.
import { Clock, Route, Package } from 'lucide-react'
import { VEHICLE_SIZE, vehicleImage, type VehicleKind } from '@/lib/site-vehicles'
import type { ServiceBadge } from '@/lib/site-content'

/** One vehicle photo with a soft ground shadow under the wheels. */
export function VehiclePhoto({ kind, className = '', shadow = true, priority = false, alt = '' }: {
  kind: VehicleKind; className?: string; shadow?: boolean; priority?: boolean; alt?: string
}) {
  const [w, h] = VEHICLE_SIZE[kind]
  return (
    // `relative` would beat a caller's `absolute` (Tailwind orders it later), so add it only when not placed absolutely.
    <span className={`${/\babsolute\b/.test(className) ? '' : 'relative '}block ${className}`}>
      {shadow && <span aria-hidden className="absolute inset-x-[8%] bottom-[1%] h-[12%] rounded-[50%] bg-gora-navy/30 blur-[6px]" />}
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src={vehicleImage(kind)} alt={alt} width={w} height={h}
        className="relative block h-auto w-full" loading={priority ? 'eager' : 'lazy'} decoding="async" />
    </span>
  )
}

/** A steering wheel (lucide has none) — the "hire a driver" badge. */
export function SteeringWheel({ className = '' }: { className?: string }) {
  return (
    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" className={className} aria-hidden>
      <circle cx="12" cy="12" r="9" />
      <circle cx="12" cy="12" r="2.2" />
      <path d="M3.5 10.5c3-1 5.5-1.2 8.5-1.2s5.5.2 8.5 1.2M10.2 13.6 7 20M13.8 13.6 17 20" />
    </svg>
  )
}

export function BadgeIcon({ badge, className = 'h-4 w-4' }: { badge: ServiceBadge; className?: string }) {
  if (badge === 'clock') return <Clock className={className} aria-hidden />
  if (badge === 'route') return <Route className={className} aria-hidden />
  if (badge === 'package') return <Package className={className} aria-hidden />
  return <SteeringWheel className={className} />
}

/**
 * A service's picture: its lead vehicle in front, up to two more behind it,
 * and an orange corner badge when the service shares a vehicle with another.
 */
export function ServicePhoto({ photo, badge, size = 'md', priority = false }: {
  photo: VehicleKind[]; badge?: ServiceBadge; size?: 'sm' | 'md' | 'lg'; priority?: boolean
}) {
  const [lead, ...rest] = photo
  const badgeCls = size === 'sm'
    ? 'right-0 top-0 h-5 w-5 [&_svg]:h-3 [&_svg]:w-3'
    : size === 'lg' ? 'right-[4%] top-[2%] h-12 w-12 [&_svg]:h-6 [&_svg]:w-6' : 'right-[3%] top-[3%] h-9 w-9 [&_svg]:h-[18px] [&_svg]:w-[18px]'
  return (
    <span className="relative flex h-full w-full items-end justify-center">
      {size !== 'sm' && rest[0] && (
        <VehiclePhoto kind={rest[0]} shadow={false} priority={priority}
          className={`absolute left-0 opacity-95 saturate-[.9] ${rest.length > 1 ? 'bottom-[20%] w-[48%]' : 'bottom-[12%] w-[50%]'}`} />
      )}
      {size !== 'sm' && rest[1] && (
        <VehiclePhoto kind={rest[1]} shadow={false} priority={priority} className="absolute bottom-[20%] right-0 w-[50%] opacity-95 saturate-[.9]" />
      )}
      <VehiclePhoto kind={lead} shadow={size !== 'sm'} priority={priority}
        className={`${size === 'sm' ? 'w-full'
          : rest.length > 1 ? 'w-[70%]'
          : rest.length === 1 ? (lead === 'bike' || lead === 'auto' ? 'ml-[30%] w-[58%]' : 'ml-[24%] w-[70%]')
          : lead === 'bike' || lead === 'auto' ? 'w-[64%]' : 'w-[82%]'}`} />
      {badge && (
        <span className={`absolute flex items-center justify-center rounded-full bg-gora-orange text-white shadow-md ring-2 ring-white ${badgeCls}`}>
          <BadgeIcon badge={badge} />
        </span>
      )}
    </span>
  )
}
