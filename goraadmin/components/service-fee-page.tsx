'use client'
// A service's settings page. Fares are NOT set here: every fare comes from
// Zones → Pricing (per zone and vehicle). What a service has of its own is the
// cancellation fee (lib/cancel-fee) — the only field here.
import { useEffect, useState } from 'react'
import Link from 'next/link'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { ArrowRight } from 'lucide-react'

/** The cancellation fee form alone (also on the Rental page). */
export function ServiceFeeCard({ service }: { service: string }) {
  const [fee, setFee] = useState<number | ''>('')
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  useEffect(() => {
    fetch(`/api/services/${service}`).then(r => r.json())
      .then(d => { setFee(Number(d?.cancellationFee) || 0); setLoading(false) })
      .catch(() => setLoading(false))
  }, [service])

  const save = async (e: React.FormEvent) => {
    e.preventDefault()
    setSaving(true)
    const res = await fetch(`/api/services/${service}`, {
      method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ cancellationFee: Number(fee) || 0 }),
    })
    const j = await res.json().catch(() => ({}))
    setSaving(false)
    setToast(res.ok ? { msg: 'Cancellation fee saved', type: 'success' } : { msg: j.error || 'Could not save', type: 'error' })
  }

  return (
    <>
      <form onSubmit={save} className="bg-white rounded-xl border border-gray-100 shadow-sm p-6 max-w-md">
        <label htmlFor={`${service}-fee`} className="block text-sm font-medium text-gray-700 mb-1">Cancellation fee (₹)</label>
        <input id={`${service}-fee`} type="number" min={0} max={5000} step={1} disabled={loading}
          value={fee} onChange={e => setFee(e.target.value === '' ? '' : +e.target.value)}
          className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
        <p className="text-xs text-gray-500 mt-2">
          Charged only when a rider cancels after a driver has accepted. It is kept from an advance payment
          (outstation), or taken from the rider&apos;s wallet while “Cancellation fees from wallet” is ON on the
          Services page. The rider sees the exact amount before confirming.
        </p>
        <div className="mt-5 flex justify-end">
          <button type="submit" disabled={saving || loading}
            className="px-6 py-2 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-60">
            {saving ? 'Saving…' : 'Save'}
          </button>
        </div>
      </form>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </>
  )
}

export function ServiceFeePage({ service, label, faresNote }: { service: string; label: string; faresNote: string }) {
  return (
    <div>
      <Header title={label} />
      <div className="p-6 space-y-6">
        <PageHeader title={label} subtitle="Cancellation fee for this service" />
        <div className="bg-blue-50 border border-blue-200 rounded-xl p-4 text-sm text-blue-900">
          <p className="font-semibold">Fares are set per zone</p>
          <p className="mt-1">{faresNote}</p>
          <Link href="/zones" className="inline-flex items-center gap-1 mt-2 font-medium text-blue-700 hover:text-blue-900">
            Zones → Pricing <ArrowRight className="w-4 h-4" />
          </Link>
        </div>
        <ServiceFeeCard service={service} />
      </div>
    </div>
  )
}

const FEE_SERVICES = [
  { id: 'taxi', label: 'Taxi' },
  { id: 'rental', label: 'Rental' },
  { id: 'outstation', label: 'Outstation' },
  { id: 'delivery', label: 'Delivery' },
  { id: 'hire_driver', label: 'Hire a Driver' },
]

/**
 * Every service's per-service settings in one table (each is its own setting,
 * GET/PUT /api/services/:service): the rider's cancellation fee (a vehicle in
 * a zone can have its own in Zones → Pricing, which wins) and the minimum a
 * driver must keep in their wallet to take that service's rides
 * (lib/driver-gates; 0 = none).
 */
type Field = 'cancellationFee' | 'minDriverWallet'
const ROWS: { field: Field; label: string; hint: string; max: number }[] = [
  { field: 'cancellationFee', label: 'Rider cancellation fee', hint: 'Paid by a rider who cancels after a driver accepted.', max: 5000 },
  { field: 'minDriverWallet', label: 'Min driver wallet', hint: "A driver below this does not get this service's rides (0 = no minimum).", max: 10000 },
]

