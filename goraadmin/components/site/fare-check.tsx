'use client'
// The website's fare check: pick a city, a service and a distance and see what
// each vehicle costs — worked out with the app's own formula (lib/site-fare-calc)
// from the admin's rates for that city. No map search: the distance is a
// slider, so no address leaves the visitor's browser.
import { useMemo, useState } from 'react'
import { MapPin, Info, Users } from 'lucide-react'
import {
  cityFare, outstationOneWayFare, carriesKg, inr, fareTabsOf, FREE_KM,
  type FareCheckCity, type ParcelSize, type FareTab,
} from '@/lib/site-fare-calc'
import { VehiclePhoto } from './vehicle-art'

type Tab = FareTab
const TAB_LABEL: Record<Tab, string> = { ride: 'City ride', parcel: 'Parcel', outstation: 'Outstation' }

const RIDE = { min: 1, max: 40, step: 0.5, start: 5, presets: [2, 5, 10, 20] }
const OUT = { min: 30, max: 800, step: 10, start: 200, presets: [100, 200, 350, 500] }

const rate = (n: number) => inr(n)

export function FareCheck({ cities, parcelSizes, surge, storeUrl, initialCity, title = 'Check your fare', className = '' }: {
  cities: FareCheckCity[]
  parcelSizes: ParcelSize[]
  surge: boolean
  storeUrl: string
  initialCity?: string
  title?: string
  className?: string
}) {
  // Open on the asked city, else the first one with city rides (the most used fares).
  const [slug, setSlug] = useState(() =>
    (cities.find(c => c.slug === initialCity) ?? cities.find(c => c.taxi.length > 0) ?? cities[0])?.slug ?? '')
  const city = cities.find(c => c.slug === slug) ?? cities[0]
  const tabs = fareTabsOf(city)
  const [tabPick, setTab] = useState<Tab>('ride')
  const tab: Tab = tabs.includes(tabPick) ? tabPick : tabs[0] ?? 'ride'
  const [km, setKm] = useState(RIDE.start)
  const [outKm, setOutKm] = useState(OUT.start)
  const [sizeIdx, setSizeIdx] = useState(0)
  const size = parcelSizes[Math.min(sizeIdx, Math.max(0, parcelSizes.length - 1))]
  const kg = tab === 'parcel' && size ? size.maxKg : 0

  const rows = useMemo(() => {
    if (!city) return []
    if (tab === 'outstation') {
      return city.outstation.map(o => {
        const fare = outstationOneWayFare(o, outKm)
        return {
          key: o.name, name: o.name, kind: o.kind, seats: o.seats, fare, fits: true,
          detail: fare == null ? 'Fare shown in the app' : `${rate(o.baseFare)} base · ${rate(o.perKm)}/km`,
        }
      })
    }
    const list = tab === 'parcel' ? city.delivery : city.taxi
    return list.map(r => {
      const fits = tab !== 'parcel' || carriesKg(r, kg)
      const bits = [`${rate(r.baseFare)} base`, `${rate(r.perKm)}/km`]
      if (r.perMin > 0) bits.push(`${rate(r.perMin)}/min`)
      if (tab === 'parcel' && r.perKg > 0) bits.push(`${rate(r.perKg)}/kg`)
      return {
        key: r.name, name: r.name, kind: r.kind, seats: r.seats, fits,
        fare: fits ? cityFare(r, km, kg) : null,
        detail: fits ? bits.join(' · ') : `Carries up to ${r.maxKg} kg`,
      }
    })
  }, [city, tab, km, outKm, kg])

  if (!city || tabs.length === 0) return null

  const isOut = tab === 'outstation'
  const cfg = isOut ? OUT : RIDE
  const value = isOut ? outKm : km
  const setValue = isOut ? setOutKm : setKm
  const fill = `${((value - cfg.min) / (cfg.max - cfg.min)) * 100}%`

  return (
    <div
      className={`rounded-[1.75rem] bg-white p-5 text-gora-text shadow-2xl shadow-gora-navy/25 ring-1 ring-black/5 sm:p-6 ${className}`}
      data-fare-check="" data-fare-city={city.slug} data-fare-service={tab} data-fare-km={value} data-fare-kg={kg}
    >
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 className="font-display text-xl font-bold text-gora-ink sm:text-2xl">{title}</h2>
        {cities.length > 1 ? (
          <label className="relative inline-flex items-center">
            <span className="sr-only">City</span>
            <MapPin className="pointer-events-none absolute left-3 h-4 w-4 text-gora-blue" aria-hidden />
            <select
              value={city.slug}
              onChange={e => setSlug(e.target.value)}
              className="appearance-none rounded-full bg-gora-soft py-2 pl-9 pr-9 text-sm font-semibold text-gora-blue outline-none ring-1 ring-gora-blue/15 focus-visible:ring-2 focus-visible:ring-gora-orange"
            >
              {cities.map(c => <option key={c.slug} value={c.slug}>{c.name}</option>)}
            </select>
            <svg viewBox="0 0 20 20" className="pointer-events-none absolute right-3 h-4 w-4 text-gora-blue" aria-hidden><path d="M5 8l5 5 5-5" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
          </label>
        ) : (
          <span className="inline-flex items-center gap-1.5 rounded-full bg-gora-soft px-3 py-2 text-sm font-semibold text-gora-blue"><MapPin className="h-4 w-4" aria-hidden />{city.name}</span>
        )}
      </div>

      {tabs.length > 1 && (
        <div role="tablist" aria-label="Service" className="mt-4 grid rounded-2xl bg-gora-bg p-1 ring-1 ring-gray-200/80" style={{ gridTemplateColumns: `repeat(${tabs.length}, minmax(0, 1fr))` }}>
          {tabs.map(t => (
            <button
              key={t} type="button" role="tab" aria-selected={tab === t}
              onClick={() => setTab(t)}
              className={`rounded-xl px-2 py-2 text-sm font-semibold transition focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange ${
                tab === t ? 'bg-gora-ink text-white shadow' : 'text-gora-muted hover:text-gora-ink'}`}
            >
              {TAB_LABEL[t]}
            </button>
          ))}
        </div>
      )}

      <div className="mt-5">
        <div className="flex items-baseline justify-between gap-3">
          <label htmlFor={`fare-km-${city.slug}`} className="text-sm font-semibold text-gora-ink">
            {isOut ? 'Road distance, one way' : 'Distance, pickup to drop'}
          </label>
          <span className="font-display text-2xl font-bold text-gora-blue" aria-live="polite">{value} km</span>
        </div>
        <input
          id={`fare-km-${city.slug}`} type="range" min={cfg.min} max={cfg.max} step={cfg.step} value={value}
          onChange={e => setValue(Number(e.target.value))}
          className="gora-range mt-3 w-full" style={{ ['--fill' as any]: fill }}
        />
        <div className="mt-3 flex flex-wrap gap-2">
          {cfg.presets.map(p => (
            <button
              key={p} type="button" onClick={() => setValue(p)} aria-pressed={value === p}
              className={`rounded-full px-3 py-1 text-xs font-semibold ring-1 transition focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange ${
                value === p ? 'bg-gora-blue text-white ring-gora-blue' : 'bg-white text-gora-text ring-gray-200 hover:ring-gora-blue/40'}`}
            >
              {p} km
            </button>
          ))}
        </div>
      </div>

      {tab === 'parcel' && parcelSizes.length > 0 && (
        <div className="mt-4">
          <p className="text-sm font-semibold text-gora-ink">Parcel size</p>
          <div className="mt-2 grid gap-2" style={{ gridTemplateColumns: `repeat(${Math.min(parcelSizes.length, 3)}, minmax(0, 1fr))` }}>
            {parcelSizes.map((p, i) => (
              <button
                key={p.label} type="button" onClick={() => setSizeIdx(i)} aria-pressed={size === p}
                className={`rounded-2xl px-3 py-2 text-left ring-1 transition focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange ${
                  size === p ? 'bg-gora-soft ring-gora-blue' : 'bg-white ring-gray-200 hover:ring-gora-blue/40'}`}
              >
                <span className="block text-sm font-bold text-gora-ink">{p.label}</span>
                <span className="block text-xs text-gora-muted">up to {p.maxKg} kg</span>
              </button>
            ))}
          </div>
        </div>
      )}

      <ul className="mt-5 divide-y divide-gray-100 rounded-2xl ring-1 ring-gray-200/80">
        {rows.map(r => (
          <li key={r.key} className={`flex items-center gap-3 px-3 py-3 sm:px-4 ${r.fits ? '' : 'opacity-50'}`}
            data-vehicle={r.name} data-fare={r.fare ?? ''}>
            <span className="flex h-12 w-16 shrink-0 items-end justify-center sm:w-20">
              <VehiclePhoto kind={r.kind} shadow={false} className={r.kind === 'bike' || r.kind === 'auto' ? 'w-[78%]' : 'w-full'} />
            </span>
            <span className="min-w-0 flex-1">
              <span className="flex items-center gap-2">
                <span className="truncate font-display text-base font-bold text-gora-ink">{r.name}</span>
                {r.seats > 0 && <span className="inline-flex shrink-0 items-center gap-0.5 text-xs text-gora-muted"><Users className="h-3.5 w-3.5" aria-hidden />{r.seats}</span>}
              </span>
              <span className="block truncate text-xs text-gora-muted">{r.detail}</span>
            </span>
            <span className={`shrink-0 text-right font-display font-bold ${r.fare == null ? 'text-sm text-gora-muted' : 'text-xl text-gora-ink'}`}>
              {r.fare == null ? (r.fits ? 'In app' : '—') : inr(r.fare)}
            </span>
          </li>
        ))}
      </ul>

      <details className="group mt-4 text-xs leading-relaxed text-gora-muted">
        <summary className="flex cursor-pointer list-none items-start gap-2 [&::-webkit-details-marker]:hidden">
          <Info className="mt-0.5 h-4 w-4 shrink-0 text-gora-blue" aria-hidden />
          <span>
            Estimate from {city.name}&apos;s rates. The app shows your exact fare before you book.{' '}
            <span className="font-semibold text-gora-blue group-open:hidden">How is it worked out?</span>
          </span>
        </summary>
        <p className="mt-2 pl-6">
          {isOut
            ? <>One-way trip by road distance, with the return charge, driver allowance and GST where {city.name} sets them. The app measures the road distance of your exact route. </>
            : <>Base fare (first {FREE_KM} km included) + per km after that + per minute of trip time, which the app counts as 3 min per km of straight-line distance between pickup and drop; then the minimum fare. </>}
          Tolls set for the route are included; airport/station parking and extra stops are added in the app when they apply.
          {surge && !isOut ? ' Busy-time pricing can apply.' : ''}
        </p>
      </details>

      <a
        href={storeUrl} target="_blank" rel="noopener noreferrer"
        className="mt-4 flex w-full items-center justify-center gap-2 rounded-2xl bg-gora-ink px-5 py-3.5 text-sm font-semibold text-white transition hover:bg-black focus:outline-none focus-visible:ring-2 focus-visible:ring-gora-orange focus-visible:ring-offset-2"
      >
        Book in the Gora Cabs app
      </a>
    </div>
  )
}
