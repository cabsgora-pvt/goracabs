'use client'
// Driver incentives: "complete N rides / earn ₹N in a day/week/month → bonus".
// Drivers see their progress in the app; the bonus is paid to their wallet
// automatically the moment a ride takes them to the target (lib/incentives).
import { useEffect, useState } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Modal } from '@/components/ui/modal'
import { Toast } from '@/components/ui/toast'
import { Plus, Trash2, ToggleLeft, ToggleRight, Pencil } from 'lucide-react'

type Rule = {
  _id: string; title: string; description?: string; metric: 'rides' | 'earnings'; target: number
  period: 'day' | 'week' | 'month'; service?: string; vehicleTypeName?: string; zoneId?: string
  startHour?: number; endHour?: number; rewardAmount: number; isActive: boolean
  validFrom?: string | null; validTo?: string | null; payouts?: { count: number; total: number }
}

const SERVICES = [['', 'Any service'], ['taxi', 'Taxi'], ['rental', 'Rental'], ['outstation', 'Outstation'], ['delivery', 'Parcel'], ['hire_driver', 'Hire a driver']]
const empty = { title: '', description: '', metric: 'rides', target: 10, period: 'day', service: '', vehicleTypeName: '', zoneId: '', startHour: 0, endHour: 0, rewardAmount: 100, isActive: true, validFrom: '', validTo: '' }
const inp = 'w-full border border-gray-200 rounded-lg px-3 py-2 text-sm'
const day = (d?: string | null) => (d ? String(d).slice(0, 10) : '')

