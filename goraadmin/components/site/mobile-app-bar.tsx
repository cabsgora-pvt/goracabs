'use client'
// Phones only: after the visitor scrolls past the hero, a small bar offers the
// app (the header has no "Get the app" button on narrow screens). Closing it
// keeps it closed for the rest of the visit.
import { useEffect, useState } from 'react'
import { X } from 'lucide-react'

const KEY = 'gora-site-appbar'

export function MobileAppBar({ storeUrl }: { storeUrl: string }) {
  const [show, setShow] = useState(false)
  const [closed, setClosed] = useState(true)

  useEffect(() => {
    try { setClosed(sessionStorage.getItem(KEY) === 'closed') } catch { setClosed(false) }
    const onScroll = () => setShow(window.scrollY > 520)
    onScroll()
    window.addEventListener('scroll', onScroll, { passive: true })
    return () => window.removeEventListener('scroll', onScroll)
  }, [])

  if (closed) return null
  return (
    <div
      className={`fixed inset-x-3 bottom-3 z-40 transition duration-300 sm:hidden ${show ? 'translate-y-0 opacity-100' : 'pointer-events-none translate-y-6 opacity-0'}`}
      aria-hidden={!show}
    >
      <div className="flex items-center gap-3 rounded-2xl bg-gora-ink py-2.5 pl-3 pr-2 text-white shadow-2xl shadow-black/30 ring-1 ring-white/10">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src="/site/logo-mark-color.webp" alt="" width={66} height={40} className="h-7 w-auto" />
        <span className="min-w-0 flex-1 leading-tight">
          <span className="block text-sm font-semibold">Gora Cabs app</span>
          <span className="block text-xs text-gray-300">Fare dekho, ride book karo</span>
        </span>
        <a href={storeUrl} target="_blank" rel="noopener noreferrer" tabIndex={show ? 0 : -1}
          className="rounded-xl bg-gora-orange px-3.5 py-2 text-sm font-bold text-white focus:outline-none focus-visible:ring-2 focus-visible:ring-white">
          Get app
        </a>
        <button type="button" aria-label="Close" tabIndex={show ? 0 : -1}
          onClick={() => { setClosed(true); try { sessionStorage.setItem(KEY, 'closed') } catch { /* private mode */ } }}
          className="flex h-8 w-8 items-center justify-center rounded-lg text-gray-300 hover:bg-white/10 focus:outline-none focus-visible:ring-2 focus-visible:ring-white">
          <X className="h-4 w-4" aria-hidden />
        </button>
      </div>
    </div>
  )
}
