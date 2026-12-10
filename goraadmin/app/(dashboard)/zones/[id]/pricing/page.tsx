'use client'
import { useState, useEffect, useCallback } from 'react'
import { useParams } from 'next/navigation'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Modal } from '@/components/ui/modal'
import { Toast } from '@/components/ui/toast'
import { ArrowLeft, Pencil, Car, ToggleLeft, ToggleRight, Plus, Trash2, Clock } from 'lucide-react'
import Link from 'next/link'

const TABS = [
  { key: 'taxi',        label: 'Taxi' },
  { key: 'rental',      label: 'Rental' },
  { key: 'outstation',  label: 'Outstation' },
  { key: 'delivery',    label: 'Delivery' },
  { key: 'hire_driver', label: 'Hire a Driver' },
]

type VehicleType = { _id: string; name: string; imageUrl: string; services: string[]; baseFare: number; perKm: number; perMin: number; minFare: number }
type PricingRow  = { vehicleTypeId: string; vehicleTypeName: string; service: string; baseFare: number; perKm: number; perMin: number; minFare: number; commissionPercent: number; isActive: boolean; nightHaltCharge?: number; emptyReturnPercent?: number; perHour?: number; perKg?: number; outPerHour?: number; rtBaseFare?: number; rtPerKm?: number; rtPerHour?: number; hireReturnCharge?: number; hireNightCharge?: number; hireOvertimePerHour?: number; hireFoodPerDay?: number; hireOvernightCharge?: number; kmLimitPerDay?: number; rtMinKmPerDay?: number; extraKmRate?: number; driverAllowance?: number; gstPercent?: number; cancellationFee?: number | null; tollPerKm?: number }
type RentalPackage = { vehicleTypeId: string; vehicleTypeName: string; hours: number; km: number; basePrice: number; extraHourRate: number; extraKmRate: number; nightCharge: number; commissionPercent: number; isActive: boolean }
// extra outstation fields tacked onto PricingRow: outPerHour, rtBaseFare, rtPerKm, rtPerHour
// (hire uses rtBaseFare / rtPerHour for its round trip too).

const rupees = (n: number) => `₹${Math.round(n).toLocaleString('en-IN')}`

