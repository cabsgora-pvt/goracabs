'use client'
import { useState, useEffect } from 'react'
import Link from 'next/link'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { ConfirmDialog } from '@/components/ui/confirm-dialog'
import { Pager } from '@/components/ui/pager'
import { LifeBuoy, Phone, MapPin } from 'lucide-react'

// Captain Help Center (batch D15): a captain stuck on the road (puncture,
// battery, fuel…) asks; captains nearby get a push and one goes to help.
// The fee per problem is set here and moves from the asker's wallet to the
// helper's when the asker confirms they got help. Default: all free.
const FILTERS = [
  { v: 'open', label: 'Waiting' }, { v: 'accepted', label: 'Helper on the way' },
  { v: 'done', label: 'Done' }, { v: 'cancelled', label: 'Cancelled' }, { v: 'expired', label: 'Expired' }, { v: '', label: 'All' },
]
const STATUS_STYLE: Record<string, string> = {
  open: 'bg-amber-50 text-amber-700', accepted: 'bg-blue-50 text-blue-700', done: 'bg-green-50 text-green-700',
  cancelled: 'bg-gray-100 text-gray-600', expired: 'bg-gray-100 text-gray-500',
}
const STATUS_TEXT: Record<string, string> = {
  open: 'Waiting', accepted: 'Helper on the way', done: 'Done', cancelled: 'Cancelled', expired: 'Expired',
}
const fmt = (d?: string) => d ? new Date(d).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' }) : ''

type Cfg = { enabled: boolean; radiusKm: number; fees: Record<string, number>; types: { key: string; label: string }[]; feeMax: number; radiusMax: number }

