'use client'
import { useEffect, useState } from 'react'
import Link from 'next/link'
import { usePathname } from 'next/navigation'
import { Menu, X } from 'lucide-react'
import type { VehicleKind } from '@/lib/site-vehicles'
import type { ServiceBadge } from '@/lib/site-content'
import { ServicePhoto } from './vehicle-art'

type Item = { href: string; label: string }
type ServiceItem = Item & { kind: VehicleKind; badge?: ServiceBadge }

export function MobileMenu({ services, nav, storeUrl }: { services: ServiceItem[]; nav: Item[]; storeUrl: string }) {
  const [open, setOpen] = useState(false)
  const pathname = usePathname()

  // Close on navigation and on Escape; lock page scroll while open.
  useEffect(() => { setOpen(false) }, [pathname])
  useEffect(() => {
    if (!open) return
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('keydown', onKey)
    const prev = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => { document.removeEventListener('keydown', onKey); document.body.style.overflow = prev }
  }, [open])

  return (
    <div className="lg:hidden">
      <button
        type="button"
        onClick={() => setOpen(o => !o)}
        aria-expanded={open}
        aria-controls="site-mobile-menu"
        aria-label={open ? 'Close menu' : 'Open menu'}
        className="flex h-10 w-10 items-center justify-center rounded-xl text-gora-ink hover:bg-gora-soft focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange"
      >
        {open ? <X className="h-6 w-6" aria-hidden /> : <Menu className="h-6 w-6" aria-hidden />}
      </button>
      {open && (
        <div id="site-mobile-menu" className="fixed inset-x-0 bottom-0 top-16 z-50 overflow-y-auto bg-white px-5 pb-10 pt-4">
          <p className="text-xs font-semibold uppercase tracking-wider text-gora-muted">Services</p>
          <ul className="mt-3 grid grid-cols-4 gap-3">
            {services.map(s => (
              <li key={s.href}>
                <Link href={s.href} className="flex flex-col items-center gap-1.5 text-center">
                  <span className="flex aspect-[1.2] w-full items-end justify-center rounded-2xl bg-gora-soft px-2 pb-2 pt-1.5">
                    <ServicePhoto photo={[s.kind]} badge={s.badge} size="sm" />
                  </span>
                  <span className="font-display text-[13px] font-bold leading-tight text-gora-ink">{s.label}</span>
                </Link>
              </li>
            ))}
          </ul>
          <ul className="mt-6 divide-y divide-gray-100 border-y border-gray-100">
            {nav.map(n => (
              <li key={n.href}>
                <Link href={n.href} className="block py-3.5 font-display text-lg font-bold text-gora-ink">{n.label}</Link>
              </li>
            ))}
            <li><Link href="/about" className="block py-3.5 font-display text-lg font-bold text-gora-ink">About us</Link></li>
            <li><Link href="/contact" className="block py-3.5 font-display text-lg font-bold text-gora-ink">Contact</Link></li>
          </ul>
          <a href={storeUrl} target="_blank" rel="noopener noreferrer" className="mt-6 flex w-full items-center justify-center rounded-2xl bg-gora-ink px-5 py-3.5 font-semibold text-white">
            Get the Gora Cabs app
          </a>
        </div>
      )}
    </div>
  )
}
