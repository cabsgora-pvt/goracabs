'use client'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import Link from 'next/link'
import { GoogleMap, LoadScript, Marker, Polygon, Polyline, InfoWindow } from '@react-google-maps/api'
import { Header } from '@/components/header'
import { RefreshCw, Search } from 'lucide-react'

type LiveDriver = {
  id: string; name: string; phone: string; vehicleType: string; plate: string
  lat: number; lng: number; heading: number; at: string | null; fresh: boolean; online: boolean
  zoneId: string; zoneName: string; status: 'free' | 'to_pickup' | 'on_ride'; rideId: string | null
}
type LiveRide = {
  id: string; status: string; service: string; vehicleType: string; riderName: string; driverName: string
  driverId: string | null; pickup: { lat: number; lng: number; address: string } | null
  drop: { lat: number; lng: number; address: string } | null; zoneId: string; createdAt: string
}
type LiveZone = { id: string; name: string; isActive: boolean; polygonPath: { lat: number; lng: number }[]; centerLat: number; centerLng: number }
type Live = { zones: LiveZone[]; drivers: LiveDriver[]; rides: LiveRide[]; noSignal: number; at: string }

const POLL_MS = 10_000
const INDIA = { lat: 22.0, lng: 79.0 }
const COLOR = { free: '#16a34a', to_pickup: '#2563eb', on_ride: '#7c3aed', waiting: '#f59e0b' }
const STATUS_LABEL: Record<string, string> = { free: 'Free', to_pickup: 'Going to pickup', on_ride: 'On a ride' }
const SERVICE: Record<string, string> = { taxi: 'Taxi', rental: 'Rental', outstation: 'Outstation', delivery: 'Delivery', hire_driver: 'Hire a driver' }

const ago = (v: string | null) => {
  if (!v) return 'never'
  const s = Math.max(0, Math.round((Date.now() - new Date(v).getTime()) / 1000))
  return s < 60 ? `${s}s ago` : `${Math.round(s / 60)} min ago`
}

// Point-in-polygon (ray casting) for "which zone is this pickup in" when the
// ride row has no zone.
function inPolygon(p: { lat: number; lng: number }, poly: { lat: number; lng: number }[]) {
  let inside = false
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const a = poly[i], b = poly[j]
    if ((a.lng > p.lng) !== (b.lng > p.lng) && p.lat < ((b.lat - a.lat) * (p.lng - a.lng)) / (b.lng - a.lng) + a.lat) inside = !inside
  }
  return inside
}

