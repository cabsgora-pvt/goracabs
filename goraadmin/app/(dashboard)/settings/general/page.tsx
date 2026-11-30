'use client'
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { FranchiseModeCard } from '@/components/franchise-mode'

export default function GeneralSettingsPage() {
  const [settings, setSettings] = useState<any>(null)
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  useEffect(() => {
    fetch('/api/settings')
      .then(r => r.json())
      .then(data => { setSettings(data); setLoading(false) })
      .catch(() => setLoading(false))
  }, [])

  const handleSave = async (e: React.FormEvent) => {
    e.preventDefault()
    setSaving(true)
    try {
      const res = await fetch('/api/settings', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(settings) })
      const data = await res.json().catch(() => ({}))
      if (!res.ok) throw new Error(data?.error || 'Failed to save settings')
      setToast({ msg: 'General settings saved!', type: 'success' })
    } catch (err: any) {
      setToast({ msg: err?.message || 'Failed to save settings', type: 'error' })
    } finally {
      setSaving(false)
    }
  }

  if (loading) return (
    <div>
      <Header title="General Settings" />
      <div className="p-6 flex items-center justify-center h-64">
        <div className="w-8 h-8 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
      </div>
    </div>
  )

  return (
    <div>
      <Header title="General Settings" />
      <div className="p-6 space-y-6">
        <PageHeader title="General Settings" subtitle="Configure basic app information" />

        <FranchiseModeCard />

        <form onSubmit={handleSave}>
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-6 space-y-5">
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-5">
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">App Name</label>
                <input value={settings?.general?.appName || ''}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, appName: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Country</label>
                <input value={settings?.general?.country || ''}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, country: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Currency</label>
                <input value={settings?.general?.currency || ''}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, currency: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Currency Symbol</label>
                <input value={settings?.general?.currencySymbol || ''}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, currencySymbol: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Timezone</label>
                <select value={settings?.general?.timezone || 'Asia/Kolkata'}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, timezone: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm bg-white focus:outline-none focus:ring-2 focus:ring-blue-500">
                  <option value="Asia/Kolkata">Asia/Kolkata (IST)</option>
                  <option value="Asia/Dubai">Asia/Dubai (GST)</option>
                  <option value="UTC">UTC</option>
                  <option value="America/New_York">America/New_York</option>
                </select>
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Support Email</label>
                <input type="email" value={settings?.general?.supportEmail || ''}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, supportEmail: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Support Phone</label>
                <input value={settings?.general?.supportPhone || ''}
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, supportPhone: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              {/* SOS escalation: every SOS alert is sent by SMS to these numbers. */}
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">SOS ops phones (comma separated)</label>
                <input value={settings?.support?.opsPhones ?? ''} placeholder="9876543210, 9123456789"
                  onChange={e => setSettings({ ...settings, support: { ...(settings.support || {}), opsPhones: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                <p className="text-xs text-gray-500 mt-1">Each SOS alert is texted to these numbers and to the person&apos;s own emergency contacts.</p>
              </div>
              {/* Shown on zone admin (franchise) subscription invoices. */}
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Company legal name (invoices)</label>
                <input value={settings?.general?.companyLegalName ?? ''} placeholder="Gora Cabs Pvt Ltd"
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, companyLegalName: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Company GSTIN (invoices)</label>
                <input value={settings?.general?.companyGstin ?? ''} placeholder="24ABCDE1234F1Z5"
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, companyGstin: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              {/* Rider ride invoices: fares are GST-inclusive; this only splits the total into taxable value + CGST/SGST. */}
              <div>
                <label htmlFor="rideGstPercent" className="block text-sm font-medium text-gray-700 mb-1">GST % included in ride fares</label>
                <input id="rideGstPercent" type="number" min={0} max={28} step="0.01" inputMode="decimal"
                  value={settings?.general?.rideGstPercent ?? ''} placeholder="5"
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, rideGstPercent: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                <p className="text-xs text-gray-500 mt-1">Invoice breakdown only — does not change fares. 0 prints &quot;Fare inclusive of all applicable taxes&quot;; blank uses 5%.</p>
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Company address (invoices)</label>
                <input value={settings?.general?.companyAddress ?? ''} placeholder=""
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, companyAddress: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">GST % on zone admin subscriptions (0 = none)</label>
                <input value={settings?.general?.invoiceGstPercent ?? ''} placeholder="18"
                  onChange={e => setSettings({ ...settings, general: { ...settings.general, invoiceGstPercent: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
              </div>
            </div>

            <div className="flex justify-end pt-2">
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
