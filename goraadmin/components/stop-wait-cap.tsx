'use client'
// settings.fares.stopWaitMaxMinutes (lib/fares-policy): the most waiting
// minutes billed for one stop of a multi-stop ride, after the free minutes.
// 0 = no limit (as before). Saved through /api/settings (merged into the
// stored fares).
import { useEffect, useState } from 'react'

const MAX = 240

export function StopWaitCap() {
  const [fares, setFares] = useState<any>(null)
  const [value, setValue] = useState('')
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')

  useEffect(() => {
    fetch('/api/settings').then(r => r.json()).then(s => {
      const f = s?.fares || {}
      setFares(f)
      setValue(String(Number(f.stopWaitMaxMinutes) || 0))
    }).catch(() => { setFares({}); setValue('0') })
  }, [])

  const saved = Number(fares?.stopWaitMaxMinutes) || 0
  const n = Number(value)
  const valid = value.trim() !== '' && Number.isInteger(n) && n >= 0 && n <= MAX

  const save = async () => {
    if (!fares || saving || !valid) return
    if (n > 0 && saved === 0 && !confirm(`Bill at most ${n} waiting minutes per stop? Riders pay less when a driver waits longer than that at a stop.`)) return
    setSaving(true); setMsg('')
    try {
      const r = await fetch('/api/settings', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        // Only this value: the server merges it into the stored fares.
        body: JSON.stringify({ fares: { stopWaitMaxMinutes: n } }),
      })
      const j = await r.json().catch(() => ({}))
      if (!r.ok) throw new Error(j.error || 'Could not save')
      const next = j.settings?.fares ?? { ...fares, stopWaitMaxMinutes: n }
      setFares(next)
      setValue(String(Number(next.stopWaitMaxMinutes) || 0))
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
          Most waiting billed per stop: {fares == null ? '…' : saved > 0 ? `${saved} minutes` : 'no limit'}
        </p>
        <p className="text-xs text-gray-600 mt-1">
          On a ride with stops, the first 5 minutes at each stop are free; after that the vehicle&apos;s waiting
          charge is added per minute. This caps the billed minutes for one stop. 0 = no limit.
        </p>
        {msg && <p className="text-xs mt-1 text-gray-700">{msg}</p>}
      </div>
      <label className="text-xs text-gray-600">
        Minutes (0–{MAX})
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
