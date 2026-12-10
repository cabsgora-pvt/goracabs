'use client'
// Airport & station parking areas (lib/parking, /api/parking-spots).
//   • Default rates per kind (airport / railway / bus / other): every area set
//     to the default rates charges these (/api/parking-spots/defaults).
//   • Found on the map: the airports, railway stations and bus stands of the
//     chosen zone come with their border from OpenStreetMap (lib/osm-places,
//     /api/parking-spots/discover); the main ones are ticked, "Add" saves them
//     with the default rates (/api/parking-spots/import). No drawing needed.
//   • One place by name (the search box on the map), or drawn by hand.
// A taxi, parcel or outstation booking that starts or ends inside an area gets
// the fee on the rider's bill, all of it to the driver (no commission). Saving
// asks for the admin password (components/settings-password-guard).
// PolygonF (not Polygon): the class one leaves a stray copy under Strict Mode.
import { useCallback, useEffect, useRef, useState } from 'react'
import { GoogleMap, LoadScript, PolygonF } from '@react-google-maps/api'
import { Header } from '@/components/header'
import { Toast } from '@/components/ui/toast'
import { PolygonDraw } from '@/components/polygon-draw'
import { Plus, Edit2, Trash2, ToggleLeft, ToggleRight, Search, Undo2, MapPin, Loader2, X, PenLine } from 'lucide-react'

const FALLBACK_CENTER = { lat: 26.2389, lng: 73.0243 }

type LatLng = { lat: number; lng: number }
type Fees = { pickupFee: number; dropFee: number }
type Kind = 'airport' | 'railway' | 'bus' | 'other'
type Defaults = Record<Kind, Fees>
type Spot = {
  _id: string; name: string; kind: Kind; polygonPath: LatLng[]
  pickupFee: number; dropFee: number; useDefaultFees?: boolean; fees?: Fees
  vehicleTypes: string[]; isActive: boolean; source?: string; osmId?: string
}
type Found = {
  osmId: string; name: string; kind: Exclude<Kind, 'other'>; center: LatLng; polygonPath: LatLng[]
  outline: 'map' | 'round'; suggested: boolean; exists: boolean
}
type Zone = { _id: string; name: string; centerLat?: number; centerLng?: number; isActive?: boolean; polygonPath?: LatLng[] }
type Form = { name: string; kind: Kind; useDefault: boolean; pickupFee: string; dropFee: string; vehicleTypes: string[]; osmId: string }
const EMPTY: Form = { name: '', kind: 'airport', useDefault: true, pickupFee: '', dropFee: '0', vehicleTypes: [], osmId: '' }
const KINDS: Record<Kind, string> = { airport: 'Airport', railway: 'Railway station', bus: 'Bus stand', other: 'Other' }
const BUILT_IN: Defaults = {
  airport: { pickupFee: 100, dropFee: 50 }, railway: { pickupFee: 30, dropFee: 0 },
  bus: { pickupFee: 20, dropFee: 0 }, other: { pickupFee: 0, dropFee: 0 },
}
const FOUND_COLOR = '#2563eb'

const centerOf = (p: LatLng[]): LatLng => p.length
  ? { lat: p.reduce((s, x) => s + x.lat, 0) / p.length, lng: p.reduce((s, x) => s + x.lng, 0) / p.length }
  : FALLBACK_CENTER
const feeOk = (v: string) => v !== '' && Number.isFinite(Number(v)) && Number(v) >= 0 && Number(v) <= 1000 && Number.isInteger(Number(v))
const toText = (d: Defaults) => Object.fromEntries(Object.entries(d).map(([k, v]) => [k, { pickupFee: String(v.pickupFee), dropFee: String(v.dropFee) }])) as Record<Kind, { pickupFee: string; dropFee: string }>

