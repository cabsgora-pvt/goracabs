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
 * Every service's cancellation fee in one table (each is its own setting,
 * GET/PUT /api/services/:service). A vehicle in a zone can have its own fee
 * in Zones → Pricing, which wins over these.
 */
export function CancelFeesTable() {
  const [fees, setFees] = useState<Record<string, number | ''>>({})
  const [saved, setSaved] = useState<Record<string, number>>({})
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  useEffect(() => {
    Promise.all(FEE_SERVICES.map(s =>
      fetch(`/api/services/${s.id}`).then(r => (r.ok ? r.json() : null)).then(d => [s.id, Number(d?.cancellationFee) || 0] as const).catch(() => [s.id, 0] as const),
    )).then(rows => { const m = Object.fromEntries(rows); setFees(m); setSaved(m); setLoading(false) })
  }, [])

  const changed = FEE_SERVICES.filter(s => fees[s.id] !== '' && fees[s.id] !== undefined && Number(fees[s.id]) !== saved[s.id])

  const save = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!changed.length) return
    setSaving(true)
    const done: Record<string, number> = {}
    let error = ''
    for (const s of changed) {
      const res = await fetch(`/api/services/${s.id}`, {
        method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ cancellationFee: Number(fees[s.id]) || 0 }),
      })
      const j = await res.json().catch(() => ({}))
      if (res.ok) done[s.id] = Math.round(Number(fees[s.id]) || 0)
      else { error = `${s.label}: ${j.error || 'could not save'}`; break }
    }
    setSaved(prev => ({ ...prev, ...done }))
    setSaving(false)
    setToast(error ? { msg: error, type: 'error' } : { msg: 'Cancellation fees saved', type: 'success' })
  }

  return (
    <>
      <form onSubmit={save} className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
        <div className="flex items-start justify-between gap-4 flex-wrap">
          <div>
            <h3 className="font-semibold text-gray-900">Cancellation fee by service</h3>
            <p className="text-xs text-gray-500 mt-1 max-w-xl">
              What a rider pays for cancelling after a driver accepted, for each service. A vehicle can have its own fee in a zone
              (Zones → Pricing → edit a vehicle), which is used instead.
            </p>
          </div>
          <button type="submit" disabled={saving || loading || !changed.length}
            className="px-5 py-2 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-50">
            {saving ? 'Saving…' : changed.length ? `Save ${changed.length}` : 'Saved'}
          </button>
        </div>
        <div className="mt-4 grid grid-cols-2 sm:grid-cols-3 lg:grid-cols-5 gap-3">
          {FEE_SERVICES.map(s => (
            <label key={s.id} className="block text-sm text-gray-700">
              {s.label}
              <div className="relative mt-1">
                <span className="absolute left-3 top-1/2 -translate-y-1/2 text-gray-400 text-sm">₹</span>
                <input type="number" min={0} max={5000} step={1} disabled={loading} aria-label={`${s.label} cancellation fee`}
                  value={fees[s.id] ?? ''} onChange={e => setFees({ ...fees, [s.id]: e.target.value === '' ? '' : +e.target.value })}
                  className="w-full border border-gray-300 rounded-lg pl-7 pr-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
            </label>
          ))}
        </div>
      </form>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </>
  )
}
