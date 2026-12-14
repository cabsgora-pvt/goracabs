'use client'
import { useEffect, useState } from 'react'

// Force-update settings of one app, per platform (AppConfig.versions, contract
// C1), saved on their own so they can sit on any settings page. The apps read
// them from GET /api/app-config?app=… (versions.android is also sent as
// `version` for installed apps). An empty store link hides the store button.
type V = { latestVersion?: string; minVersion?: string; forceUpdate?: boolean; message?: string; storeUrl?: string }
type Vs = { android: V; ios: V }
const PLATFORMS: { key: keyof Vs; label: string; store: string }[] = [
  { key: 'android', label: 'Android', store: 'https://play.google.com/store/apps/details?id=…' },
  { key: 'ios', label: 'iOS', store: 'https://apps.apple.com/app/id…' },
]

export function AppVersionEditor({ app }: { app: 'user' | 'driver' }) {
  const [v, setV] = useState<Vs | null>(null)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  const [busy, setBusy] = useState(false)
  useEffect(() => {
    fetch(`/api/app-config?app=${app}`).then(r => r.json())
      .then(r => setV({ android: r.config?.versions?.android || r.config?.version || {}, ios: r.config?.versions?.ios || {} }))
      .catch(() => setV({ android: {}, ios: {} }))
  }, [app])
  async function save() {
    if (!v) return
    setBusy(true); setMsg(null)
    try {
      const r = await fetch('/api/app-config', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ app, versions: v }) }).then(r => r.json())
      if (r.config) { setV({ android: r.config.versions?.android || r.config.version || {}, ios: r.config.versions?.ios || {} }); setMsg({ ok: true, text: 'Saved ✓' }) }
      else setMsg({ ok: false, text: r.error || 'Failed' })
    } catch (e: any) { setMsg({ ok: false, text: e.message }) }
    setBusy(false)
  }
  if (!v) return <div className="text-sm text-gray-500">Loading…</div>
  const inp = 'w-full border border-gray-300 rounded px-2 py-1.5 text-sm'
  const set = (p: keyof Vs, k: keyof V, val: any) => setV({ ...v, [p]: { ...v[p], [k]: val } })
  return (
    <div data-version-editor={app} className="bg-white border rounded-xl p-4 space-y-3 max-w-3xl">
      <p className="text-xs text-gray-500">Apps below the minimum version must update before they can be used. With &quot;Force update&quot; on, anyone below the latest version must update. Each platform has its own versions and store link; with no store link the app shows no store button (and never a Play link on iPhone).</p>
      <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
        {PLATFORMS.map(({ key, label, store }) => (
          <div key={key} data-platform={key} className="border rounded-lg p-3 space-y-2">
            <h4 className="text-sm font-semibold text-gray-800">{label}</h4>
            {([['latestVersion', 'Latest version', '1.4.0'], ['minVersion', 'Minimum supported version', '1.3.0']] as const).map(([k, l, ph]) => (
              <div key={k}><label className="block text-xs font-medium text-gray-600 mb-1">{l}</label>
                <input className={inp} title={`${label} ${l}`} placeholder={ph} value={v[key][k] || ''} onChange={e => set(key, k, e.target.value)} /></div>
            ))}
            <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={!!v[key].forceUpdate} onChange={e => set(key, 'forceUpdate', e.target.checked)} /> Force update to the latest version</label>
            <div><label className="block text-xs font-medium text-gray-600 mb-1">Message</label>
              <input className={inp} title={`${label} message`} placeholder="A new version is available" value={v[key].message || ''} onChange={e => set(key, 'message', e.target.value)} /></div>
            <div><label className="block text-xs font-medium text-gray-600 mb-1">Store link (https://)</label>
              <input className={inp} title={`${label} store link`} placeholder={store} value={v[key].storeUrl || ''} onChange={e => set(key, 'storeUrl', e.target.value)} /></div>
          </div>
        ))}
      </div>
      <div className="flex items-center justify-end gap-3 pt-2 border-t">
        {msg && <span className={`text-sm font-semibold ${msg.ok ? 'text-green-600' : 'text-red-600'}`}>{msg.text}</span>}
        <button type="button" onClick={save} disabled={busy} className="bg-[#405189] text-white px-6 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">Save versions</button>
      </div>
    </div>
  )
}