export function CancelFeesTable() {
  type Vals = Record<string, Record<Field, number | ''>>
  const [vals, setVals] = useState<Vals>({})
  const [saved, setSaved] = useState<Vals>({})
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  useEffect(() => {
    Promise.all(FEE_SERVICES.map(s =>
      fetch(`/api/services/${s.id}`).then(r => (r.ok ? r.json() : null))
        .then(d => [s.id, { cancellationFee: Number(d?.cancellationFee) || 0, minDriverWallet: Number(d?.minDriverWallet) || 0 }] as const)
        .catch(() => [s.id, { cancellationFee: 0, minDriverWallet: 0 }] as const),
    )).then(rows => { const m = Object.fromEntries(rows) as Vals; setVals(m); setSaved(m); setLoading(false) })
  }, [])

  // [service, changed fields] for every service with an edit.
  const changed = FEE_SERVICES.map(s => {
    const body: Partial<Record<Field, number>> = {}
    for (const r of ROWS) {
      const v = vals[s.id]?.[r.field]
      if (v !== '' && v !== undefined && Number(v) !== Number(saved[s.id]?.[r.field])) body[r.field] = Number(v)
    }
    return { s, body }
  }).filter(x => Object.keys(x.body).length)

  const save = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!changed.length) return
    setSaving(true)
    let error = ''
    const next: Vals = { ...saved }
    for (const { s, body } of changed) {
      const res = await fetch(`/api/services/${s.id}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      const j = await res.json().catch(() => ({}))
      if (res.ok) next[s.id] = { ...next[s.id], ...Object.fromEntries(Object.entries(body).map(([k, v]) => [k, Math.round(Number(v))])) } as any
      else { error = `${s.label}: ${j.error || 'could not save'}`; break }
    }
    setSaved(next)
    setSaving(false)
    setToast(error ? { msg: error, type: 'error' } : { msg: 'Saved', type: 'success' })
  }

  const set = (id: string, f: Field, v: number | '') => setVals({ ...vals, [id]: { ...(vals[id] || { cancellationFee: 0, minDriverWallet: 0 }), [f]: v } })

  return (
    <>
      <form onSubmit={save} className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
        <div className="flex items-start justify-between gap-4 flex-wrap">
          <div>
            <h3 className="font-semibold text-gray-900">Per-service fees and limits</h3>
            <p className="text-xs text-gray-500 mt-1 max-w-xl">
              The rider&apos;s cancellation fee (a vehicle can have its own in a zone: Zones → Pricing → edit a vehicle) and the
              minimum wallet a driver must keep to get that service&apos;s rides.
            </p>
          </div>
          <button type="submit" disabled={saving || loading || !changed.length}
            className="px-5 py-2 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-50">
            {saving ? 'Saving…' : changed.length ? `Save ${changed.length}` : 'Saved'}
          </button>
        </div>
        <div className="mt-4 overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr>
                <th className="text-left text-xs font-semibold text-gray-500 uppercase py-2 pr-3"></th>
                {FEE_SERVICES.map(s => <th key={s.id} className="text-left text-xs font-semibold text-gray-500 uppercase py-2 px-1">{s.label}</th>)}
              </tr>
            </thead>
            <tbody>
              {ROWS.map(r => (
                <tr key={r.field} data-row={r.field}>
                  <td className="py-2 pr-3 align-top">
                    <div className="font-medium text-gray-800">{r.label}</div>
                    <div className="text-[11px] text-gray-500 max-w-[220px]">{r.hint}</div>
                  </td>
                  {FEE_SERVICES.map(s => (
                    <td key={s.id} className="py-2 px-1 align-top">
                      <div className="relative">
                        <span className="absolute left-3 top-1/2 -translate-y-1/2 text-gray-400 text-sm">₹</span>
                        <input type="number" min={0} max={r.max} step={1} disabled={loading} aria-label={`${s.label} ${r.label}`}
                          value={vals[s.id]?.[r.field] ?? ''} onChange={e => set(s.id, r.field, e.target.value === '' ? '' : +e.target.value)}
                          className="w-full min-w-[90px] border border-gray-300 rounded-lg pl-7 pr-2 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                      </div>
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </form>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </>
  )
}