export default function DriverHelpPage() {
  const [filter, setFilter] = useState('open')
  const [page, setPage] = useState(1)
  const [rows, setRows] = useState<any[]>([])
  const [total, setTotal] = useState(0)
  const [limit, setLimit] = useState(30)
  const [counts, setCounts] = useState<Record<string, number>>({})
  const [cfg, setCfg] = useState<Cfg | null>(null)
  const [form, setForm] = useState<{ enabled: boolean; radiusKm: string; fees: Record<string, string> } | null>(null)
  const [saving, setSaving] = useState(false)
  const [acting, setActing] = useState<{ row: any; action: 'cancel' | 'complete' } | null>(null)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  const load = () => {
    const p = new URLSearchParams({ page: String(page) })
    if (filter) p.set('status', filter)
    fetch(`/api/driver-help?${p}`).then(r => r.json())
      .then(d => { setRows(d.requests || []); setTotal(d.total || 0); setLimit(d.limit || 30); setCounts(d.counts || {}) })
      .catch(() => {})
  }
  const loadCfg = () => {
    fetch('/api/driver-help/settings').then(r => r.json()).then((d: Cfg) => {
      if (!d || !Array.isArray(d.types)) return
      setCfg(d)
      setForm({
        enabled: !!d.enabled, radiusKm: String(d.radiusKm),
        fees: Object.fromEntries(d.types.map(t => [t.key, String(d.fees?.[t.key] ?? 0)])),
      })
    }).catch(() => {})
  }
  useEffect(() => { loadCfg() }, [])
  useEffect(() => {
    load()
    const t = setInterval(() => { if (document.visibilityState === 'visible') load() }, 15000)
    return () => clearInterval(t)
  }, [filter, page]) // eslint-disable-line react-hooks/exhaustive-deps

  const save = async () => {
    if (!form) return
    setSaving(true)
    try {
      const body = {
        enabled: form.enabled, radiusKm: Number(form.radiusKm),
        fees: Object.fromEntries(Object.entries(form.fees).map(([k, v]) => [k, v.trim() === '' ? 0 : Number(v)])),
      }
      const res = await fetch('/api/driver-help/settings', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { setToast({ msg: d.error || 'Could not save', type: 'error' }); return }
      setToast({ msg: 'Help Center settings saved', type: 'success' })
      loadCfg()
    } catch (e: any) {
      if (e?.message !== 'cancelled') setToast({ msg: 'Could not save', type: 'error' })
    } finally { setSaving(false) }
  }

  const act = async () => {
    if (!acting) return
    try {
      const res = await fetch(`/api/driver-help/${acting.row._id}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action: acting.action }) })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { setToast({ msg: d.error || 'Failed', type: 'error' }); return }
      setToast({ msg: acting.action === 'cancel' ? 'Request cancelled' : 'Marked as done', type: 'success' })
      load()
    } catch { /* password prompt cancelled */ } finally { setActing(null) }
  }

  const dirty = !!(cfg && form) && (
    form!.enabled !== cfg!.enabled || Number(form!.radiusKm) !== cfg!.radiusKm ||
    cfg!.types.some(t => Number(form!.fees[t.key] || 0) !== (cfg!.fees?.[t.key] ?? 0))
  )

  return (
    <div>
      <Header title="Captain Help Center" />
      <div className="p-6 space-y-6">
        <PageHeader title="Captain Help Center"
          subtitle="Captains stuck on the road ask for help; captains nearby get the request. The fee you set moves from the asking captain's wallet to the helper's when they confirm." />

        {/* Settings */}
        <div data-help-settings className="bg-white rounded-xl border border-gray-100 shadow-sm p-5 space-y-4">
          <div className="flex items-center gap-2">
            <LifeBuoy className="w-4 h-4 text-primary" />
            <h3 className="font-semibold text-gray-800">Settings</h3>
          </div>
          {!form || !cfg ? <p className="text-sm text-gray-400">Loading…</p> : (
            <>
              <div className="flex flex-wrap items-center gap-6">
                <label className="flex items-center gap-2 text-sm text-gray-700">
                  <input type="checkbox" data-help-enabled checked={form.enabled} onChange={e => setForm({ ...form, enabled: e.target.checked })} />
                  Help Center on (captains see it in the app)
                </label>
                <label className="flex items-center gap-2 text-sm text-gray-700">
                  Send to captains within
                  <input type="number" min={1} max={cfg.radiusMax} data-help-radius value={form.radiusKm}
                    onChange={e => setForm({ ...form, radiusKm: e.target.value })}
                    className="w-20 px-2 py-1 border border-gray-200 rounded-lg text-sm" />
                  km
                </label>
              </div>
              <div>
                <p className="text-sm font-medium text-gray-700 mb-2">Fee per problem (₹, paid by the asking captain to the helper — 0 = free)</p>
                <div className="grid grid-cols-2 md:grid-cols-3 gap-3">
                  {cfg.types.map(t => (
                    <label key={t.key} className="flex items-center justify-between gap-2 px-3 py-2 border border-gray-100 rounded-lg text-sm">
                      <span className="text-gray-700">{t.label}</span>
                      <input type="number" min={0} max={cfg.feeMax} data-help-fee={t.key} value={form.fees[t.key] ?? '0'}
                        onChange={e => setForm({ ...form, fees: { ...form.fees, [t.key]: e.target.value } })}
                        className="w-24 px-2 py-1 border border-gray-200 rounded-lg text-sm text-right" />
                    </label>
                  ))}
                </div>
                <p className="text-xs text-gray-400 mt-2">A request keeps the fee it was made with. The asking captain needs that much in their wallet to ask.</p>
              </div>
              <div className="flex justify-end">
                <button type="button" data-help-save disabled={!dirty || saving} onClick={save}
                  className="px-4 py-2 bg-primary text-white rounded-lg text-sm font-medium hover:bg-primary-dark disabled:opacity-50">
                  {saving ? 'Saving…' : 'Save'}
                </button>
              </div>
            </>
          )}
        </div>

        {/* Requests */}
        <div className="bg-white rounded-xl border border-gray-100 shadow-sm">
          <div className="px-5 py-3 border-b border-gray-100 flex flex-wrap items-center gap-2">
            {FILTERS.map(f => (
              <button key={f.v || 'all'} type="button" data-help-filter={f.v || 'all'}
                onClick={() => { setFilter(f.v); setPage(1) }}
                className={`px-3 py-1.5 rounded-lg text-xs font-medium ${filter === f.v ? 'bg-primary text-white' : 'bg-gray-50 text-gray-600 hover:bg-gray-100'}`}>
                {f.label}{f.v && counts[f.v] ? ` (${counts[f.v]})` : ''}
              </button>
            ))}
          </div>
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="bg-gray-50 text-gray-500 text-xs">
                <tr>
                  <th className="text-left px-4 py-2">Asked</th>
                  <th className="text-left px-4 py-2">Captain</th>
                  <th className="text-left px-4 py-2">Problem</th>
                  <th className="text-left px-4 py-2">Helper</th>
                  <th className="text-left px-4 py-2">Fee</th>
                  <th className="text-left px-4 py-2">Status</th>
                  <th className="px-4 py-2"></th>
                </tr>
              </thead>
              <tbody>
                {rows.length === 0 && (
                  <tr><td colSpan={7} className="px-4 py-8 text-center text-gray-400">No help requests here</td></tr>
                )}
                {rows.map(r => (
                  <tr key={r._id} data-help-row={r._id} className="border-t border-gray-50 align-top">
                    <td className="px-4 py-3 text-gray-500 whitespace-nowrap">{fmt(r.createdAt)}{r.isDemo && <span className="ml-1 text-[10px] text-purple-600">demo</span>}</td>
                    <td className="px-4 py-3">
                      <Link href={`/drivers/${r.driverId}`} className="font-medium text-gray-800 hover:text-primary">{r.askerName || 'Captain'}</Link>
                      {r.askerPhone && <p className="text-xs text-gray-500 flex items-center gap-1"><Phone className="w-3 h-3" />{r.askerPhone}</p>}
                    </td>
                    <td className="px-4 py-3">
                      <p className="text-gray-800">{r.label}</p>
                      {r.note && <p className="text-xs text-gray-500 max-w-[260px]">{r.note}</p>}
                      {r.lat != null && r.lng != null && (
                        <a href={`https://www.google.com/maps?q=${r.lat},${r.lng}`} target="_blank" rel="noreferrer"
                          className="text-xs text-primary flex items-center gap-1"><MapPin className="w-3 h-3" />Map</a>
                      )}
                    </td>
                    <td className="px-4 py-3">
                      {r.helperId ? (
                        <>
                          <Link href={`/drivers/${r.helperId}`} className="text-gray-800 hover:text-primary">{r.helperName || 'Captain'}</Link>
                          {r.helperPhone && <p className="text-xs text-gray-500">{r.helperPhone}</p>}
                        </>
                      ) : <span className="text-gray-400">—</span>}
                    </td>
                    <td className="px-4 py-3 whitespace-nowrap">
                      {r.fee > 0 ? <>₹{r.fee}{r.feePaid && <span className="ml-1 text-[11px] text-green-700">paid</span>}</> : <span className="text-gray-400">Free</span>}
                    </td>
                    <td className="px-4 py-3">
                      <span className={`px-2 py-0.5 rounded-full text-xs font-medium ${STATUS_STYLE[r.status] || ''}`}>{STATUS_TEXT[r.status] || r.status}</span>
                      {r.cancelledBy && <p className="text-[11px] text-gray-400 mt-1">by {r.cancelledBy}</p>}
                    </td>
                    <td className="px-4 py-3 text-right whitespace-nowrap space-x-2">
                      {r.status === 'accepted' && (
                        <button type="button" data-help-complete={r._id} onClick={() => setActing({ row: r, action: 'complete' })}
                          className="px-2.5 py-1 text-xs rounded-lg bg-green-600 text-white hover:bg-green-700">Mark done</button>
                      )}
                      {(r.status === 'open' || r.status === 'accepted') && (
                        <button type="button" data-help-cancel={r._id} onClick={() => setActing({ row: r, action: 'cancel' })}
                          className="px-2.5 py-1 text-xs rounded-lg border border-gray-200 text-gray-600 hover:bg-gray-50">Cancel</button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className="px-5 py-3 border-t border-gray-100">
            <Pager page={page} limit={limit} total={total} onPage={setPage} noun={['request', 'requests']} />
          </div>
        </div>
      </div>

      {acting && (
        <ConfirmDialog
          title={acting.action === 'cancel' ? 'Cancel help request' : 'Mark help as done'}
          confirmLabel={acting.action === 'cancel' ? 'Cancel request' : 'Mark done'}
          tone={acting.action === 'cancel' ? 'danger' : 'primary'}
          message={acting.action === 'cancel'
            ? <>Close <strong>{acting.row.label}</strong> from {acting.row.askerName || 'the captain'}? No money moves; both captains are told.</>
            : <>Confirm {acting.row.helperName || 'the helper'} helped {acting.row.askerName || 'the captain'}?{acting.row.fee > 0 && <> <strong>₹{acting.row.fee}</strong> moves from the asking captain&apos;s wallet to the helper&apos;s.</>}</>}
          onConfirm={act} onClose={() => setActing(null)} />
      )}
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
