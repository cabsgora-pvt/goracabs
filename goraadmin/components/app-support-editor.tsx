'use client'
// Support contacts an app shows (AppConfig.support). In the driver app the
// phone is also the "Call Safety Team" number (falls back to 112 when empty).
import { useEffect, useState } from 'react'

const inp = 'w-full border border-gray-200 rounded-lg px-3 py-2 text-sm'

export function AppSupportEditor({ app, phoneHint }: { app: 'user' | 'driver'; phoneHint: string }) {
  const [s, setS] = useState<any>(null)
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')

  useEffect(() => {
    fetch(`/api/app-config?app=${app}`).then(r => r.json()).then(r => setS(r.config?.support || {})).catch(() => setS({}))
  }, [app])

  const save = async () => {
    const phone = String(s.phone || '').replace(/[^\d+]/g, '')
    if (phone && !/^\+?\d{6,15}$/.test(phone)) { setMsg('Enter a valid phone number'); return }
    const email = String(s.email || '').trim()
    if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) { setMsg('Enter a valid email'); return }
    setSaving(true); setMsg('')
    try {
      const support = { ...s, phone, email, whatsapp: String(s.whatsapp || '').replace(/[^\d+]/g, '') }
      const r = await fetch('/api/app-config', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ app, support }) })
      const j = await r.json().catch(() => ({}))
      if (!r.ok) throw new Error(j.error || 'Could not save')
      setS(j.config?.support || support)
      setMsg('Saved')
    } catch (e: any) {
      setMsg(e.message || 'Could not save')
    } finally {
      setSaving(false)
    }
  }

  if (!s) return <p className="text-sm text-gray-400">Loading…</p>
  return (
    <div className="bg-white border rounded-xl p-4 space-y-3 max-w-md">
      <label className="block text-xs text-gray-500">Support phone
        <input className={inp} value={s.phone || ''} placeholder="98xxxxxxxx" onChange={e => setS({ ...s, phone: e.target.value })} />
        <span className="block mt-1">{phoneHint}</span>
      </label>
      <label className="block text-xs text-gray-500">WhatsApp number (optional)
        <input className={inp} value={s.whatsapp || ''} onChange={e => setS({ ...s, whatsapp: e.target.value })} />
      </label>
      <label className="block text-xs text-gray-500">Support email
        <input className={inp} value={s.email || ''} placeholder="support@goracabs.com" onChange={e => setS({ ...s, email: e.target.value })} />
      </label>
      <div className="flex items-center gap-3">
        <button type="button" onClick={save} disabled={saving} className="px-4 py-2 text-sm rounded-lg bg-[#405189] text-white disabled:opacity-50">{saving ? 'Saving…' : 'Save'}</button>
        {msg && <span className="text-xs text-gray-600">{msg}</span>}
      </div>
    </div>
  )
}