export default function IncentivesPage() {
  const [rules, setRules] = useState<Rule[]>([])
  const [zones, setZones] = useState<{ _id: string; name: string }[]>([])
  const [types, setTypes] = useState<{ name: string }[]>([])
  const [loading, setLoading] = useState(true)
  const [form, setForm] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  const load = () => fetch('/api/incentives').then(r => r.json()).then(d => { setRules(d.rules || []); setLoading(false) }).catch(() => setLoading(false))
  useEffect(() => {
    load()
    fetch('/api/zones').then(r => r.json()).then(d => setZones(d.zones || [])).catch(() => {})
    fetch('/api/vehicles/types').then(r => r.json()).then(d => setTypes(d.types || [])).catch(() => {})
  }, [])

  const save = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!form.title?.trim() || !(Number(form.target) > 0)) { setToast({ msg: 'Title and a target above 0 are required', type: 'error' }); return }
    setSaving(true)
    const body = { ...form, target: Number(form.target), rewardAmount: Number(form.rewardAmount), startHour: Number(form.startHour), endHour: Number(form.endHour), validFrom: form.validFrom || null, validTo: form.validTo || null }
    const res = await fetch(form._id ? `/api/incentives/${form._id}` : '/api/incentives', { method: form._id ? 'PUT' : 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
    setSaving(false)
    const j = await res.json().catch(() => ({}))
    if (res.ok) { setForm(null); load(); setToast({ msg: 'Incentive saved', type: 'success' }) }
    else setToast({ msg: j.error || 'Could not save', type: 'error' })
  }

  const toggle = async (r: Rule) => {
    const res = await fetch(`/api/incentives/${r._id}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ isActive: !r.isActive }) })
    if (res.ok) setRules(p => p.map(x => x._id === r._id ? { ...x, isActive: !r.isActive } : x))
  }
  const remove = async (r: Rule) => {
    if (!confirm(`Delete "${r.title}"? Bonuses already paid stay paid.`)) return
    const res = await fetch(`/api/incentives/${r._id}`, { method: 'DELETE' })
    if (res.ok) { load(); setToast({ msg: 'Incentive deleted', type: 'success' }) }
  }

  const describe = (r: Rule) => {
    const what = r.metric === 'earnings' ? `earn ₹${r.target}` : `complete ${r.target} rides`
    const per = r.period === 'day' ? 'a day' : r.period === 'week' ? 'a week (Mon–Sun)' : 'a month'
    const hours = (r.startHour || 0) !== (r.endHour || 0) ? `, ${r.startHour}:00–${r.endHour}:00` : ''
    const svc = r.service ? `, ${SERVICES.find(s => s[0] === r.service)?.[1]} only` : ''
    const veh = r.vehicleTypeName ? `, ${r.vehicleTypeName} only` : ''
    const zone = r.zoneId ? `, ${zones.find(z => z._id === r.zoneId)?.name || 'one zone'} only` : ''
    return `${what} in ${per}${hours}${svc}${veh}${zone} → ₹${r.rewardAmount} bonus`
  }

  return (
    <div>
      <Header title="Incentives" />
      <div className="p-6 space-y-6">
        <PageHeader
          title="Driver incentives"
          subtitle="Drivers see their progress in the app. The bonus goes to the driver's wallet automatically when a ride takes them to the target (once per day / week / month)."
          action={
            <button type="button" onClick={() => setForm({ ...empty })}
              className="flex items-center gap-2 px-4 py-2 bg-primary text-white rounded-lg text-sm font-medium hover:bg-primary-dark">
              <Plus className="w-4 h-4" /> Add incentive
            </button>
          }
        />
        {loading ? <div className="p-12 text-center text-gray-400">Loading…</div> : rules.length === 0 ? (
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-12 text-center text-gray-400">No incentives yet. Nothing is paid until you add one.</div>
        ) : (
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm divide-y divide-gray-100">
            {rules.map(r => (
              <div key={r._id} className="p-4 flex items-start gap-4">
                <div className="flex-1">
                  <p className="font-semibold text-gray-900 text-sm">{r.title} {!r.isActive && <span className="text-xs text-gray-400 font-normal">(off)</span>}</p>
                  <p className="text-xs text-gray-600 mt-0.5">{describe(r)}</p>
                  {(r.validFrom || r.validTo) && <p className="text-xs text-gray-500 mt-0.5">Valid {day(r.validFrom) || '…'} to {day(r.validTo) || '…'}</p>}
                  <p className="text-xs text-gray-500 mt-0.5">Paid so far: {r.payouts?.count || 0} bonuses · ₹{r.payouts?.total || 0}</p>
                </div>
                <button type="button" onClick={() => toggle(r)} aria-label="Switch on/off">{r.isActive ? <ToggleRight className="w-7 h-7 text-green-600" /> : <ToggleLeft className="w-7 h-7 text-gray-400" />}</button>
                <button type="button" onClick={() => setForm({ ...empty, ...r, validFrom: day(r.validFrom), validTo: day(r.validTo) })} aria-label="Edit"><Pencil className="w-4 h-4 text-gray-500" /></button>
                <button type="button" onClick={() => remove(r)} aria-label="Delete"><Trash2 className="w-4 h-4 text-red-500" /></button>
              </div>
            ))}
          </div>
        )}
      </div>

      {form && (
        <Modal title={form._id ? 'Edit incentive' : 'Add incentive'} onClose={() => setForm(null)}>
          <form onSubmit={save} className="space-y-3">
            <div><label className="block text-xs text-gray-500 mb-1">Title</label><input className={inp} value={form.title} onChange={e => setForm({ ...form, title: e.target.value })} placeholder="Weekend warrior" /></div>
            <div><label className="block text-xs text-gray-500 mb-1">Description (shown to drivers)</label><input className={inp} value={form.description} onChange={e => setForm({ ...form, description: e.target.value })} /></div>
            <div className="grid grid-cols-3 gap-2">
              <div><label className="block text-xs text-gray-500 mb-1">Count</label>
                <select className={inp} value={form.metric} onChange={e => setForm({ ...form, metric: e.target.value })}><option value="rides">Rides</option><option value="earnings">₹ earned</option></select></div>
              <div><label className="block text-xs text-gray-500 mb-1">Target</label><input className={inp} type="number" min={1} value={form.target} onChange={e => setForm({ ...form, target: e.target.value })} /></div>
              <div><label className="block text-xs text-gray-500 mb-1">Every</label>
                <select className={inp} value={form.period} onChange={e => setForm({ ...form, period: e.target.value })}><option value="day">Day</option><option value="week">Week</option><option value="month">Month</option></select></div>
            </div>
            <div><label className="block text-xs text-gray-500 mb-1">Bonus ₹ (paid to the wallet)</label><input className={inp} type="number" min={0} value={form.rewardAmount} onChange={e => setForm({ ...form, rewardAmount: e.target.value })} /></div>
            <div className="grid grid-cols-3 gap-2">
              <div><label className="block text-xs text-gray-500 mb-1">Service</label>
                <select className={inp} value={form.service} onChange={e => setForm({ ...form, service: e.target.value })}>{SERVICES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></div>
              <div><label className="block text-xs text-gray-500 mb-1">Vehicle</label>
                <select className={inp} value={form.vehicleTypeName} onChange={e => setForm({ ...form, vehicleTypeName: e.target.value })}><option value="">Any vehicle</option>{types.map(t => <option key={t.name} value={t.name}>{t.name}</option>)}</select></div>
              <div><label className="block text-xs text-gray-500 mb-1">Zone</label>
                <select className={inp} value={form.zoneId} onChange={e => setForm({ ...form, zoneId: e.target.value })}><option value="">Every zone</option>{zones.map(z => <option key={z._id} value={z._id}>{z.name}</option>)}</select></div>
            </div>
            <div className="grid grid-cols-2 gap-2">
              <div><label className="block text-xs text-gray-500 mb-1">Hours from (IST, 0–23)</label><input className={inp} type="number" min={0} max={23} value={form.startHour} onChange={e => setForm({ ...form, startHour: e.target.value })} /></div>
              <div><label className="block text-xs text-gray-500 mb-1">to (same = all day)</label><input className={inp} type="number" min={0} max={23} value={form.endHour} onChange={e => setForm({ ...form, endHour: e.target.value })} /></div>
            </div>
            <div className="grid grid-cols-2 gap-2">
              <div><label className="block text-xs text-gray-500 mb-1">Valid from (optional)</label><input className={inp} type="date" value={form.validFrom} onChange={e => setForm({ ...form, validFrom: e.target.value })} /></div>
              <div><label className="block text-xs text-gray-500 mb-1">Valid to (optional)</label><input className={inp} type="date" value={form.validTo} onChange={e => setForm({ ...form, validTo: e.target.value })} /></div>
            </div>
            <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={form.isActive} onChange={e => setForm({ ...form, isActive: e.target.checked })} /> On</label>
            <div className="flex justify-end gap-2 pt-2">
              <button type="button" onClick={() => setForm(null)} className="px-4 py-2 text-sm rounded-lg border border-gray-200">Cancel</button>
              <button type="submit" disabled={saving} className="px-4 py-2 text-sm rounded-lg bg-primary text-white disabled:opacity-50">{saving ? 'Saving…' : 'Save'}</button>
            </div>
          </form>
        </Modal>
      )}
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
