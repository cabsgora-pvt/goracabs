'use client'
// Admin driver page: which fleet owner this driver drives for (Fleet Owners
// counts their drivers and vehicles from this).
import { useEffect, useState } from 'react'
import { Truck } from 'lucide-react'

export function DriverFleetSelect({ driverId, value, onSaved }: { driverId: string; value?: string | null; onSaved?: (v: string | null) => void }) {
  const [owners, setOwners] = useState<{ _id: string; name: string }[]>([])
  const [sel, setSel] = useState<string>(value ? String(value) : '')
  const [msg, setMsg] = useState('')

  useEffect(() => { fetch('/api/fleet').then(r => r.json()).then(d => setOwners(d.fleet || [])).catch(() => {}) }, [])
  useEffect(() => { setSel(value ? String(value) : '') }, [value])

  const save = async (v: string) => {
    setSel(v); setMsg('')
    const r = await fetch(`/api/drivers/${driverId}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ fleetOwnerId: v || null }) })
    const j = await r.json().catch(() => ({}))
    if (r.ok) { setMsg('Saved'); onSaved?.(v || null) } else setMsg(j.error || 'Could not save')
  }

  return (
    <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
      <h3 className="font-semibold text-gray-800 mb-3 flex items-center gap-2"><Truck className="w-4 h-4" /> Fleet owner</h3>
      <select value={sel} onChange={e => save(e.target.value)} aria-label="Fleet owner"
        className="w-full border border-gray-200 rounded-lg px-3 py-2 text-sm bg-white">
        <option value="">None (independent driver)</option>
        {owners.map(o => <option key={o._id} value={o._id}>{o.name}</option>)}
      </select>
      {msg && <p className="text-xs text-gray-600 mt-2">{msg}</p>}
    </div>
  )
}
