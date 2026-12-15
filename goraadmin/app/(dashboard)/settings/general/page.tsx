'use client'
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { FranchiseModeCard } from '@/components/franchise-mode'
import { saveSettingsSections } from '@/lib/save-settings'
import { ReviewAccessCard } from '@/components/review-access-card'
import { TwoFactorCard } from '@/components/two-factor-card'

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
      // Only this page's sections (general + the SOS ops contacts in support +
      // the account deletion delay).
      await saveSettingsSections({ general: settings?.general, support: settings?.support, accountDeletion: settings?.accountDeletion || {} })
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

        <TwoFactorCard />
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
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">SOS ops emails (comma separated, max 5)</label>
                <input data-field="opsEmails" value={settings?.support?.opsEmails ?? ''} placeholder="safety@example.com"
                  onChange={e => setSettings({ ...settings, support: { ...(settings.support || {}), opsEmails: e.target.value } })}
                  className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                <p className="text-xs text-gray-500 mt-1">Each SOS alert is also emailed here (needs Settings → Mail).</p>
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

            {/* Public pages (goracabs.com/privacy, /terms, /support, /delete-account). */}
            <div className="border-t border-gray-100 pt-5">
              <h3 className="text-sm font-semibold text-gray-800">Legal &amp; privacy (public pages)</h3>
              <p className="text-xs text-gray-500 mt-0.5">Company name and address above are printed on the Privacy Policy, Terms and Support pages. The grievance officer is required by the IT Rules 2021 — fill in a real person.</p>
              <div className="grid grid-cols-1 sm:grid-cols-3 gap-5 mt-4">
                {(['name', 'email', 'phone'] as const).map(k => (
                  <div key={k}>
                    <label className="block text-sm font-medium text-gray-700 mb-1">Grievance officer {k}</label>
                    <input data-field={`grievance-${k}`} value={settings?.general?.grievanceOfficer?.[k] ?? ''}
                      onChange={e => setSettings({ ...settings, general: { ...settings.general, grievanceOfficer: { ...(settings.general?.grievanceOfficer || {}), [k]: e.target.value } } })}
                      className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                  </div>
                ))}
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-1">Terms version (YYYY-MM-DD)</label>
                  <input value={settings?.general?.termsVersion ?? ''} placeholder="blank = built-in"
                    onChange={e => setSettings({ ...settings, general: { ...settings.general, termsVersion: e.target.value } })}
                    className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-1">Privacy version (YYYY-MM-DD)</label>
                  <input value={settings?.general?.privacyVersion ?? ''} placeholder="blank = built-in"
                    onChange={e => setSettings({ ...settings, general: { ...settings.general, privacyVersion: e.target.value } })}
                    className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                </div>
                <div>
                  <label className="block text-sm font-medium text-gray-700 mb-1">Delete accounts after (days)</label>
                  <input data-field="autoDays" type="number" min={1} max={30} value={settings?.accountDeletion?.autoDays ?? 7}
                    onChange={e => setSettings({ ...settings, accountDeletion: { ...(settings.accountDeletion || {}), autoDays: e.target.value } })}
                    className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" />
                </div>
              </div>
              <p className="text-xs text-gray-500 mt-2">A version only counts when it is later than the built-in text; set it after you change what the policy says. Deletion requests with no active ride and no driver dues are processed automatically after the days above (admins can approve earlier).</p>
            </div>

            <div className="flex justify-end pt-2">
              <button type="submit" disabled={saving}
                className="px-8 py-2.5 bg-primary text-white rounded-lg text-sm font-semibold hover:bg-primary-dark disabled:opacity-60">
                {saving ? 'Saving...' : 'Save Settings'}
              </button>
            </div>
          </div>
        </form>

        <ReviewAccessCard />
      </div>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