// Every vehicle on the road, live: where each online driver is, which way they
// face, whether they are free, heading to a pickup or on a ride, and the
// requests still waiting for a driver. Refreshes every 10 seconds.
export default function LiveMapPage() {
  const [key, setKey] = useState<string | null>(null)
  const [data, setData] = useState<Live | null>(null)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const [zone, setZone] = useState('')
  const [vtype, setVtype] = useState('')
  const [status, setStatus] = useState('')
  const [q, setQ] = useState('')
  const [showWaiting, setShowWaiting] = useState(true)
  const [sel, setSel] = useState<{ kind: 'driver'; id: string } | { kind: 'ride'; id: string } | null>(null)
  const [, tick] = useState(0)
  const mapRef = useRef<google.maps.Map | null>(null)
  const fitted = useRef(false)

  useEffect(() => { fetch('/api/settings/maps-key').then(r => r.json()).then(x => setKey(x.key || '')).catch(() => setKey('')) }, [])

  const load = useCallback(async () => {
    setLoading(true)
    try {
      const r = await fetch('/api/admin/live', { cache: 'no-store' })
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setError(d.error || 'Could not load the live map'); return }
      setData(d); setError('')
    } catch {
      setError('Network error — retrying')
    } finally {
      setLoading(false)
    }
  }, [])

  useEffect(() => {
    load()
    const t = setInterval(() => { if (!document.hidden) load() }, POLL_MS)
    const s = setInterval(() => tick(x => x + 1), 1000)
    return () => { clearInterval(t); clearInterval(s) }
  }, [load])

  const zones = data?.zones || []
  const zoneById = useMemo(() => new Map(zones.map(z => [z.id, z])), [zones])
  const vtypes = useMemo(() => Array.from(new Set((data?.drivers || []).map(d => d.vehicleType).filter(Boolean))).sort(), [data])

  const rideZone = useCallback((r: LiveRide) => {
    if (r.zoneId) return r.zoneId
    if (!r.pickup) return ''
    const z = zones.find(z => z.polygonPath?.length > 2 && inPolygon(r.pickup!, z.polygonPath))
    return z?.id || ''
  }, [zones])

  const needle = q.trim().toLowerCase()
  const drivers = useMemo(() => (data?.drivers || []).filter(d =>
    (!zone || d.zoneId === zone) &&
    (!vtype || d.vehicleType === vtype) &&
    (!status || d.status === status) &&
    (!needle || d.name.toLowerCase().includes(needle) || d.phone.includes(needle) || d.plate.toLowerCase().replace(/\s/g, '').includes(needle.replace(/\s/g, '')))
  ), [data, zone, vtype, status, needle])

  const waiting = useMemo(() => (data?.rides || []).filter(r =>
    r.status === 'pending' && r.pickup && (!zone || rideZone(r) === zone) && (!vtype || r.vehicleType === vtype)
  ), [data, zone, vtype, rideZone])

  const counts = useMemo(() => {
    const c = { free: 0, to_pickup: 0, on_ride: 0 }
    for (const d of data?.drivers || []) if (!zone || d.zoneId === zone) c[d.status]++
    return c
  }, [data, zone])

  const selDriver = sel?.kind === 'driver' ? data?.drivers.find(d => d.id === sel.id) : undefined
  const selRide = sel?.kind === 'ride'
    ? data?.rides.find(r => r.id === sel.id)
    : selDriver?.rideId ? data?.rides.find(r => r.id === selDriver.rideId) : undefined

  // First load: fit the map to the drivers (or the zones). After that the
  // admin's own pan / zoom is kept.
  useEffect(() => {
    const map = mapRef.current
    if (!map || !data || fitted.current || typeof google === 'undefined') return
    const b = new google.maps.LatLngBounds()
    let n = 0
    for (const d of data.drivers) { b.extend({ lat: d.lat, lng: d.lng }); n++ }
    if (!n) for (const z of data.zones) for (const p of z.polygonPath || []) { b.extend(p); n++ }
    if (n) { map.fitBounds(b, 40); fitted.current = true }
  }, [data])

  const focusZone = (id: string) => {
    setZone(id)
    const z = zoneById.get(id)
    const map = mapRef.current
    if (!z || !map || typeof google === 'undefined') return
    if (z.polygonPath?.length > 2) {
      const b = new google.maps.LatLngBounds(); z.polygonPath.forEach(p => b.extend(p)); map.fitBounds(b, 30)
    } else if (z.centerLat != null) { map.panTo({ lat: z.centerLat, lng: z.centerLng }); map.setZoom(12) }
  }

  const focusDriver = (d: LiveDriver) => {
    setSel({ kind: 'driver', id: d.id })
    const map = mapRef.current
    if (map) { map.panTo({ lat: d.lat, lng: d.lng }); if ((map.getZoom() || 0) < 14) map.setZoom(15) }
  }

  const arrow = (color: string, heading: number, faded: boolean, big: boolean) => ({
    path: 1, // google.maps.SymbolPath.FORWARD_CLOSED_ARROW
    scale: big ? 7 : 5, rotation: heading || 0,
    fillColor: color, fillOpacity: faded ? 0.45 : 1, strokeColor: '#ffffff', strokeWeight: 1.5,
  })

  const select = 'border border-gray-300 rounded-lg px-2.5 py-1.5 text-sm bg-white focus:outline-none focus:ring-2 focus:ring-blue-500'

  return (
    <div>
      <Header title="Live Map" />
      <div className="p-4 sm:p-6 space-y-3">
        <div className="flex flex-wrap items-center gap-2">
          <Stat color={COLOR.free} label="Free" value={counts.free} active={status === 'free'} onClick={() => setStatus(status === 'free' ? '' : 'free')} />
          <Stat color={COLOR.to_pickup} label="Going to pickup" value={counts.to_pickup} active={status === 'to_pickup'} onClick={() => setStatus(status === 'to_pickup' ? '' : 'to_pickup')} />
          <Stat color={COLOR.on_ride} label="On a ride" value={counts.on_ride} active={status === 'on_ride'} onClick={() => setStatus(status === 'on_ride' ? '' : 'on_ride')} />
          <Stat color={COLOR.waiting} label="Waiting for a driver" value={waiting.length} active={showWaiting} onClick={() => setShowWaiting(!showWaiting)} />
          {data && data.noSignal > 0 && (
            <span className="text-xs text-gray-500 px-2" title="Marked online, but their phone has not sent a location in 10 minutes">
              {data.noSignal} online with no GPS signal
            </span>
          )}
          <span className="ml-auto flex items-center gap-2 text-xs text-gray-400">
            {error ? <span className="text-red-600">{error}</span> : data && <>Updated {ago(data.at)}</>}
            <button type="button" onClick={load} title="Refresh now" className="p-1.5 rounded-lg hover:bg-gray-100 text-gray-500">
              <RefreshCw className={`w-4 h-4 ${loading ? 'animate-spin' : ''}`} />
            </button>
          </span>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <select aria-label="Zone" value={zone} onChange={e => focusZone(e.target.value)} className={select}>
            <option value="">All zones</option>
            {zones.map(z => <option key={z.id} value={z.id}>{z.name}{z.isActive ? '' : ' (off)'}</option>)}
          </select>
          <select aria-label="Vehicle type" value={vtype} onChange={e => setVtype(e.target.value)} className={select}>
            <option value="">All vehicles</option>
            {vtypes.map(v => <option key={v} value={v}>{v}</option>)}
          </select>
          <select aria-label="Status" value={status} onChange={e => setStatus(e.target.value)} className={select}>
            <option value="">Any status</option>
            <option value="free">Free</option>
            <option value="to_pickup">Going to pickup</option>
            <option value="on_ride">On a ride</option>
          </select>
          <div className="relative flex-1 min-w-[180px] max-w-xs">
            <Search className="w-4 h-4 text-gray-400 absolute left-2.5 top-1/2 -translate-y-1/2" />
            <input aria-label="Search drivers" value={q} onChange={e => setQ(e.target.value)} placeholder="Name, phone or vehicle number"
              className="w-full border border-gray-300 rounded-lg pl-8 pr-2.5 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
          </div>
        </div>

        <div className="flex flex-col lg:flex-row gap-3">
          <div className="flex-1 bg-white rounded-xl border border-gray-100 shadow-sm overflow-hidden" style={{ height: 'calc(100vh - 250px)', minHeight: 420 }}>
            {key === null ? <p className="p-6 text-gray-400">Loading map…</p> : !key ? <p className="p-6 text-red-600">Google Maps browser key is not set (Settings → Maps).</p> : (
              <LoadScript googleMapsApiKey={key}>
                <GoogleMap mapContainerStyle={{ width: '100%', height: '100%' }} center={INDIA} zoom={5}
                  onLoad={m => { mapRef.current = m }} onUnmount={() => { mapRef.current = null }}
                  options={{ streetViewControl: false, mapTypeControl: false, clickableIcons: false }}>
                  {zones.map(z => z.polygonPath?.length > 2 && (
                    <Polygon key={z.id} paths={z.polygonPath}
                      options={{ fillColor: '#405189', fillOpacity: zone === z.id ? 0.1 : 0.04, strokeColor: '#405189', strokeOpacity: z.isActive ? 0.8 : 0.3, strokeWeight: zone === z.id ? 3 : 1.5, clickable: false }} />
                  ))}
                  {showWaiting && waiting.map(r => (
                    <Marker key={`w-${r.id}`} position={r.pickup!} title={`Waiting: ${r.riderName || 'Rider'}`}
                      icon={{ path: 0, scale: 6, fillColor: COLOR.waiting, fillOpacity: 1, strokeColor: '#fff', strokeWeight: 2 }}
                      onClick={() => setSel({ kind: 'ride', id: r.id })} />
                  ))}
                  {drivers.map(d => (
                    <Marker key={d.id} position={{ lat: d.lat, lng: d.lng }} title={`${d.name} · ${d.plate}`}
                      icon={arrow(COLOR[d.status], d.heading, !d.fresh, sel?.kind === 'driver' && sel.id === d.id)}
                      zIndex={d.status === 'free' ? 1 : 2}
                      onClick={() => setSel({ kind: 'driver', id: d.id })} />
                  ))}
                  {selRide?.pickup && <Marker position={selRide.pickup} label={{ text: 'P', color: '#fff', fontSize: '11px', fontWeight: '700' }} />}
                  {selRide?.drop && <Marker position={selRide.drop} label={{ text: 'D', color: '#fff', fontSize: '11px', fontWeight: '700' }} />}
                  {selRide?.pickup && selRide?.drop && (
                    <Polyline path={[selRide.pickup, selRide.drop]}
                      options={{ strokeOpacity: 0, icons: [{ icon: { path: 'M 0,-1 0,1', strokeOpacity: 0.7, strokeColor: '#334155', scale: 3 }, offset: '0', repeat: '14px' }] }} />
                  )}
                  {selDriver && (
                    <InfoWindow position={{ lat: selDriver.lat, lng: selDriver.lng }} onCloseClick={() => setSel(null)}>
                      <div className="text-[12.5px] space-y-0.5 min-w-[200px]">
                        <p className="font-semibold">{selDriver.name || 'Driver'}</p>
                        <p>{selDriver.vehicleType}{selDriver.plate ? ` · ${selDriver.plate}` : ''}</p>
                        <p className="text-gray-500">{selDriver.phone}{selDriver.zoneName ? ` · ${selDriver.zoneName}` : ''}</p>
                        <p><span style={{ color: COLOR[selDriver.status] }} className="font-medium">{STATUS_LABEL[selDriver.status]}</span>
                          <span className="text-gray-400"> · location {ago(selDriver.at)}{selDriver.online ? '' : ' · offline'}</span></p>
                        {selRide && <p className="text-gray-600">{SERVICE[selRide.service] || selRide.service} · Rider: {selRide.riderName || '—'}</p>}
                        <p className="pt-1 flex gap-3">
                          <Link href={`/drivers/${selDriver.id}`} className="text-blue-600 hover:underline">Driver</Link>
                          {selRide && <Link href={`/rides/${selRide.id}`} className="text-blue-600 hover:underline">Ride</Link>}
                        </p>
                      </div>
                    </InfoWindow>
                  )}
                  {sel?.kind === 'ride' && selRide?.pickup && (
                    <InfoWindow position={selRide.pickup} onCloseClick={() => setSel(null)}>
                      <div className="text-[12.5px] space-y-0.5 max-w-[260px]">
                        <p className="font-semibold">Waiting for a driver · {ago(selRide.createdAt)}</p>
                        <p>{SERVICE[selRide.service] || selRide.service} · {selRide.vehicleType || 'Any'} · {selRide.riderName || 'Rider'}</p>
                        <p className="text-gray-500">{selRide.pickup.address}{selRide.drop ? ` → ${selRide.drop.address}` : ''}</p>
                        <p className="pt-1"><Link href={`/rides/${selRide.id}`} className="text-blue-600 hover:underline">Open ride</Link></p>
                      </div>
                    </InfoWindow>
                  )}
                </GoogleMap>
              </LoadScript>
            )}
          </div>

          <div className="lg:w-80 bg-white rounded-xl border border-gray-100 shadow-sm flex flex-col" style={{ maxHeight: 'calc(100vh - 250px)', minHeight: 200 }}>
            <p className="px-3 py-2 text-xs font-medium text-gray-500 border-b border-gray-100">
              {drivers.length} driver{drivers.length === 1 ? '' : 's'} on the map
            </p>
            <div className="overflow-y-auto flex-1 divide-y divide-gray-50">
              {drivers.length === 0 && <p className="p-4 text-sm text-gray-400">{data ? 'No drivers match.' : 'Loading…'}</p>}
              {drivers.slice(0, 300).map(d => (
                <button key={d.id} type="button" onClick={() => focusDriver(d)}
                  className={`w-full text-left px-3 py-2 hover:bg-gray-50 flex items-start gap-2 ${sel?.kind === 'driver' && sel.id === d.id ? 'bg-blue-50' : ''}`}>
                  <span className="mt-1.5 w-2.5 h-2.5 rounded-full shrink-0" style={{ background: COLOR[d.status], opacity: d.fresh ? 1 : 0.45 }} />
                  <span className="min-w-0">
                    <span className="block text-sm font-medium text-gray-900 truncate">{d.name || 'Driver'}</span>
                    <span className="block text-xs text-gray-500 truncate">{d.vehicleType}{d.plate ? ` · ${d.plate}` : ''}</span>
                    <span className="block text-[11px] text-gray-400">{STATUS_LABEL[d.status]} · {ago(d.at)}</span>
                  </span>
                </button>
              ))}
              {drivers.length > 300 && <p className="p-3 text-xs text-gray-400">Showing 300 — narrow it with the filters.</p>}
            </div>
          </div>
        </div>
        <p className="text-xs text-gray-500">
          Arrows point the way each car faces. Green free · blue going to a pickup · purple on a ride · faded: no location for over 90 s. Amber dots: requests waiting for a driver. Click a car to see its ride (P pickup, D drop).
        </p>
      </div>
    </div>
  )
}

function Stat({ color, label, value, active, onClick }: { color: string; label: string; value: number; active: boolean; onClick: () => void }) {
  return (
    <button type="button" onClick={onClick}
      className={`flex items-center gap-2 px-3 py-1.5 rounded-lg border text-sm ${active ? 'border-gray-400 bg-gray-50' : 'border-gray-200 bg-white hover:bg-gray-50'}`}>
      <span className="w-2.5 h-2.5 rounded-full" style={{ background: color }} />
      <b className="text-gray-900">{value}</b>
      <span className="text-gray-500">{label}</span>
    </button>
  )
}
