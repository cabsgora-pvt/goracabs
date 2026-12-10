'use client'
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { CheckCircle } from 'lucide-react'
import { saveSettingsSections } from '@/lib/save-settings'

export default function MapsSettingsPage() {
  const [settings, setSettings] = useState<any>(null)
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [testing, setTesting] = useState(false)
  const [testResult, setTestResult] = useState('')
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  useEffect(() => {
    fetch('/api/settings').then(r => r.json()).then(data => { setSettings(data); setLoading(false) })
  }, [])

  const handleSave = async (e: React.FormEvent) => {
    e.preventDefault()
    setSaving(true)
    try {
      await saveSettingsSections({ maps: settings?.maps })
      setToast({ msg: 'Maps settings saved!', type: 'success' })
    } catch (err: any) {
      setToast({ msg: err?.message || 'Failed to save', type: 'error' })
    } finally {
      setSaving(false)
    }
  }

  // Asks Google for real (POST /api/settings/maps/test): the typed key, or the
  // saved one, against Geocoding, Directions and Places.
  const [testRows, setTestRows] = useState<{ api: string; ok: boolean; message: string }[]>([])
  const testKey = async () => {
    setTesting(true)
    setTestResult('')
    setTestRows([])
    try {
      const r = await fetch('/api/settings/maps/test', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ key: settings?.maps?.googleMapsApiKey || '' }) })
      const j = await r.json().catch(() => ({}))
      if (!r.ok) setTestResult(j.error || 'Test failed')
      else { setTestRows(j.results || []); setTestResult(j.ok ? 'All three APIs work with this key' : 'Some APIs are not working — see below') }
    } catch {
      setTestResult('Test failed')
    } finally {
      setTesting(false)
    }
  }

  const update = (path: string[], value: any) => {
    setSettings((prev: any) => {
      const copy = JSON.parse(JSON.stringify(prev))
      let obj = copy
      for (let i = 0; i < path.length - 1; i++) obj = obj[path[i]]
      obj[path[path.length - 1]] = value
      return copy
    })
  }

  if (loading) return (
    <div><Header title="Maps Settings" />
      <div className="p-6 flex items-center justify-center h-64">
        <div className="w-8 h-8 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
      </div>
    </div>
  )

  return (
    <div>
      <Header title="Maps Settings" />
      <div className="p-6 space-y-6">
        <PageHeader title="Maps & Location" subtitle="The Google Maps key the server uses for fares, routes and place search" />

        <form onSubmit={handleSave}>
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-6 space-y-5">
            <div>
              <label className="block text-sm font-medium text-gray-700 mb-1">Google Maps API Key</label>
              <input value={settings?.maps?.googleMapsApiKey || ''}
                onChange={e => update(['maps', 'googleMapsApiKey'], e.target.value)}
                placeholder="AIzaSy..."
                className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500 font-mono" />
            </div>

            <div>
              <label className="block text-sm font-medium text-gray-700 mb-1">Browser (Maps JavaScript) key</label>
              <input value={settings?.maps?.javascriptApiKey || ''} data-js-key
                onChange={e => update(['maps', 'javascriptApiKey'], e.target.value)}
                placeholder="AIzaSy..."
                className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500 font-mono" />
              <p className="text-xs text-gray-500 mt-1">Loads the maps in this panel, the zone panel and the public ride-tracking page. Restrict it in Google Cloud Console by HTTP referrer (your domain) — it is visible to browsers. Never put the server key here.</p>
            </div>

            <div className="flex items-center gap-4">
              <button type="button" onClick={testKey} disabled={testing}
                className="px-5 py-2 border border-blue-200 text-blue-600 rounded-lg text-sm font-medium hover:bg-blue-50 disabled:opacity-60">
                {testing ? 'Testing...' : 'Test API Key'}
              </button>
              {testResult && (
                <span className="flex items-center gap-1.5 text-sm text-gray-800 font-medium">
                  <CheckCircle className="w-4 h-4" /> {testResult}
                </span>
              )}
            </div>
            {testRows.length > 0 && (
              <ul className="text-sm space-y-1">
                {testRows.map(r => (
                  <li key={r.api} className={r.ok ? 'text-green-700' : 'text-red-600'}>{r.ok ? '✓' : '✗'} {r.api}: {r.message}</li>
                ))}
              </ul>
            )}

            <div className="flex justify-end pt-2 border-t border-gray-100">
              <button type="submit" disabled={saving}
                className="px-8 py-2.5 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-60">
                {saving ? 'Saving...' : 'Save Settings'}
              </button>
            </div>
          </div>
        </form>
      </div>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
