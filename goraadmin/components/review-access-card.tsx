'use client'
import { useEffect, useState } from 'react'

// Settings → General: store reviewer demo login (contract C8). Saving asks for
// the admin password (components/settings-password-guard, the route checks it
// too). The OTP is write-only: the server keeps a hash and never sends it back.
type RA = {
  enabled: boolean; expiresAt: string | null; expired: boolean; active: boolean
  riderPhones: string[]; driverPhones: string[]; otpSet: boolean; updatedBy?: string
}

const toDateInput = (v: string | null) => (v ? new Date(v).toISOString().slice(0, 10) : '')

export function ReviewAccessCard() {
  const [ra, setRa] = useState<RA | null>(null)
  const [enabled, setEnabled] = useState(false)
  const [expires, setExpires] = useState('')
  const [riders, setRiders] = useState('')
  const [drivers, setDrivers] = useState('')
  const [otp, setOtp] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)

  const load = (d: RA) => {
    setRa(d); setEnabled(d.enabled); setExpires(toDateInput(d.expiresAt))
    setRiders(d.riderPhones.join(', ')); setDrivers(d.driverPhones.join(', ')); setOtp('')
  }
  useEffect(() => {
    fetch('/api/settings/review-access').then(r => r.json()).then(d => { if (d && Array.isArray(d.riderPhones)) load(d) }).catch(() => {})
  }, [])

  const save = async () => {
    setBusy(true); setMsg(null)
    try {
      // End of the chosen day, India time.
      const expiresAt = expires ? new Date(`${expires}T23:59:59+05:30`).toISOString() : null
      const res = await fetch('/api/settings/review-access', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ enabled, expiresAt, riderPhones: riders, driverPhones: drivers, otp }),
      })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) throw new Error(d?.error || 'Could not save')
      load(d.reviewAccess)
      setMsg({ ok: true, text: 'Saved' })
    } catch (e: any) {
      setMsg({ ok: false, text: e?.message || 'Could not save' })
    } finally { setBusy(false) }
  }

  if (!ra) return null
  const status = ra.active ? 'ON' : ra.enabled && ra.expired ? 'EXPIRED' : 'OFF'
  return (
    <div data-review-access className="bg-white rounded-xl border border-gray-100 shadow-sm p-6 space-y-4">
      <div className="flex items-start justify-between gap-4">
        <div>
          <h3 className="text-sm font-semibold text-gray-800">App store reviewer login</h3>
          <p className="text-xs text-gray-500 mt-0.5 max-w-2xl">
            Google Play / App Store reviewers sign in with these numbers and the fixed OTP below. No SMS is sent.
            Their accounts are marked DEMO: they only see each other (never real riders or drivers), cannot pay or
            withdraw real money, skip face checks, and are left out of dashboards and finance. Turn it off after review.
          </p>
        </div>
        <span data-review-status={status} className={`px-2 py-0.5 rounded text-xs font-bold ${status === 'ON' ? 'bg-green-100 text-green-800' : status === 'EXPIRED' ? 'bg-amber-100 text-amber-800' : 'bg-gray-100 text-gray-600'}`}>{status}</span>
      </div>
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
        <label className="flex items-center gap-2 text-sm text-gray-700">
          <input type="checkbox" checked={enabled} onChange={e => setEnabled(e.target.checked)} /> Enabled
        </label>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Expires on (max 180 days)</label>
          <input type="date" value={expires} onChange={e => setExpires(e.target.value)}
            className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm" />
        </div>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Rider app numbers (comma separated)</label>
          <input value={riders} onChange={e => setRiders(e.target.value)} placeholder="9000000001"
            className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm" />
        </div>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Driver app numbers (comma separated)</label>
          <input value={drivers} onChange={e => setDrivers(e.target.value)} placeholder="9000000002"
            className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm" />
        </div>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Reviewer OTP (6 digits)</label>
          <input type="password" autoComplete="new-password" inputMode="numeric" maxLength={6} value={otp} onChange={e => setOtp(e.target.value.replace(/\D/g, ''))}
            placeholder={ra.otpSet ? 'Set — leave blank to keep it' : 'Not set'}
            className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm" />
          <p className="text-xs text-gray-500 mt-1">Stored only as a one-way hash and never shown again. Give it to the store in the review notes.</p>
        </div>
      </div>
      <div className="flex items-center justify-end gap-3">
        {msg && <span className={`text-sm ${msg.ok ? 'text-green-700' : 'text-red-600'}`}>{msg.text}</span>}
        <button type="button" onClick={save} disabled={busy}
          className="px-6 py-2 bg-primary text-white rounded-lg text-sm font-semibold disabled:opacity-60">
          {busy ? 'Saving...' : 'Save reviewer login'}
        </button>
      </div>
    </div>
  )
}
