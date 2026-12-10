'use client'
// One of the money switches in settings.fares (lib/fares-policy). All start
// OFF; turning one ON asks first, because it changes what riders pay.
import { useEffect, useState } from 'react'
import { ToggleLeft, ToggleRight } from 'lucide-react'

export function FaresSwitch({ field, title, description, confirmOn }: {
  field: 'surgeEnabled' | 'cancellationFeeFromWallet'
  title: string
  description: string
  /** Shown before turning it ON. */
  confirmOn: string
}) {
  const [fares, setFares] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')

  useEffect(() => {
    fetch('/api/settings').then(r => r.json()).then(s => setFares(s?.fares || {})).catch(() => setFares({}))
  }, [])

  const on = fares?.[field] === true

  const toggle = async () => {
    if (!fares || saving) return
    if (!on && !confirm(confirmOn)) return
    setSaving(true); setMsg('')
    const next = { ...fares, [field]: !on }
    try {
      // Only this switch: the server merges it into the stored fares, so a
      // value another control saved since this page loaded is kept.
      const r = await fetch('/api/settings', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ fares: { [field]: !on } }) })
      const j = await r.json().catch(() => ({}))
      if (!r.ok) throw new Error(j.error || 'Could not save')
      setFares(j.settings?.fares ?? next)
      setMsg(!on ? 'Turned ON' : 'Turned OFF')
    } catch (e: any) {
      setMsg(e.message || 'Could not save')
    } finally {
      setSaving(false)
    }
  }

  return (
    <div className={`rounded-xl border p-4 flex items-start gap-4 ${on ? 'bg-green-50 border-green-200' : 'bg-amber-50 border-amber-200'}`}>
      <div className="flex-1">
        <p className="font-semibold text-sm text-gray-900">{title}: {fares == null ? '…' : on ? 'ON' : 'OFF'}</p>
        <p className="text-xs text-gray-600 mt-1">{description}</p>
        {msg && <p className="text-xs mt-1 text-gray-700">{msg}</p>}
      </div>
      <button type="button" onClick={toggle} disabled={fares == null || saving} aria-label={`${title} ${on ? 'off' : 'on'}`}
        className="shrink-0 disabled:opacity-50">
        {on ? <ToggleRight className="w-10 h-10 text-green-600" /> : <ToggleLeft className="w-10 h-10 text-gray-400" />}
      </button>
    </div>
  )
}