export default function ParkingAreasPage() {
  const [spots, setSpots] = useState<Spot[]>([])
  const [defaults, setDefaults] = useState<Defaults>(BUILT_IN)
  const [rates, setRates] = useState(toText(BUILT_IN))           // the defaults card, as typed
  const [types, setTypes] = useState<string[]>([])
  const [zones, setZones] = useState<Zone[]>([])
  const [zoneId, setZoneId] = useState('')
  const [found, setFound] = useState<Found[] | null>(null)       // null: not searched yet
  const [ticked, setTicked] = useState<Set<string>>(new Set())
  const [finding, setFinding] = useState(false)
  const [findError, setFindError] = useState('')
  const [named, setNamed] = useState<Found[] | null>(null)       // map search box results
  const [center, setCenter] = useState<LatLng>(FALLBACK_CENTER)
  const [zoom, setZoom] = useState(12)
  const [drawMode, setDrawMode] = useState(false)
  const [draft, setDraft] = useState<LatLng[]>([])               // corners clicked so far
  const [path, setPath] = useState<LatLng[] | null>(null)        // the area being added / edited
  const [editing, setEditing] = useState<Spot | null>(null)
  const [form, setForm] = useState<Form>(EMPTY)
  const [busy, setBusy] = useState(false)
  const [query, setQuery] = useState('')
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)
  // Browser Maps key from Settings → Maps (never a key baked into the bundle).
  const [mapsKey, setMapsKey] = useState<string | null>(null)
  useEffect(() => { fetch('/api/settings/maps-key').then(r => r.json()).then(x => setMapsKey(x.key || '')).catch(() => setMapsKey('')) }, [])
  const polyRef = useRef<google.maps.Polygon | null>(null)
  const mapRef = useRef<google.maps.Map | null>(null)
  const autoFound = useRef('')

  // Show the whole area, whatever its size (a fixed zoom hid a big one's corners).
  const showArea = (p: LatLng[]) => {
    const m = mapRef.current
    if (!m || typeof google === 'undefined' || p.length === 0) { setCenter(centerOf(p)); setZoom(16); return }
    const b = new google.maps.LatLngBounds()
    p.forEach(x => b.extend(x))
    m.fitBounds(b, 80)
  }

  const load = useCallback(() => {
    fetch('/api/parking-spots').then(r => r.json()).then(d => {
      setSpots(d.spots || [])
      if (d.defaults) { setDefaults(d.defaults); setRates(toText(d.defaults)) }
    }).catch(() => {})
  }, [])

  useEffect(() => {
    load()
    fetch('/api/vehicles/types').then(r => r.json()).then(d => {
      const list = Array.isArray(d) ? d : d.types || d.vehicleTypes || []
      setTypes(list.filter((t: any) => t.isActive !== false).map((t: any) => String(t.name)))
    }).catch(() => {})
    // Start on the first zone (the city the admin works in).
    fetch('/api/zones').then(r => r.json()).then(d => {
      const list: Zone[] = (d.zones || []).filter((x: any) => x.isActive !== false && (x.polygonPath?.length ?? 0) >= 3)
      setZones(list)
      const z = list.find(x => x.centerLat) || list[0]
      if (z) { setZoneId(z._id); if (z.centerLat) setCenter({ lat: z.centerLat, lng: z.centerLng! }) }
    }).catch(() => {})
  }, [load])

  // ── Found on the map ──────────────────────────────────────────────────────
  const find = useCallback(async (id: string) => {
    if (!id) return
    setFinding(true); setFindError(''); setFound(null)
    try {
      const r = await fetch(`/api/parking-spots/discover?zoneId=${encodeURIComponent(id)}`)
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setFindError(d.error || 'Could not search the map'); return }
      const list: Found[] = d.places || []
      setFound(list)
      setTicked(new Set(list.filter(p => p.suggested && !p.exists).map(p => p.osmId)))
    } catch { setFindError('Could not search the map') } finally { setFinding(false) }
  }, [])

  // The chosen zone's airports and stations show up by themselves.
  useEffect(() => {
    if (zoneId && autoFound.current !== zoneId) { autoFound.current = zoneId; find(zoneId) }
  }, [zoneId, find])

  const pickZone = (id: string) => {
    setZoneId(id)
    const z = zones.find(x => x._id === id)
    if (z?.polygonPath?.length) showArea(z.polygonPath)
  }

  const addFound = async () => {
    const places = (found || []).filter(p => ticked.has(p.osmId) && !p.exists)
      .map(p => ({ osmId: p.osmId, name: p.name, kind: p.kind, polygonPath: p.polygonPath }))
    if (!places.length) return
    setBusy(true)
    try {
      const r = await fetch('/api/parking-spots/import', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ places }) })
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setToast({ msg: d.error || 'Could not add', type: 'error' }); return }
      setToast({ msg: `Added ${d.added} parking area${d.added === 1 ? '' : 's'} with the default rates`, type: 'success' })
      setFound(f => f && f.map(p => places.some(x => x.osmId === p.osmId) ? { ...p, exists: true } : p))
      setTicked(new Set())
      load()
    } catch { setToast({ msg: 'Could not add', type: 'error' }) } finally { setBusy(false) }
  }

  // ── Default rates ─────────────────────────────────────────────────────────
  const ratesChanged = (Object.keys(KINDS) as Kind[]).some(k =>
    rates[k].pickupFee !== String(defaults[k].pickupFee) || rates[k].dropFee !== String(defaults[k].dropFee))
  const ratesOk = (Object.keys(KINDS) as Kind[]).every(k => feeOk(rates[k].pickupFee) && feeOk(rates[k].dropFee))
  const saveRates = async () => {
    setBusy(true)
    try {
      const body = { defaults: Object.fromEntries((Object.keys(KINDS) as Kind[]).map(k => [k, { pickupFee: Number(rates[k].pickupFee), dropFee: Number(rates[k].dropFee) }])) }
      const r = await fetch('/api/parking-spots/defaults', { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setToast({ msg: d.error || 'Could not save', type: 'error' }); return }
      setToast({ msg: 'Default rates saved', type: 'success' })
      load()
    } catch { setToast({ msg: 'Could not save', type: 'error' }) } finally { setBusy(false) }
  }

  // ── One area: add / edit ──────────────────────────────────────────────────
  const formOpen = !!path
  const close = () => { setPath(null); setEditing(null); setDrawMode(false); setDraft([]); setForm(EMPTY); polyRef.current = null }

  const startDraw = () => { close(); setNamed(null); setDrawMode(true) }
  const startEdit = (s: Spot) => {
    close()
    setEditing(s)
    setPath(s.polygonPath)
    setForm({
      name: s.name, kind: s.kind || 'other', useDefault: !!s.useDefaultFees,
      pickupFee: String(s.fees?.pickupFee ?? s.pickupFee ?? 0), dropFee: String(s.fees?.dropFee ?? s.dropFee ?? 0),
      vehicleTypes: s.vehicleTypes || [], osmId: s.osmId || '',
    })
    showArea(s.polygonPath)
  }
  // A place from the map search: its border and name, the default rates.
  const startFromMap = (p: Found) => {
    close(); setNamed(null)
    setPath(p.polygonPath)
    setForm({ ...EMPTY, name: p.name, kind: p.kind, osmId: p.osmId })
    showArea(p.polygonPath)
  }

  // The drawn area becomes the editable one below, with the form beside it.
  const onDrawn = (p: LatLng[]) => { setDrawMode(false); setDraft([]); setPath(p) }

  const currentPath = (): LatLng[] =>
    polyRef.current ? polyRef.current.getPath().getArray().map(x => ({ lat: x.lat(), lng: x.lng() })) : (path || [])

  const save = async () => {
    const own = !form.useDefault
    const body: any = {
      name: form.name, kind: form.kind, polygonPath: currentPath(), useDefaultFees: form.useDefault,
      pickupFee: own ? Number(form.pickupFee) : defaults[form.kind].pickupFee,
      dropFee: own ? Number(form.dropFee) : defaults[form.kind].dropFee,
      vehicleTypes: form.vehicleTypes, isActive: editing ? editing.isActive : true,
    }
    if (!editing && form.osmId) body.osmId = form.osmId
    setBusy(true)
    try {
      const r = await fetch(editing ? `/api/parking-spots/${editing._id}` : '/api/parking-spots', {
        method: editing ? 'PUT' : 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
      })
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setToast({ msg: d.error || 'Could not save', type: 'error' }); return }
      setToast({ msg: editing ? 'Parking area saved' : 'Parking area added', type: 'success' })
      close(); load()
      if (found) setFound(found.map(p => p.osmId === body.osmId ? { ...p, exists: true } : p))
    } catch { setToast({ msg: 'Could not save', type: 'error' }) } finally { setBusy(false) }
  }

  const toggle = async (s: Spot) => {
    const r = await fetch(`/api/parking-spots/${s._id}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ isActive: !s.isActive }) }).catch(() => null)
    if (r?.ok) { load(); setToast({ msg: `${s.name} ${s.isActive ? 'off' : 'on'}`, type: 'success' }) }
    else setToast({ msg: 'Could not change', type: 'error' })
  }

  const remove = async (s: Spot) => {
    if (!confirm(`Remove "${s.name}"? New bookings there will have no parking charge. Rides already booked keep theirs.`)) return
    const r = await fetch(`/api/parking-spots/${s._id}`, { method: 'DELETE' }).catch(() => null)
    if (r?.ok) {
      load(); setToast({ msg: 'Removed', type: 'success' })
      if (found && s.osmId) setFound(found.map(p => p.osmId === s.osmId ? { ...p, exists: false } : p))
    } else setToast({ msg: 'Could not remove', type: 'error' })
  }

  // The search box: airports / stations by that name (with their border), and
  // the map moves there.
  const goTo = async () => {
    const q = query.trim()
    if (!q) return
    const c = mapRef.current?.getCenter()
    const near = c ? { lat: c.lat(), lng: c.lng() } : center
    setNamed(null)
    fetch(`/api/parking-spots/discover?q=${encodeURIComponent(q)}&lat=${near.lat}&lng=${near.lng}`)
      .then(r => r.json()).then(d => {
        const list: Found[] = d.places || []
        setNamed(list)
        if (list[0]) showArea(list[0].polygonPath)
      }).catch(() => setNamed([]))
    if (typeof google === 'undefined') return
    new google.maps.Geocoder().geocode({ address: q, region: 'in' }, (res, status) => {
      const loc = status === 'OK' && res?.[0]?.geometry?.location
      if (loc) { setCenter({ lat: loc.lat(), lng: loc.lng() }); setZoom(15) }
    })
  }

  const feeText = (f: Fees) => `pickup ₹${f.pickupFee} · drop ₹${f.dropFee}`
  const formFees = form.useDefault ? defaults[form.kind] : null
  const canSave = form.name.trim() !== '' && (form.useDefault || (feeOk(form.pickupFee) && feeOk(form.dropFee))) && !busy
  const newFound = (found || []).filter(p => !p.exists)
  const tickedCount = newFound.filter(p => ticked.has(p.osmId)).length

  return (
    <div className="flex flex-col h-full overflow-hidden">
      <Header title="Airport & Station Parking" />
      <div className="flex flex-1 overflow-hidden">
        {/* ── Left: rates, found on the map, areas ── */}
        <div className="w-[26rem] shrink-0 border-r bg-white flex flex-col overflow-y-auto">
          <div className="p-4 border-b">
            <p className="text-xs text-gray-600 bg-blue-50 border border-blue-100 rounded-lg p-3">
              When a <b>taxi, parcel or outstation</b> ride starts (pickup) or ends (drop) inside an area, its fee is added to the rider&apos;s bill
              as <b>Parking charges</b>. <b>All of it goes to the driver</b> (no commission, no coupon, no GST on it). Same area for pickup and drop: charged once.
              The rider sees the area&apos;s border on the map.
            </p>
          </div>

          {/* Default rates */}
          <div className="p-4 border-b space-y-2" data-default-rates>
            <p className="font-bold text-gray-800">Default rates</p>
            <p className="text-xs text-gray-500">Areas found on the map, and new ones, charge these. An area can have its own fees instead.</p>
            <table className="w-full text-sm">
              <thead><tr className="text-xs text-gray-500"><th className="text-left font-medium py-1">Place</th><th className="font-medium">Pickup ₹</th><th className="font-medium">Drop ₹</th></tr></thead>
              <tbody>
                {(Object.keys(KINDS) as Kind[]).map(k => (
                  <tr key={k}>
                    <td className="py-1 text-gray-700">{KINDS[k]}</td>
                    {(['pickupFee', 'dropFee'] as const).map(f => (
                      <td key={f} className="px-1 py-1">
                        <input type="number" min={0} max={1000} step={1} title={`${KINDS[k]} ${f === 'pickupFee' ? 'pickup' : 'drop'} fee`}
                          className={`w-full border rounded px-2 py-1 text-sm text-right ${feeOk(rates[k][f]) ? '' : 'border-red-400'}`}
                          value={rates[k][f]} onChange={e => setRates({ ...rates, [k]: { ...rates[k], [f]: e.target.value } })} />
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
            {!ratesOk && <p className="text-xs text-red-600">Fees must be whole rupees from ₹0 to ₹1000.</p>}
            {ratesChanged && (
              <div className="flex gap-2">
                <button type="button" onClick={saveRates} disabled={!ratesOk || busy}
                  className="flex-1 bg-[#405189] text-white rounded-lg py-1.5 text-sm font-semibold disabled:opacity-40">Save rates</button>
                <button type="button" onClick={() => setRates(toText(defaults))} className="border rounded-lg px-3 py-1.5 text-sm">Undo</button>
              </div>
            )}
          </div>

          {/* Found on the map */}
          <div className="p-4 border-b space-y-2" data-found>
            <p className="font-bold text-gray-800 flex items-center gap-1"><MapPin className="w-4 h-4 text-blue-600" /> Airports &amp; stations on the map</p>
            <div className="flex gap-2">
              <select className="flex-1 border rounded px-2 py-1.5 text-sm" title="Zone" value={zoneId} onChange={e => pickZone(e.target.value)}>
                {zones.length === 0 && <option value="">No zones</option>}
                {zones.map(z => <option key={z._id} value={z._id}>{z.name}</option>)}
              </select>
              <button type="button" onClick={() => find(zoneId)} disabled={!zoneId || finding}
                className="border rounded px-3 text-sm disabled:opacity-40">{finding ? 'Searching…' : 'Search again'}</button>
            </div>
            {finding && <p className="text-xs text-gray-500 flex items-center gap-1"><Loader2 className="w-3 h-3 animate-spin" /> Finding airports, railway stations and bus stands…</p>}
            {findError && <p className="text-xs text-red-600">{findError}</p>}
            {found && !finding && found.length === 0 && <p className="text-xs text-gray-500">Nothing found on the map here. Use the search box on the map, or draw an area.</p>}
            {found && found.length > 0 && (
              <>
                <p className="text-xs text-gray-500">
                  Blue borders on the map. Ticked ones are the main airports and stations; tick others that charge cabs.
                  A station the map has only as a point gets a round border: after adding, click it and drag the corners to fit its gates.
                </p>
                <div className="divide-y border rounded-lg">
                  {found.map(p => (
                    <label key={p.osmId} className={`flex items-start gap-2 p-2 text-sm ${p.exists ? 'opacity-50' : 'cursor-pointer hover:bg-gray-50'}`}>
                      <input type="checkbox" className="mt-1" disabled={p.exists} checked={p.exists || ticked.has(p.osmId)}
                        onChange={e => { const t = new Set(ticked); if (e.target.checked) t.add(p.osmId); else t.delete(p.osmId); setTicked(t) }} />
                      <span className="flex-1 min-w-0" onClick={e => { e.preventDefault(); showArea(p.polygonPath) }}>
                        <span className="font-medium text-gray-800 block truncate">{p.name}</span>
                        <span className="text-xs text-gray-500">
                          {KINDS[p.kind]} · {p.exists ? 'already added' : feeText(defaults[p.kind])}
                          {!p.exists && p.outline === 'round' && ' · approx. round border'}
                        </span>
                      </span>
                    </label>
                  ))}
                </div>
                {newFound.length > 0 && (
                  <button type="button" onClick={addFound} disabled={tickedCount === 0 || busy}
                    className="w-full bg-[#405189] text-white rounded-lg py-2 text-sm font-semibold disabled:opacity-40">
                    {busy ? 'Adding…' : `Add ${tickedCount} ticked with the default rates`}
                  </button>
                )}
              </>
            )}
          </div>

          {/* One area by hand */}
          <div className="p-4 border-b space-y-3">
            <button type="button" onClick={startDraw} disabled={drawMode || formOpen}
              className="w-full flex items-center justify-center gap-2 border border-[#405189] text-[#405189] rounded-lg py-2 text-sm font-semibold disabled:opacity-40">
              <PenLine className="w-4 h-4" /> Draw an area by hand
            </button>
            {drawMode && (
              <div className="text-xs text-amber-800 bg-amber-50 border border-amber-200 rounded-lg p-3 space-y-2" data-draw-help>
                <p>Click on the map around the airport / station to place the corners, then click the first corner (or <b>Finish</b>) to close the area.</p>
                <p className="text-amber-700">{draft.length} corner{draft.length === 1 ? '' : 's'} placed</p>
                <div className="flex gap-2">
                  <button type="button" onClick={() => setDraft(draft.slice(0, -1))} disabled={draft.length === 0}
                    className="flex items-center gap-1 border border-amber-300 bg-white rounded px-2 py-1 disabled:opacity-40"><Undo2 className="w-3 h-3" /> Undo</button>
                  <button type="button" onClick={() => onDrawn(draft)} disabled={draft.length < 3}
                    className="bg-[#405189] text-white rounded px-3 py-1 font-semibold disabled:opacity-40">Finish</button>
                  <button type="button" onClick={close} className="text-red-600 font-medium px-2">Cancel</button>
                </div>
              </div>
            )}
          </div>

          {formOpen && (
            <div className="p-4 border-b space-y-3 bg-gray-50" data-parking-form>
              <p className="font-bold text-gray-800">{editing ? `Edit ${editing.name}` : 'New parking area'}</p>
              <p className="text-xs text-gray-500">{path!.length} points — drag the corners on the map to adjust.</p>
              <input className="w-full border rounded px-2 py-1.5 text-sm" placeholder="Name, e.g. Jodhpur Airport" title="Name"
                value={form.name} onChange={e => setForm({ ...form, name: e.target.value })} />
              <select className="w-full border rounded px-2 py-1.5 text-sm" title="Type" value={form.kind} onChange={e => setForm({ ...form, kind: e.target.value as Kind })}>
                {(Object.entries(KINDS) as [Kind, string][]).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
              <label className="flex items-center gap-2 text-sm text-gray-700">
                <input type="checkbox" checked={form.useDefault} title="Use the default rates"
                  onChange={e => setForm({ ...form, useDefault: e.target.checked, pickupFee: String(defaults[form.kind].pickupFee), dropFee: String(defaults[form.kind].dropFee) })} />
                Default rates for {KINDS[form.kind].toLowerCase()}{formFees ? ` (${feeText(formFees)})` : ''}
              </label>
              {!form.useDefault && (
                <div className="grid grid-cols-2 gap-2">
                  <label className="text-xs text-gray-600">Pickup fee (₹)
                    <input className="w-full border rounded px-2 py-1.5 text-sm mt-1" type="number" min={0} max={1000} title="Pickup fee"
                      value={form.pickupFee} onChange={e => setForm({ ...form, pickupFee: e.target.value })} />
                  </label>
                  <label className="text-xs text-gray-600">Drop fee (₹)
                    <input className="w-full border rounded px-2 py-1.5 text-sm mt-1" type="number" min={0} max={1000} title="Drop fee"
                      value={form.dropFee} onChange={e => setForm({ ...form, dropFee: e.target.value })} />
                  </label>
                </div>
              )}
              {!form.useDefault && (!feeOk(form.pickupFee) || !feeOk(form.dropFee)) && <p className="text-xs text-red-600">Fees must be whole rupees from ₹0 to ₹1000.</p>}
              {types.length > 0 && (
                <div>
                  <p className="text-xs text-gray-600 mb-1">Vehicle types (none ticked = all)</p>
                  <div className="flex flex-wrap gap-x-3 gap-y-1">
                    {types.map(t => (
                      <label key={t} className="text-xs text-gray-700 flex items-center gap-1">
                        <input type="checkbox" checked={form.vehicleTypes.includes(t)}
                          onChange={e => setForm({ ...form, vehicleTypes: e.target.checked ? [...form.vehicleTypes, t] : form.vehicleTypes.filter(x => x !== t) })} />
                        {t}
                      </label>
                    ))}
                  </div>
                </div>
              )}
              <div className="flex gap-2">
                <button type="button" onClick={save} disabled={!canSave}
                  className="flex-1 bg-[#405189] text-white rounded-lg py-2 text-sm font-semibold disabled:opacity-40">{busy ? 'Saving…' : 'Save'}</button>
                <button type="button" onClick={close} className="flex-1 border rounded-lg py-2 text-sm">Cancel</button>
              </div>
            </div>
          )}

          {/* Saved areas */}
          <div className="px-4 pt-4 pb-1"><p className="font-bold text-gray-800">Parking areas ({spots.length})</p></div>
          <div className="divide-y">
            {spots.length === 0 && <p className="p-4 text-sm text-gray-400">No parking areas yet. Add the ones found on the map above.</p>}
            {spots.map(s => (
              <div key={s._id} className={`p-4 ${s.isActive ? '' : 'opacity-50'}`} data-spot>
                <div className="flex items-start justify-between gap-2">
                  <button type="button" className="text-left min-w-0" onClick={() => showArea(s.polygonPath)}>
                    <p className="font-semibold text-gray-800 truncate">{s.name}</p>
                    <p className="text-xs text-gray-500">
                      {KINDS[s.kind] || 'Other'} · {feeText(s.fees || { pickupFee: s.pickupFee, dropFee: s.dropFee })}
                      {s.useDefaultFees && <span className="ml-1 text-[10px] uppercase tracking-wide bg-gray-100 text-gray-600 rounded px-1">default</span>}
                    </p>
                    <p className="text-xs text-gray-400">
                      {s.vehicleTypes?.length ? s.vehicleTypes.join(', ') : 'All vehicle types'}{s.source === 'map' ? ' · border from the map' : ''}
                    </p>
                  </button>
                  <div className="flex items-center gap-1 shrink-0">
                    <button type="button" title={s.isActive ? 'Switch off' : 'Switch on'} onClick={() => toggle(s)} className="p-1">
                      {s.isActive ? <ToggleRight className="w-6 h-6 text-green-600" /> : <ToggleLeft className="w-6 h-6 text-gray-400" />}
                    </button>
                    <button type="button" title="Edit" onClick={() => startEdit(s)} className="p-1"><Edit2 className="w-4 h-4 text-gray-600" /></button>
                    <button type="button" title="Remove" onClick={() => remove(s)} className="p-1"><Trash2 className="w-4 h-4 text-red-500" /></button>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </div>

        {/* ── Right: map ── */}
        <div className="flex-1 relative">
          {mapsKey === null ? <p className="p-6 text-gray-400">Loading map…</p> : !mapsKey ? <p className="p-6 text-red-600" data-no-maps-key>Google Maps browser key is not set (Settings → Maps).</p> : (
          <LoadScript googleMapsApiKey={mapsKey}>
            <div className="absolute top-3 left-3 z-10 w-80">
              <div className="flex bg-white rounded-lg shadow">
                <input className="px-3 py-2 text-sm flex-1 rounded-l-lg outline-none" placeholder="Find a place, e.g. Jodhpur Airport" title="Find a place"
                  value={query} onChange={e => setQuery(e.target.value)} onKeyDown={e => { if (e.key === 'Enter') goTo() }} />
                <button type="button" onClick={goTo} className="px-3 border-l" title="Find"><Search className="w-4 h-4 text-gray-600" /></button>
              </div>
              {named && (
                <div className="mt-1 bg-white rounded-lg shadow divide-y text-sm" data-named>
                  <div className="flex items-center justify-between px-3 py-1.5 text-xs text-gray-500">
                    <span>{named.length ? 'Airports & stations by that name' : 'No airport or station by that name — draw it by hand'}</span>
                    <button type="button" title="Close" onClick={() => setNamed(null)}><X className="w-3.5 h-3.5" /></button>
                  </div>
                  {named.map(p => (
                    <div key={p.osmId} className="flex items-center gap-2 px-3 py-2">
                      <button type="button" className="flex-1 text-left min-w-0" onClick={() => showArea(p.polygonPath)}>
                        <span className="block font-medium truncate">{p.name}</span>
                        <span className="text-xs text-gray-500">{KINDS[p.kind]}{p.exists ? ' · already added' : ''}</span>
                      </button>
                      {!p.exists && (
                        <button type="button" disabled={formOpen || drawMode} onClick={() => startFromMap(p)}
                          className="flex items-center gap-1 bg-[#405189] text-white rounded px-2 py-1 text-xs font-semibold disabled:opacity-40"><Plus className="w-3 h-3" /> Add</button>
                      )}
                    </div>
                  ))}
                </div>
              )}
            </div>
            <GoogleMap mapContainerStyle={{ width: '100%', height: '100%' }} center={center} zoom={zoom}
              onLoad={m => { mapRef.current = m }} onUnmount={() => { mapRef.current = null }}
              options={{ streetViewControl: false, mapTypeControl: true }}>
              {drawMode && <PolygonDraw points={draft} onChange={setDraft} onFinish={onDrawn} onCancel={close} color="#f59e0b" />}
              {/* Found on the map, not added yet: blue. */}
              {[...(found || []), ...(named || [])].filter(p => !p.exists).map(p => (
                <PolygonF key={'f' + p.osmId} paths={p.polygonPath}
                  onClick={() => { if (!drawMode && found?.some(x => x.osmId === p.osmId)) { const t = new Set(ticked); if (t.has(p.osmId)) t.delete(p.osmId); else t.add(p.osmId); setTicked(t) } }}
                  options={{ fillColor: FOUND_COLOR, fillOpacity: ticked.has(p.osmId) ? 0.2 : 0.06, strokeColor: FOUND_COLOR, strokeOpacity: 0.9, strokeWeight: ticked.has(p.osmId) ? 2.5 : 1.5, clickable: !drawMode, zIndex: 1 }} />
              ))}
              {spots.filter(s => s._id !== editing?._id && s.polygonPath?.length > 2).map(s => (
                <PolygonF key={s._id} paths={s.polygonPath} onClick={() => { if (!drawMode) startEdit(s) }}
                  options={{ fillColor: s.isActive ? '#16a34a' : '#9ca3af', fillOpacity: 0.18, strokeColor: s.isActive ? '#16a34a' : '#9ca3af', strokeWeight: 2, clickable: !drawMode, zIndex: 2 }} />
              ))}
              {path && path.length > 2 && (
                <PolygonF key={editing?._id || 'new:' + form.osmId} paths={path} onLoad={p => { polyRef.current = p }} onUnmount={() => { polyRef.current = null }}
                  options={{ fillColor: '#f59e0b', fillOpacity: 0.22, strokeColor: '#f59e0b', strokeWeight: 3, editable: true, zIndex: 10 }} />
              )}
            </GoogleMap>
          </LoadScript>
          )}
          <div className="absolute bottom-6 left-3 z-10 bg-white/95 rounded-lg shadow px-3 py-2 text-xs text-gray-600 space-y-1">
            <p className="flex items-center gap-2"><span className="inline-block w-3 h-3 rounded-sm" style={{ background: '#16a34a' }} /> Parking area (charging)</p>
            <p className="flex items-center gap-2"><span className="inline-block w-3 h-3 rounded-sm" style={{ background: FOUND_COLOR }} /> Found on the map, not added</p>
          </div>
        </div>
      </div>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
