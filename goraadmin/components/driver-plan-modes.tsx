'use client'
// Captain Pass / commission modes (lib/driver-gates, /api/settings/driver-plans).
// Two switches; at least one stays on. Saving tells the affected drivers.
import { useEffect, useState } from 'react'

type Modes = { captainPass: boolean; commission: boolean }

const SCENARIO = (m: Modes) =>
  m.captainPass && !m.commission
    ? 'Only drivers with an active Captain Pass can go online and get rides. Drivers without one are taken offline and asked to buy a pass.'
    : m.captainPass && m.commission
      ? 'Every driver can go online. Pass holders pay their pass commission (usually 0%); everyone else pays the zone commission.'
      : 'Every driver can go online and pays the zone commission. Passes are paused: their holders are told commission is counted, and no new pass can be bought.'

export function DriverPlanModes() {
  const [saved, setSaved] = useState<Modes | null>(null)
  const [m, setM] = useState<Modes>({ captainPass: true, commission: true })
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ text: string; ok: boolean } | null>(null)

  useEffect(() => {
    fetch('/api/settings/driver-plans').then(r => r.json()).then(d => {
      if (typeof d?.captainPass === 'boolean') { setSaved(d); setM(d) }
    }).catch(() => {})
  }, [])

  const toggle = (k: keyof Modes) => {
    const next = { ...m, [k]: !m[k] }
    if (!next.captainPass && !next.commission) { setMsg({ text: 'Keep at least one on.', ok: false }); return }
    setMsg(null); setM(next)
  }

  const changed = !!saved && (saved.captainPass !== m.captainPass || saved.commission !== m.commission)

  async function save() {
    if (!changed) return
    if (!confirm(`Save: Captain Pass ${m.captainPass ? 'ON' : 'OFF'}, commission ${m.commission ? 'ON' : 'OFF'}?\n\n${SCENARIO(m)}\n\nAffected drivers get a notification in the app.`)) return
    setBusy(true); setMsg(null)
    try {
      const r = await fetch('/api/settings/driver-plans', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(m) })
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setMsg({ text: d.error || 'Could not save', ok: false }); return }
      setSaved({ captainPass: d.captainPass, commission: d.commission })
      setMsg({ text: `Saved. ${d.notified || 0} driver(s) notified${d.wentOffline ? `, ${d.wentOffline} taken offline` : ''}.`, ok: true })
    } finally { setBusy(false) }
  }

  const Switch = ({ k, label, sub }: { k: keyof Modes; label: string; sub: string }) => (
    <label className="flex items-start justify-between gap-4 py-3 cursor-pointer">
      <span>
        <span className="block text-sm font-bold text-gray-800">{label}</span>
        <span className="block text-xs text-gray-500 mt-0.5">{sub}</span>
      </span>
      <button type="button" role="switch" aria-checked={m[k]} aria-label={label} onClick={() => toggle(k)}
        className={`relative inline-flex h-6 w-11 shrink-0 items-center rounded-full transition-colors ${m[k] ? 'bg-[#405189]' : 'bg-gray-300'}`}>
        <span className={`inline-block h-4 w-4 rounded-full bg-white shadow transition-transform ${m[k] ? 'translate-x-6' : 'translate-x-1'}`} />
      </button>
    </label>
  )

  return (
    <div className="bg-white border rounded-xl p-4" data-driver-plan-modes>
      <h3 className="font-extrabold text-gray-800">How drivers pay Gora</h3>
      <p className="text-xs text-gray-500 mt-1">Switch on Captain Pass, commission, or both. At least one stays on.</p>
      <div className="divide-y mt-1">
        <Switch k="captainPass" label="Captain Pass" sub="Drivers can buy a pass; while it is active they pay the pass commission (usually 0%)." />
        <Switch k="commission" label="Commission" sub="Drivers without a pass can take rides and pay the zone commission on each one." />
      </div>
      <p className="text-xs bg-blue-50 border border-blue-100 text-blue-900 rounded-lg px-3 py-2 mt-2">{SCENARIO(m)}</p>
      <div className="flex items-center gap-3 mt-3">
        <button type="button" onClick={save} disabled={!changed || busy}
          className="bg-[#405189] text-white px-4 py-2 rounded-lg text-sm font-semibold disabled:opacity-40">{busy ? 'Saving…' : 'Save'}</button>
        {msg && <span className={`text-sm font-semibold ${msg.ok ? 'text-green-600' : 'text-red-600'}`}>{msg.text}</span>}
      </div>
    </div>
  )
}