export default function ZonePricingPage() {
  const { id } = useParams()
  const [zoneName, setZoneName]   = useState('')
  const [vehicles, setVehicles]   = useState<VehicleType[]>([])
  const [pricing, setPricing]     = useState<PricingRow[]>([])
  const [loading, setLoading]     = useState(true)
  const [saving, setSaving]       = useState(false)
  const [activeTab, setActiveTab] = useState('taxi')
  const [editRow, setEditRow]     = useState<PricingRow | null>(null)
  const [editForm, setEditForm]   = useState<PricingRow | null>(null)
  const [rentalPackages, setRentalPackages] = useState<RentalPackage[]>([])
  const [savingRental, setSavingRental]     = useState(false)
  const [toast, setToast]         = useState<{ msg: string; type: 'success' | 'error' } | null>(null)
  // Each service's own cancellation fee (Admin → Services), the default for a row left blank.
  const [serviceFees, setServiceFees] = useState<Record<string, number>>({})
  // Set when the page could not load the zone's prices: saving then would
  // write the defaults shown over the real prices, so Save All is disabled.
  const [loadError, setLoadError] = useState('')
  // The zone's pricingVersion when loaded; Save All sends it and the server
  // answers 409 if someone (or the zone admin) changed the prices meanwhile.
  const [pricingVersion, setPricingVersion] = useState<number | null>(null)
  // Rows changed on this page that were not stored yet (kept on Save All even if off).
  const [touched, setTouched] = useState<Set<string>>(new Set())
  const rowKey = (p: { vehicleTypeId: string; service: string }) => `${p.vehicleTypeId}:${p.service}`

  useEffect(() => {
    Promise.all(['taxi', 'outstation', 'delivery', 'hire_driver'].map(s =>
      fetch(`/api/services/${s}`).then(r => r.ok ? r.json() : null).then(d => [s, Number(d?.cancellationFee) || 0] as const).catch(() => [s, 0] as const),
    )).then(rows => setServiceFees(Object.fromEntries(rows)))
  }, [])

  const fetchData = useCallback(async () => {
    setLoadError('')
    try {
      const json = async (r: Response) => {
        const d = await r.json().catch(() => ({}))
        if (!r.ok) throw new Error(d.error || `Could not load (${r.status})`)
        return d
      }
      const [zoneRes, pricingRes, vehicleRes, rentalRes] = await Promise.all([
        fetch(`/api/zones/${id}`).then(json),
        fetch(`/api/zones/${id}/pricing`).then(json),
        fetch('/api/vehicles/types').then(json),
        fetch(`/api/zones/${id}/rental-packages`).then(json),
      ])
      if (!Array.isArray(pricingRes.pricing) || !Array.isArray(vehicleRes.types)) throw new Error('Could not load the prices')
      setPricingVersion(Number(pricingRes.pricingVersion ?? 0))
      setTouched(new Set())
      setZoneName(zoneRes.name || '')
      setRentalPackages((rentalRes.packages || []).map((p: any) => ({
        vehicleTypeId: p.vehicleTypeId, vehicleTypeName: p.vehicleTypeName,
        hours: p.hours, km: p.km, basePrice: p.basePrice,
        extraHourRate: p.extraHourRate, extraKmRate: p.extraKmRate,
        nightCharge: p.nightCharge ?? 0, commissionPercent: p.commissionPercent ?? 20,
        isActive: p.isActive !== false,
      })))
      const allVehicles: VehicleType[] = vehicleRes.types || []
      setVehicles(allVehicles)

      // Build full pricing matrix — all vehicles × all services
      const existingPricing: PricingRow[] = pricingRes.pricing || []
      const fullMatrix: PricingRow[] = []

      TABS.forEach(({ key: service }) => {
        allVehicles.forEach(v => {
          const existing = existingPricing.find(
            p => p.vehicleTypeId === v._id && p.service === service
          )
          fullMatrix.push(existing || {
            vehicleTypeId: v._id,
            vehicleTypeName: v.name,
            service,
            baseFare: v.baseFare,
            perKm: v.perKm,
            perMin: v.perMin,
            minFare: v.minFare,
            commissionPercent: 20,
            isActive: false,
            nightHaltCharge: 0,
            emptyReturnPercent: 0,
            perHour: 0,
            perKg: 0,
            outPerHour: 0,
            rtBaseFare: 0,
            rtPerKm: 0,
            rtPerHour: 0,
            hireReturnCharge: 0,
            kmLimitPerDay: 0,
            extraKmRate: 0,
            driverAllowance: 0,
            gstPercent: 0,
          })
        })
      })
      setPricing(fullMatrix)
    } catch (e: any) {
      setLoadError(e?.message || 'Could not load the prices')
      setPricingVersion(null)
    }
    setLoading(false)
  }, [id])

  useEffect(() => { fetchData() }, [fetchData])

  // Vehicles for active tab that support this service
  const tabVehicles = vehicles.filter(v => (v.services || []).includes(activeTab))
  const tabPricing  = pricing.filter(p => p.service === activeTab)
  const hasRoundTrip = activeTab === 'outstation' || activeTab === 'hire_driver'
  // Services that can carry a toll per km (lib/toll).
  const hasToll = activeTab === 'taxi' || activeTab === 'delivery' || activeTab === 'outstation'

  // The round-trip rate as the rider is charged it (0 = the one-way rate).
  const roundTripSummary = (r: PricingRow) => {
    if (r.service === 'hire_driver') {
      if (!r.rtPerHour && !r.rtBaseFare) return <span className="text-gray-400">Same as one-way</span>
      return `${rupees(r.rtPerHour || r.perHour || 0)}/hr · base ${rupees(r.rtBaseFare || r.baseFare || 0)}`
    }
    if (!r.rtPerKm && !r.rtBaseFare && !r.rtPerHour) return <span className="text-gray-400">Same as one-way</span>
    const hr = r.rtPerHour || r.outPerHour || 0
    return `${rupees(r.rtBaseFare || r.baseFare || 0)} + ${rupees(r.rtPerKm || r.perKm || 0)}/km${hr ? ` + ${rupees(hr)}/hr` : ''}`
  }

  // Get pricing row for a vehicle in current tab
  const getPricingRow = (vehicleId: string) =>
    tabPricing.find(p => p.vehicleTypeId === vehicleId)

  // Toggle vehicle on/off for this service
  const toggleVehicle = (vehicleId: string) => {
    setTouched(prev => new Set(prev).add(`${vehicleId}:${activeTab}`))
    setPricing(prev => prev.map(p =>
      p.vehicleTypeId === vehicleId && p.service === activeTab
        ? { ...p, isActive: !p.isActive }
        : p
    ))
  }

  // Open edit modal
  const openEdit = (row: PricingRow) => { setEditRow(row); setEditForm({ ...row }) }

  // Save edited row locally
  const saveEdit = (e: React.FormEvent) => {
    e.preventDefault()
    if (!editForm) return
    setTouched(prev => new Set(prev).add(rowKey(editForm)))
    setPricing(prev => prev.map(p =>
      p.vehicleTypeId === editRow?.vehicleTypeId && p.service === editRow?.service ? editForm : p
    ))
    setEditRow(null)
    setToast({ msg: 'Pricing updated — click Save All to persist', type: 'success' })
  }

  // Save all to DB. Every row that is on, already stored or changed here is
  // sent WITH its on/off flag, so switching a vehicle off keeps its rates
  // (it used to drop the row). Never after a failed load (the defaults on
  // screen would replace the real prices), and only over the version loaded.
  const saveAll = async () => {
    if (loadError || pricingVersion === null) {
      setToast({ msg: 'The prices did not load — reload the page before saving', type: 'error' }); return
    }
    setSaving(true)
    try {
      const rows = pricing.filter(p => p.isActive || (p as any)._id || touched.has(rowKey(p)))
      const res = await fetch(`/api/zones/${id}/pricing`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ pricing: rows, expectedVersion: pricingVersion }),
      })
      const j = await res.json().catch(() => ({}))
      if (res.ok) {
        setToast({ msg: 'All pricing saved!', type: 'success' })
        await fetchData()
      } else setToast({ msg: j.error || 'Failed to save', type: 'error' })
    } catch (e: any) {
      setToast({ msg: e?.message || 'Failed to save', type: 'error' })
    } finally {
      setSaving(false)
    }
  }

  // ── Rental packages management ──
  const addPackage = (v: VehicleType) => {
    setRentalPackages(prev => [...prev, {
      vehicleTypeId: v._id, vehicleTypeName: v.name,
      hours: 4, km: 40, basePrice: 0, extraHourRate: 0, extraKmRate: 0,
      nightCharge: 0, commissionPercent: 20, isActive: true,
    }])
  }
  const updatePackage = (idx: number, patch: Partial<RentalPackage>) => {
    setRentalPackages(prev => prev.map((p, i) => i === idx ? { ...p, ...patch } : p))
  }
  const removePackage = (idx: number) => {
    setRentalPackages(prev => prev.filter((_, i) => i !== idx))
  }
  const saveRentalPackages = async () => {
    if (loadError) { setToast({ msg: 'The packages did not load — reload the page before saving', type: 'error' }); return }
    setSavingRental(true)
    try {
      const res = await fetch(`/api/zones/${id}/rental-packages`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ packages: rentalPackages }),
      })
      const j = await res.json().catch(() => ({}))
      setToast(res.ok ? { msg: 'Rental packages saved!', type: 'success' } : { msg: j.error || 'Failed to save packages', type: 'error' })
    } catch (e: any) {
      setToast({ msg: e?.message || 'Failed to save packages', type: 'error' })
    } finally {
      setSavingRental(false)
    }
  }

  if (loading) return (
    <div><Header title="Zone Pricing" />
      <div className="p-6 flex items-center justify-center h-64">
        <div className="w-8 h-8 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
      </div>
    </div>
  )

  return (
    <div>
      <Header title="Zone Pricing" />
      <div className="p-6 space-y-6">
        {loadError && (
          <div role="alert" data-load-error className="p-3 rounded-lg bg-red-50 border border-red-200 text-sm text-red-700 flex items-center justify-between gap-3">
            <span>{loadError}. Saving is off so the defaults shown cannot replace the real prices.</span>
            <button type="button" onClick={() => { setLoading(true); fetchData() }} className="px-3 py-1 rounded border border-red-300 font-semibold">Reload</button>
          </div>
        )}

        {/* Header */}
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-3">
            <Link href="/zones" className="p-2 hover:bg-gray-100 rounded-lg text-gray-600">
              <ArrowLeft className="w-5 h-5" />
            </Link>
            <PageHeader
              title={zoneName ? `${zoneName} — Pricing` : 'Zone Pricing'}
              subtitle="Enable vehicles per service and set their prices"
            />
          </div>
          <button type="button" onClick={saveAll} disabled={saving || !!loadError} data-save-all
            className="px-6 py-2.5 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-60">
            {saving ? 'Saving...' : 'Save All'}
          </button>
        </div>

        {/* Service tabs */}
        <div className="flex gap-1 bg-gray-100 p-1 rounded-xl w-fit flex-wrap">
          {TABS.map(t => (
            <button key={t.key} type="button" onClick={() => setActiveTab(t.key)}
              className={`px-4 py-2 rounded-lg text-sm font-medium transition-colors ${
                activeTab === t.key ? 'bg-white text-gray-800 shadow-sm' : 'text-gray-500 hover:text-gray-700'
              }`}>
              {t.label}
            </button>
          ))}
        </div>

        {/* ── RENTAL: package builder UI ── */}
        {activeTab === 'rental' ? (
          <div className="space-y-5">
            <div className="flex items-center justify-between">
              <p className="text-sm text-gray-500">Create hourly rental packages (e.g. 4hr/40km, 8hr/80km) per vehicle.</p>
              <button type="button" onClick={saveRentalPackages} disabled={savingRental || !!loadError}
                className="px-5 py-2 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-60">
                {savingRental ? 'Saving...' : 'Save Packages'}
              </button>
            </div>

            {tabVehicles.length === 0 ? (
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-12 text-center">
                <Car className="w-10 h-10 mx-auto mb-3 text-gray-200" />
                <p className="text-gray-500 font-medium">No vehicles support Rental</p>
                <p className="text-gray-400 text-sm mt-1">Go to <Link href="/vehicles/types" className="text-blue-600 underline">Vehicle Types</Link> and enable Rental for a vehicle</p>
              </div>
            ) : tabVehicles.map(v => {
              const pkgs = rentalPackages.map((p, i) => ({ p, i })).filter(({ p }) => p.vehicleTypeId === v._id)
              return (
                <div key={v._id} className="bg-white rounded-xl border border-gray-100 shadow-sm overflow-hidden">
                  <div className="flex items-center justify-between px-4 py-3 bg-gray-50 border-b border-gray-100">
                    <div className="flex items-center gap-3">
                      <div className="w-10 h-8 rounded bg-white border border-gray-100 flex items-center justify-center overflow-hidden">
                        {v.imageUrl ? <img src={v.imageUrl} alt={v.name} className="w-full h-full object-contain p-0.5" /> : <Car className="w-4 h-4 text-gray-300" />}
                      </div>
                      <span className="font-semibold text-gray-900">{v.name}</span>
                      <span className="text-xs text-gray-400">{pkgs.length} package{pkgs.length !== 1 ? 's' : ''}</span>
                    </div>
                    <button type="button" onClick={() => addPackage(v)}
                      className="flex items-center gap-1 px-3 py-1.5 bg-primary/10 text-primary rounded-lg text-xs font-semibold hover:bg-primary/20">
                      <Plus className="w-3.5 h-3.5" /> Add Package
                    </button>
                  </div>

                  {pkgs.length === 0 ? (
                    <div className="px-4 py-6 text-center text-sm text-gray-400">No packages yet — click "Add Package"</div>
                  ) : (
                    <div className="divide-y divide-gray-50">
                      {pkgs.map(({ p, i }) => (
                        <div key={i} className="px-4 py-3 grid grid-cols-2 md:grid-cols-7 gap-3 items-end">
                          <NumField label="Hours" value={p.hours} onChange={n => updatePackage(i, { hours: n })} />
                          <NumField label="Incl. KM" value={p.km} onChange={n => updatePackage(i, { km: n })} />
                          <NumField label="Base ₹" value={p.basePrice} onChange={n => updatePackage(i, { basePrice: n })} />
                          <NumField label="Extra Hr ₹" value={p.extraHourRate} onChange={n => updatePackage(i, { extraHourRate: n })} />
                          <NumField label="Extra KM ₹" value={p.extraKmRate} onChange={n => updatePackage(i, { extraKmRate: n })} />
                          <NumField label="Commission %" value={p.commissionPercent} onChange={n => updatePackage(i, { commissionPercent: n })} />
                          <div className="flex items-center gap-2">
                            <button type="button" onClick={() => updatePackage(i, { isActive: !p.isActive })}
                              title={p.isActive ? 'Active' : 'Inactive'} className="text-gray-400">
                              {p.isActive ? <ToggleRight className="w-7 h-7 text-green-500" /> : <ToggleLeft className="w-7 h-7 text-gray-300" />}
                            </button>
                            <button type="button" onClick={() => removePackage(i)} title="Delete"
                              className="p-1.5 hover:bg-red-50 rounded-lg text-red-500"><Trash2 className="w-4 h-4" /></button>
                          </div>
                        </div>
                      ))}
                    </div>
                  )}
                </div>
              )
            })}
          </div>
        ) : tabVehicles.length === 0 ? (
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-12 text-center">
            <Car className="w-10 h-10 mx-auto mb-3 text-gray-200" />
            <p className="text-gray-500 font-medium">No vehicles support this service</p>
            <p className="text-gray-400 text-sm mt-1">
              Go to <Link href="/vehicles/types" className="text-blue-600 underline">Vehicle Types</Link> and enable this service for a vehicle
            </p>
          </div>
        ) : (
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm overflow-hidden">
            <table className="w-full text-sm">
              <thead>
                <tr className="bg-gray-50 border-b border-gray-100">
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Vehicle</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Active</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Base Fare</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Per KM</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Per Min</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Min Fare</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Commission</th>
                  {hasRoundTrip && <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Round trip</th>}
                  {hasToll && <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Toll / km</th>}
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Cancel fee</th>
                  <th className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">Edit</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-50">
                {tabVehicles.map(v => {
                  const row = getPricingRow(v._id)
                  const active = row?.isActive ?? false
                  return (
                    <tr key={v._id} className={`transition-colors ${active ? 'hover:bg-gray-50' : 'opacity-50 bg-gray-50/50'}`}>
                      {/* Vehicle image + name */}
                      <td className="px-4 py-3">
                        <div className="flex items-center gap-3">
                          <div className="w-12 h-9 rounded-lg bg-gray-50 border border-gray-100 flex items-center justify-center overflow-hidden flex-shrink-0">
                            {v.imageUrl
                              ? <img src={v.imageUrl} alt={v.name} className="w-full h-full object-contain p-0.5" />
                              : <Car className="w-5 h-5 text-gray-300" />
                            }
                          </div>
                          <span className="font-semibold text-gray-900">{v.name}</span>
                        </div>
                      </td>
                      {/* Toggle */}
                      <td className="px-4 py-3">
                        <button type="button" onClick={() => toggleVehicle(v._id)}
                          title={active ? 'Disable for this service' : 'Enable for this service'}
                          className="text-gray-400 hover:text-primary transition-colors">
                          {active
                            ? <ToggleRight className="w-8 h-8 text-green-500" />
                            : <ToggleLeft  className="w-8 h-8 text-gray-300" />
                          }
                        </button>
                      </td>
                      {/* Pricing */}
                      <td className="px-4 py-3 font-medium text-gray-800">₹{row?.baseFare ?? v.baseFare}</td>
                      <td className="px-4 py-3 text-gray-700">₹{row?.perKm ?? v.perKm}</td>
                      <td className="px-4 py-3 text-gray-700">₹{row?.perMin ?? v.perMin}</td>
                      <td className="px-4 py-3 text-gray-700">₹{row?.minFare ?? v.minFare}</td>
                      <td className="px-4 py-3">
                        <span className="px-2 py-1 bg-green-50 text-green-700 rounded-md text-xs font-semibold">{row?.commissionPercent ?? 20}%</span>
                      </td>
                      {hasRoundTrip && <td className="px-4 py-3 text-xs text-gray-700">{row ? roundTripSummary(row) : '—'}</td>}
                      {hasToll && <td className="px-4 py-3 text-gray-700">{row?.tollPerKm ? `₹${row.tollPerKm}` : <span className="text-gray-400">—</span>}</td>}
                      <td className="px-4 py-3 text-gray-700">
                        {row?.cancellationFee != null
                          ? rupees(row.cancellationFee)
                          : <span className="text-gray-400" title="This service's fee (Admin → Services)">{rupees(serviceFees[activeTab] || 0)}</span>}
                      </td>
                      {/* Edit */}
                      <td className="px-4 py-3">
                        <button type="button" title="Edit pricing" disabled={!active}
                          onClick={() => row && openEdit(row)}
                          className="p-1.5 hover:bg-blue-50 rounded-lg text-blue-600 disabled:opacity-30 disabled:cursor-not-allowed">
                          <Pencil className="w-4 h-4" />
                        </button>
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        )}

        {/* Helper text */}
        <p className="text-xs text-gray-400">
          Toggle vehicles ON to enable them for this service in this zone. Edit prices, then click <strong>Save All</strong>.
        </p>
      </div>

      {/* Edit modal */}
      {editRow && editForm && (
        <Modal title={`${editRow.vehicleTypeName} — ${TABS.find(t => t.key === editRow.service)?.label}`} onClose={() => setEditRow(null)}>
          <form onSubmit={saveEdit} className="space-y-4">
            <div className="grid grid-cols-2 gap-4">
              {[
                { id: 'p-base', label: editRow.service === 'outstation' ? 'One-Way Base Fare (₹)' : 'Base Fare (₹)', key: 'baseFare' },
                { id: 'p-km',   label: editRow.service === 'outstation' ? 'One-Way Per KM (₹)' : 'Per KM (₹)',    key: 'perKm' },
                { id: 'p-min',  label: 'Per Min (₹)',   key: 'perMin' },
                { id: 'p-mf',   label: 'Min Fare (₹)',  key: 'minFare' },
              ].map(f => (
                <div key={f.key}>
                  <label htmlFor={f.id} className="block text-sm font-medium text-gray-700 mb-1">{f.label}</label>
                  <input id={f.id} type="number" step="0.5"
                    value={editForm[f.key as keyof PricingRow] as number}
                    onChange={e => setEditForm({ ...editForm, [f.key]: +e.target.value })}
                    className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                </div>
              ))}
            </div>
            {/* Commission — admin profit % */}
            <div className="bg-green-50 border border-green-200 rounded-lg p-3">
              <label htmlFor="p-commission" className="block text-sm font-medium text-green-800 mb-1">
                Admin Commission (%) — your profit per ride
              </label>
              <input id="p-commission" type="number" step="1" min="0" max="100"
                value={editForm.commissionPercent}
                onChange={e => setEditForm({ ...editForm, commissionPercent: +e.target.value })}
                className="w-full border border-green-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-green-500" />
              <p className="text-xs text-green-600 mt-1">
                e.g. 20% on ₹100 fare → admin keeps ₹20, driver gets ₹80
              </p>
            </div>
            {/* Hire-a-driver: per-hour rate (the customer's car, priced by hours) */}
            {editRow.service === 'hire_driver' && (
              <div className="bg-indigo-50 border border-indigo-200 rounded-lg p-3">
                <label htmlFor="p-perhour" className="block text-sm font-medium text-indigo-800 mb-1">Per Hour Rate (₹) — driver pay per hour</label>
                <input id="p-perhour" type="number" step="10" min="0"
                  value={editForm.perHour || 0}
                  onChange={e => setEditForm({ ...editForm, perHour: +e.target.value })}
                  className="w-full border border-indigo-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-indigo-500" />
                <p className="text-xs text-indigo-700 mt-1">Fare = Base + (total hours × this rate). e.g. ₹150/hr × 4 hr = ₹600 + base.</p>
                <div className="mt-3">
                  <label htmlFor="p-hireret" className="block text-sm font-medium text-indigo-800 mb-1">One-Way Return Charge (₹) — driver's return</label>
                  <input id="p-hireret" type="number" step="10" min="0"
                    value={editForm.hireReturnCharge || 0}
                    onChange={e => setEditForm({ ...editForm, hireReturnCharge: +e.target.value })}
                    className="w-full border border-indigo-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-indigo-500" />
                  <p className="text-xs text-indigo-700 mt-1">Added only for One-Way trips (driver returns alone). Round-trip = ₹0.</p>
                </div>
                <p className="text-sm font-medium text-indigo-800 mt-4">Round trip rates (0 = same as one-way)</p>
                <div className="grid grid-cols-2 gap-3 mt-2">
                  <label className="block text-xs text-indigo-800">Round trip · per hour ₹
                    <input id="p-hire-rthr" type="number" step="10" min="0"
                      value={editForm.rtPerHour || 0}
                      onChange={e => setEditForm({ ...editForm, rtPerHour: +e.target.value })}
                      className="w-full border border-indigo-300 rounded-lg px-3 py-2 text-sm mt-1 focus:outline-none focus:ring-2 focus:ring-indigo-500" />
                  </label>
                  <label className="block text-xs text-indigo-800">Round trip · base fare ₹
                    <input id="p-hire-rtbase" type="number" step="10" min="0"
                      value={editForm.rtBaseFare || 0}
                      onChange={e => setEditForm({ ...editForm, rtBaseFare: +e.target.value })}
                      className="w-full border border-indigo-300 rounded-lg px-3 py-2 text-sm mt-1 focus:outline-none focus:ring-2 focus:ring-indigo-500" />
                  </label>
                </div>
                <p className="text-xs text-indigo-700 mt-1">
                  e.g. one-way ₹150/hr, round trip ₹120/hr. Riders see the rate for the trip type they pick; a booked ride keeps its rate.
                </p>
                <p className="text-sm font-medium text-indigo-800 mt-4">Extra charges added to the bill at the end (0 = none)</p>
                <div className="grid grid-cols-2 gap-3 mt-2">
                  {([
                    ['hireNightCharge', 'Night charge ₹ (once, if any time is 10 PM–6 AM)'],
                    ['hireOvertimePerHour', 'Extra hour ₹ (beyond booked hours; 0 = per-hour rate)'],
                    ['hireFoodPerDay', 'Food allowance ₹ per day (hires of 8+ hours)'],
                    ['hireOvernightCharge', 'Overnight stay ₹ per night (past midnight)'],
                  ] as const).map(([k, label]) => (
                    <label key={k} className="block text-xs text-indigo-800">{label}
                      <input type="number" step="10" min="0"
                        value={(editForm as any)[k] || 0}
                        onChange={e => setEditForm({ ...editForm, [k]: +e.target.value })}
                        className="w-full border border-indigo-300 rounded-lg px-3 py-2 text-sm mt-1 focus:outline-none focus:ring-2 focus:ring-indigo-500" />
                    </label>
                  ))}
                </div>
                <p className="text-xs text-indigo-700 mt-1">Riders see these before booking; the driver's bill adds them from the actual hours.</p>
              </div>
            )}
            {/* Delivery: per-kg weight charge (base + km already above) */}
            {editRow.service === 'delivery' && (
              <div className="bg-teal-50 border border-teal-200 rounded-lg p-3">
                <label htmlFor="p-perkg" className="block text-sm font-medium text-teal-800 mb-1">Per KG Rate (₹) — parcel weight charge</label>
                <input id="p-perkg" type="number" step="5" min="0"
                  value={editForm.perKg || 0}
                  onChange={e => setEditForm({ ...editForm, perKg: +e.target.value })}
                  className="w-full border border-teal-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-teal-500" />
                <p className="text-xs text-teal-700 mt-1">Fare = Base + (km × Per KM) + (weight × this). e.g. ₹40 base + 5km×₹6 + 3kg×₹10 = ₹100.</p>
              </div>
            )}
            {/* Outstation-only extras: only shown when editing an outstation pricing row */}
            {editRow.service === 'outstation' && (
              <div className="bg-orange-50 border border-orange-200 rounded-lg p-3 space-y-3">
                <p className="text-sm font-semibold text-orange-800">Outstation Pricing</p>
                <p className="text-xs text-orange-600">Base Fare + Per KM above are the <b>One-Way</b> rates. Set the hour charge + Round-Trip rates here.</p>
                <div>
                  <label htmlFor="p-owhr" className="block text-xs font-medium text-orange-800 mb-1">One-Way · Per Hour (₹) — time charge</label>
                  <input id="p-owhr" type="number" step="5" min="0"
                    value={editForm.outPerHour || 0}
                    onChange={e => setEditForm({ ...editForm, outPerHour: +e.target.value })}
                    className="w-full border border-orange-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                </div>
                <div className="grid grid-cols-3 gap-2 pt-1 border-t border-orange-200">
                  <div>
                    <label htmlFor="p-rtbase" className="block text-[10px] font-medium text-orange-800 mb-1">Round-Trip Base ₹</label>
                    <input id="p-rtbase" type="number" step="10" min="0" value={editForm.rtBaseFare || 0}
                      onChange={e => setEditForm({ ...editForm, rtBaseFare: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                  <div>
                    <label htmlFor="p-rtkm" className="block text-[10px] font-medium text-orange-800 mb-1">RT Per KM ₹</label>
                    <input id="p-rtkm" type="number" step="1" min="0" value={editForm.rtPerKm || 0}
                      onChange={e => setEditForm({ ...editForm, rtPerKm: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                  <div>
                    <label htmlFor="p-rthr" className="block text-[10px] font-medium text-orange-800 mb-1">RT Per Hr ₹</label>
                    <input id="p-rthr" type="number" step="5" min="0" value={editForm.rtPerHour || 0}
                      onChange={e => setEditForm({ ...editForm, rtPerHour: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                </div>
                <p className="text-[11px] text-orange-600">Round-Trip rates blank/0 → falls back to One-Way rates × distance(×2).</p>
                {/* Ola-style inclusions */}
                <div className="grid grid-cols-2 gap-2 pt-2 border-t border-orange-200">
                  <div>
                    <label htmlFor="p-kmlimit" className="block text-[10px] font-medium text-orange-800 mb-1">KM Limit / day</label>
                    <input id="p-kmlimit" type="number" step="10" min="0" value={editForm.kmLimitPerDay || 0}
                      onChange={e => setEditForm({ ...editForm, kmLimitPerDay: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                  <div>
                    <label htmlFor="p-extrakm" className="block text-[10px] font-medium text-orange-800 mb-1">Extra KM ₹</label>
                    <input id="p-extrakm" type="number" step="1" min="0" value={editForm.extraKmRate || 0}
                      onChange={e => setEditForm({ ...editForm, extraKmRate: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                  <div>
                    <label htmlFor="p-allow" className="block text-[10px] font-medium text-orange-800 mb-1">Driver Allowance ₹/day</label>
                    <input id="p-allow" type="number" step="50" min="0" value={editForm.driverAllowance || 0}
                      onChange={e => setEditForm({ ...editForm, driverAllowance: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                  <div>
                    <label htmlFor="p-gst" className="block text-[10px] font-medium text-orange-800 mb-1">GST %</label>
                    <input id="p-gst" type="number" step="1" min="0" max="28" value={editForm.gstPercent || 0}
                      onChange={e => setEditForm({ ...editForm, gstPercent: +e.target.value })}
                      className="w-full border border-orange-300 rounded-lg px-2 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  </div>
                </div>
                <p className="text-[11px] text-orange-600">KM Limit + Extra-KM + Allowance + GST show in the app inclusions sheet (Ola-style).</p>
                <div>
                  <label htmlFor="p-rtmin" className="block text-xs font-medium text-orange-800 mb-1">Round trip minimum KM / day</label>
                  <input id="p-rtmin" type="number" step="10" min="0" max="1000" value={editForm.rtMinKmPerDay || 0}
                    onChange={e => setEditForm({ ...editForm, rtMinKmPerDay: +e.target.value })}
                    className="w-full border border-orange-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  <p className="text-xs text-orange-700 mt-1">Like Rapido: a round trip is charged for at least this many km per day (days = departure to return date). e.g. 250 km/day, 2 days, 300 km driven = 500 km charged. 0 = off.</p>
                </div>
                <div>
                  <label htmlFor="p-night" className="block text-xs font-medium text-orange-800 mb-1">Night Halt (₹ per night) — round trip only</label>
                  <input id="p-night" type="number" step="50" min="0"
                    value={editForm.nightHaltCharge || 0}
                    onChange={e => setEditForm({ ...editForm, nightHaltCharge: +e.target.value })}
                    className="w-full border border-orange-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  <p className="text-xs text-orange-700 mt-1">Charged when round-trip is overnight. e.g. ₹400/night for driver lodging.</p>
                </div>
                <div>
                  <label htmlFor="p-empty" className="block text-xs font-medium text-orange-800 mb-1">Empty Return (% of fare) — one way only</label>
                  <input id="p-empty" type="number" step="5" min="0" max="100"
                    value={editForm.emptyReturnPercent || 0}
                    onChange={e => setEditForm({ ...editForm, emptyReturnPercent: +e.target.value })}
                    className="w-full border border-orange-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-orange-500" />
                  <p className="text-xs text-orange-700 mt-1">Added back when driver returns empty. e.g. 30% means ₹100 fare → ₹130 total.</p>
                </div>
              </div>
            )}
            {/* Toll per km (lib/toll): taxi, parcel, outstation */}
            {['taxi', 'delivery', 'outstation'].includes(editRow.service) && (
              <div className="bg-amber-50 border border-amber-200 rounded-lg p-3">
                <label htmlFor="p-toll" className="block text-sm font-medium text-amber-900 mb-1">Toll per km (₹) — added to the rider&apos;s bill</label>
                <input id="p-toll" type="number" step="0.1" min="0" max="20"
                  value={editForm.tollPerKm || 0}
                  onChange={e => setEditForm({ ...editForm, tollPerKm: +e.target.value })}
                  className="w-full border border-amber-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-amber-400" />
                <p className="text-xs text-amber-800 mt-1">
                  {editRow.service === 'outstation' ? 'Charged on the whole trip (round trip: both ways).' : 'Charged on the ride distance.'}{' '}
                  e.g. ₹1.5/km × 40 km = ₹60 toll. Riders see it in the fare and on the bill as &ldquo;Toll charges&rdquo;; no commission or GST on it — the driver gets all of it. 0 = no toll.
                </p>
              </div>
            )}
            {/* This vehicle's own cancellation fee in this zone (lib/cancel-fee) */}
            {editRow.service !== 'rental' && (
              <div className="bg-red-50 border border-red-200 rounded-lg p-3">
                <label htmlFor="p-cancelfee" className="block text-sm font-medium text-red-800 mb-1">Cancellation fee (₹) — this vehicle in this zone</label>
                <input id="p-cancelfee" type="number" step="1" min="0" max="5000"
                  value={editForm.cancellationFee ?? ''}
                  placeholder={`Blank = ${TABS.find(t => t.key === editRow.service)?.label} fee (${rupees(serviceFees[editRow.service] || 0)})`}
                  onChange={e => setEditForm({ ...editForm, cancellationFee: e.target.value === '' ? null : +e.target.value })}
                  className="w-full border border-red-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-red-400" />
                <p className="text-xs text-red-700 mt-1">
                  Charged when a rider cancels after the driver accepted. Leave blank to use the service&apos;s fee (Admin → Services); 0 = free to cancel.
                </p>
              </div>
            )}
            <div className="flex gap-3 pt-2">
              <button type="button" onClick={() => setEditRow(null)}
                className="flex-1 border border-gray-300 text-gray-700 rounded-lg py-2 text-sm font-medium hover:bg-gray-50">Cancel</button>
              <button type="submit"
                className="flex-1 bg-primary text-white rounded-lg py-2 text-sm font-medium hover:bg-primary-dark">Update</button>
            </div>
          </form>
        </Modal>
      )}

      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}

// Small labelled number input used in the rental package rows
function NumField({ label, value, onChange }: { label: string; value: number; onChange: (n: number) => void }) {
  return (
    <div>
      <label className="block text-[10px] font-medium text-gray-500 uppercase mb-1">{label}</label>
      <input type="number" step="1" min="0" value={value} title={label} placeholder={label}
        onChange={e => onChange(+e.target.value)}
        className="w-full border border-gray-300 rounded-lg px-2.5 py-1.5 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
    </div>
  )
}
