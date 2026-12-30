// Rate cards — every rate the admin set, laid out the way the app charges it.
// A column shows only when some vehicle in it has a value. FareTables is one
// city's full card; ServiceRates is one service across all cities (one table
// with a City column), for the service pages.
import { Car, Package, Clock, Route } from 'lucide-react'
import { inr, FREE_KM, type CityRate, type OutstationRate } from '@/lib/site-fare-calc'
import type { CityFares, RentalRate, HireRate } from '@/lib/site-fares'
import type { VehicleKind } from '@/lib/site-vehicles'
import { VehiclePhoto, SteeringWheel } from './vehicle-art'

type Col<T> = { label: string; cell: (r: T) => string; show?: boolean }
type Named = { name: string; kind: VehicleKind }
/** A row of a cross-city table. */
type InCity<T> = T & { city: string }

function RateTable<T extends Named>({ rows, cols, first = 'Vehicle', rowKey, city = false }: {
  rows: T[]; cols: Col<T>[]; first?: string; rowKey?: (r: T) => string; city?: boolean
}) {
  const shown = cols.filter(c => c.show !== false)
  const th = 'border-b border-gray-200 px-3 py-2.5 font-semibold'
  return (
    <div className="relative">
    {/* Phones: the table scrolls sideways; the fade on the right says there is more. */}
    <div aria-hidden className="pointer-events-none absolute inset-y-0 -right-5 z-10 w-10 bg-gradient-to-l from-white to-transparent sm:hidden" />
    <div className="-mx-5 overflow-x-auto px-5 sm:mx-0 sm:px-0">
      <table className="w-full min-w-[34rem] border-separate border-spacing-0 text-sm">
        <thead>
          <tr className="text-left text-xs uppercase tracking-wide text-gora-muted">
            {city && <th scope="col" className={`${th} pl-0`}>City</th>}
            <th scope="col" className={`${th} ${city ? '' : 'pl-0'}`}>{first}</th>
            {shown.map(c => <th key={c.label} scope="col" className={`${th} text-right`}>{c.label}</th>)}
          </tr>
        </thead>
        <tbody>
          {rows.map(r => (
            <tr key={(city ? `${(r as any).city}-` : '') + (rowKey ? rowKey(r) : r.name)} className="align-middle">
              {city && <td className="border-b border-gray-100 py-2.5 pr-3 font-semibold text-gora-blue">{(r as any).city}</td>}
              <th scope="row" className={`border-b border-gray-100 py-2.5 pr-3 text-left font-normal ${city ? 'pl-3' : ''}`}>
                <span className="flex items-center gap-3">
                  <span className="flex h-9 w-12 shrink-0 items-end justify-center">
                    <VehiclePhoto kind={r.kind} shadow={false} className={r.kind === 'bike' || r.kind === 'auto' ? 'w-[80%]' : 'w-full'} />
                  </span>
                  <span className="font-semibold text-gora-ink">{r.name}</span>
                </span>
              </th>
              {shown.map(c => <td key={c.label} className="whitespace-nowrap border-b border-gray-100 px-3 py-2.5 text-right tabular-nums text-gora-text">{c.cell(r)}</td>)}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
    </div>
  )
}

function Block({ icon, title, children, note }: { icon: React.ReactNode; title: string; children: React.ReactNode; note?: React.ReactNode }) {
  return (
    <section className="min-w-0 rounded-3xl bg-white p-5 ring-1 ring-gray-200/80 shadow-sm sm:p-6">
      <h3 className="flex items-center gap-2.5 font-display text-xl font-bold text-gora-ink">
        <span className="flex h-9 w-9 items-center justify-center rounded-xl bg-gora-soft text-gora-blue">{icon}</span>{title}
      </h3>
      <div className="mt-4">{children}</div>
      {note && <div className="mt-3 space-y-1 text-xs leading-relaxed text-gora-muted">{note}</div>}
    </section>
  )
}

const money = (n: number) => (n > 0 ? inr(n) : '—')
const any = <T,>(rows: T[], f: (r: T) => number) => rows.some(r => f(r) > 0)

// ── Columns per service ──
const taxiCols = (rows: CityRate[]): Col<CityRate>[] => [
  { label: `Base (${FREE_KM} km)`, cell: r => money(r.baseFare) },
  { label: 'Per km', cell: r => money(r.perKm) },
  { label: 'Per min', cell: r => money(r.perMin), show: any(rows, r => r.perMin) },
  { label: 'Minimum', cell: r => money(r.minFare) },
  { label: 'Toll / km', cell: r => money(r.tollPerKm), show: any(rows, r => r.tollPerKm) },
]
const parcelCols = (rows: CityRate[]): Col<CityRate>[] => [
  { label: `Base (${FREE_KM} km)`, cell: r => money(r.baseFare) },
  { label: 'Per km', cell: r => money(r.perKm) },
  { label: 'Per min', cell: r => money(r.perMin), show: any(rows, r => r.perMin) },
  { label: 'Per kg', cell: r => money(r.perKg), show: any(rows, r => r.perKg) },
  { label: 'Minimum', cell: r => money(r.minFare) },
  { label: 'Carries up to', cell: r => (r.maxKg > 0 ? `${r.maxKg} kg` : '—'), show: any(rows, r => r.maxKg) },
]
const rentalCols = (rows: RentalRate[]): Col<RentalRate>[] => [
  { label: 'Package', cell: r => `${r.hours} hr${r.km > 0 ? ` · ${r.km} km` : ''}` },
  { label: 'Price', cell: r => inr(r.fare) },
  { label: 'Extra hour', cell: r => money(r.extraHourRate), show: any(rows, r => r.extraHourRate) },
  { label: 'Extra km', cell: r => money(r.extraKmRate), show: any(rows, r => r.extraKmRate) },
  { label: 'Night charge', cell: r => money(r.nightCharge), show: any(rows, r => r.nightCharge) },
]
const oneWayCols = (rows: OutstationRate[]): Col<OutstationRate>[] => [
  { label: 'Base', cell: r => money(r.baseFare) },
  { label: 'Per km', cell: r => money(r.perKm) },
  { label: 'Per hour', cell: r => money(r.perHour), show: any(rows, r => r.perHour) },
  { label: 'Return charge', cell: r => (r.emptyReturnPercent > 0 ? `${r.emptyReturnPercent}%` : '—'), show: any(rows, r => r.emptyReturnPercent) },
  { label: 'Driver / day', cell: r => money(r.driverAllowance), show: any(rows, r => r.driverAllowance) },
  { label: 'GST', cell: r => (r.gstPercent > 0 ? `${r.gstPercent}%` : '—'), show: any(rows, r => r.gstPercent) },
  { label: 'Minimum', cell: r => money(r.minFare), show: any(rows, r => r.minFare) },
]
const roundTripCols = (rows: OutstationRate[]): Col<OutstationRate>[] => [
  { label: 'Base', cell: r => money(r.rtBaseFare) },
  { label: 'Per km', cell: r => money(r.rtPerKm) },
  { label: 'Per hour', cell: r => money(r.rtPerHour), show: any(rows, r => r.rtPerHour) },
  { label: 'Min km / day', cell: r => (r.rtMinKmPerDay > 0 ? `${r.rtMinKmPerDay} km` : '—'), show: any(rows, r => r.rtMinKmPerDay) },
  { label: 'Km / day included', cell: r => (r.kmLimitPerDay > 0 && r.extraKmRate > 0 ? `${r.kmLimitPerDay} km` : '—'), show: any(rows, r => (r.extraKmRate > 0 ? r.kmLimitPerDay : 0)) },
  { label: 'Extra km', cell: r => (r.kmLimitPerDay > 0 ? money(r.extraKmRate) : '—'), show: any(rows, r => (r.kmLimitPerDay > 0 ? r.extraKmRate : 0)) },
  { label: 'Driver / day', cell: r => money(r.driverAllowance), show: any(rows, r => r.driverAllowance) },
  { label: 'Night halt', cell: r => money(r.nightHaltCharge), show: any(rows, r => r.nightHaltCharge) },
]
const hireCols = (rows: HireRate[]): Col<HireRate>[] => [
  { label: 'Base', cell: r => money(r.baseFare) },
  { label: 'Per hour', cell: r => money(r.perHour) },
  { label: 'Return charge', cell: r => money(r.returnCharge), show: any(rows, r => r.returnCharge) },
  { label: 'Minimum', cell: r => money(r.minFare), show: any(rows, r => r.minFare) },
]
const hasRoundTrip = (o: OutstationRate) => o.rtBaseFare > 0 || o.rtPerKm > 0

// ── Notes per service ──
function TaxiNote({ surge }: { surge: boolean }) {
  return <>
    <p>Base fare includes the first {FREE_KM} km. Per minute is charged on trip time, which the app counts as 3 min per km. The minimum fare applies to short trips.</p>
    {surge && <p>Busy-time pricing can apply; the app shows it in the fare before you book.</p>}
  </>
}
function ParcelNote({ rows }: { rows: CityRate[] }) {
  return <p>Same formula as city rides{any(rows, r => r.perKg) ? ', plus the per-kg rate for the parcel size you pick' : ''}.</p>
}
function RentalNote({ rows }: { rows: RentalRate[] }) {
  return <>
    <p>The package price is locked when you book. Time or km beyond the package is charged at the extra rates.</p>
    {any(rows, r => r.nightCharge) && <p>A night charge applies when the rental runs between 10 pm and 6 am.</p>}
  </>
}
function OutstationNote({ rows }: { rows: OutstationRate[] }) {
  return <>
    <p>Charged on the road distance of your route.{any(rows, r => r.gstPercent) ? ' GST is added on the fare (not on tolls or parking).' : ''} Tolls and parking show as separate lines in the app when they apply.</p>
    {any(rows, r => r.rtMinKmPerDay) && <p>Round trips are charged for at least the minimum km per day.</p>}
  </>
}
function HireNote({ rows, where }: { rows: HireRate[]; where: string }) {
  return <>
    <p>A Gora driver for your own car, by the hour.{any(rows, r => r.returnCharge) ? ' One-way trips add the driver’s return charge; on a round trip the driver comes back with you.' : ''}</p>
    {(any(rows, r => r.nightCharge) || any(rows, r => r.foodPerDay) || any(rows, r => r.overnightCharge)) && (
      <p>Night, food or overnight charges set for {where} are shown in the app before you confirm.</p>
    )}
  </>
}

const ICON = {
  taxi: <Car className="h-5 w-5" aria-hidden />,
  delivery: <Package className="h-5 w-5" aria-hidden />,
  rental: <Clock className="h-5 w-5" aria-hidden />,
  outstation: <Route className="h-5 w-5" aria-hidden />,
  hire: <SteeringWheel className="h-5 w-5" />,
}

/** One city's full rate card. */
export function FareTables({ city, surge }: { city: CityFares; surge: boolean }) {
  const { taxi, delivery, rental, outstation, hire } = city
  const rt = outstation.filter(hasRoundTrip)
  return (
    <div className="grid grid-cols-1 gap-5">
      {taxi.length > 0 && (
        <Block icon={ICON.taxi} title="City rides" note={<TaxiNote surge={surge} />}>
          <RateTable rows={taxi} cols={taxiCols(taxi)} />
        </Block>
      )}
      {delivery.length > 0 && (
        <Block icon={ICON.delivery} title="Parcel delivery" note={<ParcelNote rows={delivery} />}>
          <RateTable rows={delivery} cols={parcelCols(delivery)} />
        </Block>
      )}
      {rental.length > 0 && (
        <Block icon={ICON.rental} title="Rentals" note={<RentalNote rows={rental} />}>
          <RateTable rows={rental} rowKey={r => `${r.name}-${r.hours}`} cols={rentalCols(rental)} />
        </Block>
      )}
      {outstation.length > 0 && (
        <Block icon={ICON.outstation} title="Outstation" note={<OutstationNote rows={outstation} />}>
          <p className="mb-2 text-sm font-semibold text-gora-ink">One way</p>
          <RateTable rows={outstation} cols={oneWayCols(outstation)} />
          {rt.length > 0 && (
            <>
              <p className="mb-2 mt-6 text-sm font-semibold text-gora-ink">Round trip</p>
              <RateTable rows={rt} cols={roundTripCols(rt)} />
            </>
          )}
        </Block>
      )}
      {hire.length > 0 && (
        <Block icon={ICON.hire} title="Hire a driver" note={<HireNote rows={hire} where={city.name} />}>
          <RateTable first="Car type" rows={hire} cols={hireCols(hire)} />
        </Block>
      )}
    </div>
  )
}

export type RateService = 'taxi' | 'delivery' | 'rental' | 'outstation' | 'hire'

/** One service in every city, as one table with a City column. */
export function ServiceRates({ service, cities, surge, kinds, title }: {
  service: RateService; cities: CityFares[]; surge: boolean; kinds?: VehicleKind[]; title: string
}) {
  const flat = <T extends Named>(pick: (c: CityFares) => T[]): InCity<T>[] =>
    cities.flatMap(c => pick(c).filter(r => !kinds || kinds.includes(r.kind)).map(r => ({ ...r, city: c.name })))

  if (service === 'taxi') {
    const rows = flat(c => c.taxi)
    return rows.length ? <Block icon={ICON.taxi} title={title} note={<TaxiNote surge={surge} />}><RateTable city rows={rows} cols={taxiCols(rows)} /></Block> : null
  }
  if (service === 'delivery') {
    const rows = flat(c => c.delivery)
    return rows.length ? <Block icon={ICON.delivery} title={title} note={<ParcelNote rows={rows} />}><RateTable city rows={rows} cols={parcelCols(rows)} /></Block> : null
  }
  if (service === 'rental') {
    const rows = flat(c => c.rental)
    return rows.length ? <Block icon={ICON.rental} title={title} note={<RentalNote rows={rows} />}><RateTable city rows={rows} rowKey={r => `${r.name}-${r.hours}`} cols={rentalCols(rows)} /></Block> : null
  }
  if (service === 'outstation') {
    const rows = flat(c => c.outstation)
    const rt = rows.filter(hasRoundTrip)
    return rows.length ? (
      <Block icon={ICON.outstation} title={title} note={<OutstationNote rows={rows} />}>
        <p className="mb-2 text-sm font-semibold text-gora-ink">One way</p>
        <RateTable city rows={rows} cols={oneWayCols(rows)} />
        {rt.length > 0 && <><p className="mb-2 mt-6 text-sm font-semibold text-gora-ink">Round trip</p><RateTable city rows={rt} cols={roundTripCols(rt)} /></>}
      </Block>
    ) : null
  }
  const rows = flat(c => c.hire)
  return rows.length ? <Block icon={ICON.hire} title={title} note={<HireNote rows={rows} where="your city" />}><RateTable city first="Car type" rows={rows} cols={hireCols(rows)} /></Block> : null
}
