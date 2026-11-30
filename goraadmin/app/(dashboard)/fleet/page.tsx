'use client'
// Fleet owners: drivers assigned to an owner (admin driver page → Fleet owner)
// give the owner their agreed % of each ride's earning (lib/fleet). The owner's
// balance is what Gora owes them; record each payout here.
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Badge } from '@/components/ui/badge'
import { Modal } from '@/components/ui/modal'
import { Toast } from '@/components/ui/toast'
import { Plus, Wallet } from 'lucide-react'

const inp = 'w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500'
const fmt = (d?: string) => d ? new Date(d).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' }) : '—'

export default function FleetPage() {
  const [fleet, setFleet] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [showModal, setShowModal] = useState(false)
  const [form, setForm] = useState({ name: '', phone: '', email: '', commissionPercent: 20 })
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)
  const [acct, setAcct] = useState<{ owner: any; rows: any[] } | null>(null)
  const [pay, setPay] = useState({ amount: '', note: '' })

  const fetchFleet = () => {
    fetch('/api/fleet')
      .then(r => r.json())
      .then(d => { setFleet(d.fleet || []); setLoading(false) })
      .catch(() => setLoading(false))
  }

  useEffect(() => { fetchFleet() }, [])

  const handleAdd = async (e: React.FormEvent) => {
    e.preventDefault()
    const res = await fetch('/api/fleet', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(form) })
    if (res.ok) {
      fetchFleet()
      setShowModal(false)
      setForm({ name: '', phone: '', email: '', commissionPercent: 20 })
      setToast({ msg: 'Fleet owner added', type: 'success' })
    } else {
      const d = await res.json().catch(() => ({}))
      setToast({ msg: d.error || 'Failed to add', type: 'error' })
    }
  }

  const openAccount = async (id: string) => {
    const r = await fetch(`/api/fleet/${id}/ledger`).then(r => r.json()).catch(() => null)
    if (r?.owner) { setAcct(r); setPay({ amount: '', note: '' }) }
  }

  const recordPayout = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!acct) return
    const res = await fetch(`/api/fleet/${acct.owner._id}/ledger`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ amount: Number(pay.amount), note: pay.note }) })
    const d = await res.json().catch(() => ({}))
    if (!res.ok) { setToast({ msg: d.error || 'Could not record', type: 'error' }); return }
    setToast({ msg: `Payout recorded. Balance now ₹${d.balance}`, type: 'success' })
    await openAccount(acct.owner._id)
    fetchFleet()
  }

  return (
    <div>
      <Header title="Fleet Owners" />
      <div className="p-6 space-y-6">
        <PageHeader
          title="Fleet Owners"
          subtitle="Assign drivers to an owner on the driver's page. On each ride those drivers complete, the owner's commission % of the driver's earning (tips excluded) moves from the driver's wallet to the owner's balance. Record what you pay the owner under Account."
          action={
            <button type="button" onClick={() => setShowModal(true)}
              className="flex items-center gap-2 px-4 py-2 bg-primary text-white rounded-lg text-sm font-medium hover:bg-primary-dark">
              <Plus className="w-4 h-4" /> Add Fleet Owner
            </button>
          }
        />

        {loading ? (
          <div className="flex items-center justify-center py-12">
            <div className="w-6 h-6 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
          </div>
        ) : (
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="bg-gray-50 border-b border-gray-100">
                  {['Owner Name', 'Phone', 'Vehicles', 'Drivers', 'Commission %', 'Owed now', 'Paid so far', 'Status', ''].map(h => (
                    <th key={h} className="text-left text-xs font-semibold text-gray-500 uppercase px-4 py-3">{h}</th>
                  ))}
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-50">
                {fleet.map(f => (
                  <tr key={f._id} className="hover:bg-gray-50">
                    <td className="px-4 py-3">
                      <div className="flex items-center gap-3">
                        <div className="w-8 h-8 rounded-full bg-purple-100 flex items-center justify-center text-purple-700 font-semibold text-xs flex-shrink-0">
                          {f.name?.charAt(0) || '?'}
                        </div>
                        <div>
                          <span className="font-medium text-gray-800">{f.name}</span>
                          {f.email && <p className="text-xs text-gray-400">{f.email}</p>}
                        </div>
                      </div>
                    </td>
                    <td className="px-4 py-3 text-gray-600">{f.phone}</td>
                    <td className="px-4 py-3 font-semibold text-gray-800">{f.totalVehicles || 0}</td>
                    <td className="px-4 py-3 font-semibold text-gray-800">{f.totalDrivers || 0}</td>
                    <td className="px-4 py-3 font-semibold text-blue-700">{f.commissionPercent}%</td>
                    <td className="px-4 py-3 font-semibold text-gray-900">₹{f.balance || 0}</td>
                    <td className="px-4 py-3 text-gray-600">₹{f.totalPaid || 0}</td>
                    <td className="px-4 py-3"><Badge status={f.status} /></td>
                    <td className="px-4 py-3">
                      <button type="button" onClick={() => openAccount(f._id)} className="inline-flex items-center gap-1 text-blue-600 text-sm font-medium hover:text-blue-800">
                        <Wallet className="w-4 h-4" /> Account
                      </button>
                    </td>
                  </tr>
                ))}
                {fleet.length === 0 && (
                  <tr><td colSpan={9} className="text-center text-gray-400 py-12">No fleet owners yet</td></tr>
                )}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {showModal && (
        <Modal title="Add Fleet Owner" onClose={() => setShowModal(false)}>
          <form onSubmit={handleAdd} className="space-y-4">
            <div>
              <label htmlFor="foName" className="block text-sm font-medium text-gray-700 mb-1">Company / Owner Name *</label>
              <input id="foName" required value={form.name} onChange={e => setForm({ ...form, name: e.target.value })} className={inp} />
            </div>
            <div>
              <label htmlFor="foPhone" className="block text-sm font-medium text-gray-700 mb-1">Phone *</label>
              <input id="foPhone" required value={form.phone} onChange={e => setForm({ ...form, phone: e.target.value })} className={inp} />
            </div>
            <div>
              <label htmlFor="foEmail" className="block text-sm font-medium text-gray-700 mb-1">Email</label>
              <input id="foEmail" type="email" value={form.email} onChange={e => setForm({ ...form, email: e.target.value })} className={inp} />
            </div>
            <div>
              <label htmlFor="foCommission" className="block text-sm font-medium text-gray-700 mb-1">Commission % of the driver&apos;s earning *</label>
              <input id="foCommission" type="number" min="0" max="100" required value={form.commissionPercent}
                onChange={e => setForm({ ...form, commissionPercent: +e.target.value })} className={inp} />
              <p className="text-xs text-gray-500 mt-1">Taken from each ride of the drivers you assign to this owner (after Gora&apos;s commission; tips excluded).</p>
            </div>
            <div className="flex gap-3 pt-2">
              <button type="button" onClick={() => setShowModal(false)}
                className="flex-1 border border-gray-300 text-gray-700 rounded-lg py-2 text-sm font-medium hover:bg-gray-50">Cancel</button>
              <button type="submit"
                className="flex-1 bg-primary text-white rounded-lg py-2 text-sm font-medium hover:bg-primary-dark">Add</button>
            </div>
          </form>
        </Modal>
      )}

      {acct && (
        <Modal title={`${acct.owner.name} — account`} onClose={() => setAcct(null)} size="lg">
          <div className="space-y-4">
            <div className="grid grid-cols-3 gap-3 text-sm">
              <div className="bg-gray-50 rounded-lg p-3"><p className="text-xs text-gray-500">Owed now</p><p className="font-bold text-lg">₹{acct.owner.balance || 0}</p></div>
              <div className="bg-gray-50 rounded-lg p-3"><p className="text-xs text-gray-500">Earned in total</p><p className="font-bold text-lg">₹{acct.owner.totalEarned || 0}</p></div>
              <div className="bg-gray-50 rounded-lg p-3"><p className="text-xs text-gray-500">Paid in total</p><p className="font-bold text-lg">₹{acct.owner.totalPaid || 0}</p></div>
            </div>
            <form onSubmit={recordPayout} className="flex flex-wrap items-end gap-2 bg-blue-50 border border-blue-100 rounded-lg p-3">
              <label className="text-xs text-gray-600">Amount paid ₹
                <input type="number" min="1" max={acct.owner.balance || 0} required value={pay.amount} onChange={e => setPay({ ...pay, amount: e.target.value })} className={`${inp} w-32 mt-1`} />
              </label>
              <label className="text-xs text-gray-600 flex-1 min-w-[160px]">Note (UTR / method)
                <input value={pay.note} onChange={e => setPay({ ...pay, note: e.target.value })} className={`${inp} mt-1`} />
              </label>
              <button type="submit" disabled={!(acct.owner.balance > 0)} className="px-4 py-2 bg-primary text-white rounded-lg text-sm disabled:opacity-50">Record payout</button>
            </form>
            <div className="max-h-80 overflow-y-auto border rounded-lg">
              <table className="w-full text-sm">
                <thead><tr className="bg-gray-50 text-xs text-gray-500 uppercase"><th className="text-left px-3 py-2">When</th><th className="text-left px-3 py-2">What</th><th className="text-right px-3 py-2">₹</th></tr></thead>
                <tbody className="divide-y divide-gray-50">
                  {acct.rows.map((r: any) => (
                    <tr key={r._id}>
                      <td className="px-3 py-2 text-gray-500 whitespace-nowrap">{fmt(r.createdAt)}</td>
                      <td className="px-3 py-2">{r.type === 'payout'
                        ? <>Payout by Gora{r.note ? ` — ${r.note}` : ''}</>
                        : <>{r.percent}% of ₹{r.base} — {r.driverId?.name || 'driver'}</>}</td>
                      <td className={`px-3 py-2 text-right font-semibold ${r.type === 'payout' ? 'text-red-600' : 'text-green-700'}`}>{r.type === 'payout' ? '−' : '+'}₹{r.amount}</td>
                    </tr>
                  ))}
                  {acct.rows.length === 0 && <tr><td colSpan={3} className="text-center text-gray-400 py-6">Nothing yet</td></tr>}
                </tbody>
              </table>
            </div>
          </div>
        </Modal>
      )}

      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
