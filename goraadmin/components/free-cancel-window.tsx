'use client'
// settings.fares.freeCancelSeconds (lib/fares-policy): a rider who cancels
// within this many seconds after a driver accepted pays no cancellation fee.
// 0 = off. Saved through /api/settings (merged into the stored fares).
import { useEffect, useState } from 'react'

const MAX = 1800

export function FreeCancelWindow() {
  const [fares, setFares] = useState<any>(null)
  const [value, setValue] = useState('')
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')

  useEffect(() => {
    fetch('/api/settings').then(r => r.json()).then(s => {
      const f = s?.fares || {}
      setFares(f)
      setValue(String(Number(f.freeCancelSeconds) || 0))
    }).catch(() => { setFares({}); setValue('0') })
  }, [])

  const saved = Number(fares?.freeCancelSeconds) || 0
  const n = Number(value)
  const valid = value.trim() !== '' && Number.isInteger(n) && n >= 0 && n <= MAX

  const save = async () => {
    if (!fares || saving || !valid) return
    setSaving(true); setMsg('')
    try {
      const r = await fetch('/api/settings', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        // Only this value: the server merges it into the stored fares.
        body: JSON.stringify({ fares: { freeCancelSeconds: n } }),
      })
      const j = await r.json().catch(() => ({}))
      if (!r.ok) throw new Error(j.error || 'Could not save')
      const next = j.settings?.fares ?? { ...fares, freeCancelSeconds: n }
      setFares(next)
      setValue(String(Number(next.freeCancelSeconds) || 0))
      setMsg('Saved')
    } catch (e: any) {
      setMsg(e.message || 'Could not save')
    } finally {
      setSaving(false)
    }
  }

  return (
    <div className="rounded-xl border p-4 bg-white border-gray-200 flex flex-wrap items-end gap-4">
      <div className="flex-1 min-w-[240px]">
        <p className="font-semibold text-sm text-gray-900">
          Free cancel time after a driver accepts: {fares == null ? '…' : saved > 0 ? `${saved} seconds` : 'OFF'}
        </p>
        <p className="text-xs text-gray-600 mt-1">
          A rider who cancels within this many seconds after a driver accepted pays no cancellation fee. 0 = off.
          Cancelling is also always free when the driver is late (no location for 2 minutes, or 5 minutes past the
          pickup time promised at accept — 15 minutes when none was given).
        </p>
        {msg && <p className="text-xs mt-1 text-gray-700">{msg}</p>}
      </div>
      <label className="text-xs text-gray-600">
        Seconds (0–{MAX})
        <input type="number" min={0} max={MAX} step={1} value={value} onChange={e => setValue(e.target.value)}
          disabled={fares == null || saving}
          className="mt-1 block w-28 rounded-lg border border-gray-300 px-3 py-1.5 text-sm" />
      </label>
      <button type="button" onClick={save} disabled={fares == null || saving || !valid || n === saved}
        className="rounded-lg bg-gray-900 text-white text-sm px-4 py-2 disabled:opacity-50">
        {saving ? 'Saving…' : 'Save'}
      </button>
    </div>
  )
}
