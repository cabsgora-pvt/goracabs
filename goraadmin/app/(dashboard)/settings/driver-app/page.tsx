'use client'
import { useEffect, useState } from 'react'
import { DocumentTypesManager } from '@/components/document-types-manager'
import { AppVersionEditor } from '@/components/app-version-editor'
import { AppSupportEditor } from '@/components/app-support-editor'
import { DriverPlanModes } from '@/components/driver-plan-modes'
import { CaptainPassTerms } from '@/components/captain-pass-terms'
import { ConfirmDialog } from '@/components/ui/confirm-dialog'
import { saveSettingsSections } from '@/lib/save-settings'

const TABS = ['Captain Pass Plans', 'Registration Documents', 'Ringtones', 'Referral', 'Wallet Rules', 'Dispatch', 'Trip Safety', 'Support', 'App Version'] as const
const SERVICES = ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver']
const SERVICE_LABEL: Record<string, string> = {
  taxi: 'Taxi', rental: 'Rental', outstation: 'Outstation', delivery: 'Parcel', hire_driver: 'Hire Driver',
}

export default function DriverAppSettings() {
  const [tab, setTab] = useState<string>('Captain Pass Plans')
  const [plans, setPlans] = useState<any[]>([])
  const [editIdx, setEditIdx] = useState<number>(-1)
  const [settings, setSettings] = useState<any>(null)
  const [msg, setMsg] = useState('')
  const [msgErr, setMsgErr] = useState(false)
  const [busy, setBusy] = useState(false)
  // The saved plan waiting for a delete confirmation (index into plans).
  const [delIdx, setDelIdx] = useState<number | null>(null)

  useEffect(() => { load() }, [])
  async function load() {
    const [p, s] = await Promise.all([
      fetch('/api/subscription-plans').then(r => r.json()),
      fetch('/api/settings').then(r => r.json()),
    ])
    setPlans(p.plans || [])
    setSettings(s || {})
  }

  const flash = (m: string, err = false) => { setMsg(m); setMsgErr(err); setTimeout(() => setMsg(''), err ? 6000 : 2500) }
  // A failed request throws the server's message (e.g. a price out of range).
  const okJson = async (res: Response) => {
    const d = await res.json().catch(() => ({}))
    if (!res.ok) throw new Error(d?.error || 'Failed')
    return d
  }
  const inp = 'w-full border border-gray-300 rounded px-2 py-1.5 text-sm'

  // ── Plan helpers ──
  const updPlan = (i: number, field: string, val: any) =>
    setPlans(plans.map((p, x) => x === i ? { ...p, [field]: val } : p))

  const toggleService = (i: number, svc: string) => {
    const cur: string[] = plans[i].services || []
    const next = cur.includes(svc) ? cur.filter(s => s !== svc) : [...cur, svc]
    updPlan(i, 'services', next)
  }

  async function savePlan(i: number) {
    setBusy(true)
    const p = plans[i]
    const body = {
      name: p.name, price: Number(p.price) || 0, durationDays: Number(p.durationDays) || 30,
      description: p.description || '', benefits: p.benefits || [],
      commissionPercentWhileActive: Number(p.commissionPercentWhileActive) || 0,
      services: p.services || [], vehicleTypes: p.vehicleTypes || [],
      isActive: p.isActive !== false, sortOrder: Number(p.sortOrder) || 0,
    }
    try {
      if (p._id) await okJson(await fetch(`/api/subscription-plans/${p._id}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }))
      else await okJson(await fetch('/api/subscription-plans', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }))
      await load(); setEditIdx(-1); flash('Plan saved ✓')
    } catch (e: any) { flash(e?.message || 'Failed', true) }
    setBusy(false)
  }

  // A saved plan is deleted only after the confirmation dialog (delIdx).
  async function delPlan(i: number) {
    const p = plans[i]
    setEditIdx(-1)
    if (!p._id) { setPlans(plans.filter((_, x) => x !== i)); return }
    setBusy(true)
    try { await okJson(await fetch(`/api/subscription-plans/${p._id}`, { method: 'DELETE' })); await load(); flash('Plan deleted') }
    catch (e: any) { flash(e?.message || 'Failed', true) }
    setBusy(false)
    setDelIdx(null)
  }

  const addPlan = () => {
    setPlans([...plans, {
      name: 'New Plan', price: 0, durationDays: 30, description: '', benefits: [],
      commissionPercentWhileActive: 0, services: [], vehicleTypes: [], isActive: true, sortOrder: plans.length,
    }])
    setEditIdx(plans.length)
  }

  async function saveDriverApp(okMsg = 'Saved ✓') {
    setBusy(true)
    try {
      // Only the driverApp section (the server merges it into what is stored).
      await saveSettingsSections({ driverApp: { ...(settings?.driverApp || {}) } })
      flash(okMsg)
    } catch (e: any) { flash(e?.message || 'Failed', true) }
    setBusy(false)
  }

  // Trip-safety switches (lib/safety-settings): four small sections of their own.
  async function saveSafety() {
    setBusy(true)
    try {
      await saveSettingsSections({
        faceCheck: { ...(settings?.faceCheck || {}) },
        dispatch: { ...(settings?.dispatch || {}) },
        drivers: { ...(settings?.drivers || {}) },
        fraud: { ...(settings?.fraud || {}) },
        rideCheck: { ...(settings?.rideCheck || {}) },
      })
      flash('Trip safety saved ✓')
    } catch (e: any) { flash(e?.message || 'Failed', true) }
    setBusy(false)
  }
  const setSafety = (section: string, field: string, val: any) =>
    setSettings({ ...settings, [section]: { ...(settings?.[section] || {}), [field]: val } })

  const setDriverApp = (field: string, val: any) =>
    setSettings({ ...settings, driverApp: { ...(settings?.driverApp || {}), [field]: val } })

  const setRingtone = (service: string, url: string) =>
    setDriverApp('ringtones', { ...(settings?.driverApp?.ringtones || {}), [service]: url })

  const setReferral = (field: string, val: any) =>
    setDriverApp('referral', { ...(settings?.driverApp?.referral || {}), [field]: val })

  async function uploadRingtone(service: string, file: File) {
    setBusy(true)
    try {
      const fd = new FormData(); fd.append('file', file)
      const r = await fetch('/api/upload', { method: 'POST', body: fd }).then(r => r.json())
      if (r.url) { setRingtone(service, r.url); flash('Uploaded — click Save to apply') }
      else flash('Upload failed')
    } catch { flash('Upload failed') }
    setBusy(false)
  }

  if (!settings) return <div className="p-8 text-gray-500">Loading…</div>
  const da = settings.driverApp || {}

  return (
    <div className="p-6">
      <div className="flex items-center justify-between mb-5">
        <div>
          <h1 className="text-2xl font-bold">Driver App</h1>
          <p className="text-sm text-gray-500">Manage Captain Pass plans, registration documents and wallet rules.</p>
        </div>
        {msg && <span className={`text-sm font-semibold ${msgErr ? 'text-red-600' : 'text-green-600'}`} data-flash={msgErr ? 'error' : 'ok'}>{msg}</span>}
      </div>

      <div className="flex gap-6 items-start">
        {/* Left menu */}
        <div className="w-52 flex-shrink-0 bg-white border border-gray-100 rounded-xl p-2 sticky top-4">
          {TABS.map(t => (
            <button type="button" key={t} onClick={() => setTab(t)}
              className={`w-full text-left px-3 py-2.5 rounded-lg text-sm font-semibold mb-1 transition-colors ${tab === t ? 'bg-[#405189] text-white' : 'text-gray-600 hover:bg-gray-100'}`}>{t}</button>
          ))}
        </div>

        {/* Content */}
        <div className={`flex-1 ${tab === 'Registration Documents' ? 'min-w-0' : 'max-w-3xl'}`}>
          {tab === 'Captain Pass Plans' && (
            <div className="space-y-3">
              <DriverPlanModes />
              <CaptainPassTerms />
              {plans.map((p, i) => editIdx === i ? (
                /* ── Edit form ── */
                <div key={p._id || i} className="bg-white border-2 border-[#405189] rounded-xl p-4 space-y-2">
                  <div className="grid grid-cols-2 gap-2">
                    <div><label className="block text-xs text-gray-500 mb-1">Plan name</label>
                      <input className={inp} title="Plan name" placeholder="Weekly Pass" value={p.name || ''} onChange={e => updPlan(i, 'name', e.target.value)} /></div>
                    <div><label className="block text-xs text-gray-500 mb-1">Price (₹)</label>
                      <input className={inp} type="number" title="Price" placeholder="149" value={p.price ?? 0} onChange={e => updPlan(i, 'price', +e.target.value)} /></div>
                    <div><label className="block text-xs text-gray-500 mb-1">Duration (days)</label>
                      <input className={inp} type="number" title="Duration days" placeholder="7" value={p.durationDays ?? 30} onChange={e => updPlan(i, 'durationDays', +e.target.value)} /></div>
                    <div><label className="block text-xs text-gray-500 mb-1">Commission while active (%)</label>
                      <input className={inp} type="number" title="Commission while active" placeholder="0" value={p.commissionPercentWhileActive ?? 0} onChange={e => updPlan(i, 'commissionPercentWhileActive', +e.target.value)} /></div>
                  </div>
                  <div><label className="block text-xs text-gray-500 mb-1">Description</label>
                    <input className={inp} title="Description" placeholder="Short line shown to driver" value={p.description || ''} onChange={e => updPlan(i, 'description', e.target.value)} /></div>
                  <div><label className="block text-xs text-gray-500 mb-1">Benefits (one per line)</label>
                    <textarea className={inp} rows={3} title="Benefits" placeholder={'Zero commission\nUnlimited rides\nPriority support'}
                      value={(p.benefits || []).join('\n')} onChange={e => updPlan(i, 'benefits', e.target.value.split('\n').map(s => s.trim()).filter(Boolean))} /></div>
                  <div>
                    <label className="block text-xs text-gray-500 mb-1">Applies to services (none = all)</label>
                    <div className="flex flex-wrap gap-3">
                      {SERVICES.map(svc => (
                        <label key={svc} className="text-xs flex items-center gap-1 capitalize">
                          <input type="checkbox" checked={(p.services || []).includes(svc)} onChange={() => toggleService(i, svc)} /> {svc.replace('_', ' ')}
                        </label>
                      ))}
                    </div>
                  </div>
                  <div className="flex items-center justify-between pt-1">
                    <label className="text-xs flex items-center gap-1"><input type="checkbox" checked={p.isActive !== false} onChange={e => updPlan(i, 'isActive', e.target.checked)} /> Active</label>
                    <div className="flex gap-2">
                      <button type="button" onClick={() => { if (!p._id) delPlan(i); else setEditIdx(-1) }} className="px-4 py-1.5 rounded-lg text-sm font-semibold border border-gray-300 text-gray-600 hover:bg-gray-50">Cancel</button>
                      <button type="button" onClick={() => savePlan(i)} disabled={busy} className="bg-[#405189] text-white px-5 py-1.5 rounded-lg text-sm font-semibold disabled:opacity-50">{p._id ? 'Save' : 'Create'}</button>
                    </div>
                  </div>
                </div>
              ) : (
                /* ── Preview card (same look as the driver app) ── */
                <div key={p._id || i} className="bg-white border border-gray-100 rounded-xl p-4 shadow-sm">
                  <div className="flex items-start justify-between">
                    <div>
                      <div className="flex items-center gap-2">
                        <h3 className="font-extrabold text-gray-800 text-base">{p.name}</h3>
                        {p.isActive === false && <span className="text-[10px] bg-gray-100 text-gray-500 px-2 py-0.5 rounded-full font-semibold">INACTIVE</span>}
                      </div>
                      <p className="text-xs text-gray-500 mt-0.5">{p.durationDays} days • {(+p.commissionPercentWhileActive || 0) === 0 ? 'Zero commission' : `${p.commissionPercentWhileActive}% commission`}</p>
                    </div>
                    <div className="text-2xl font-black text-[#405189]">₹{p.price}</div>
                  </div>
                  {p.description && <p className="text-sm text-gray-500 mt-1">{p.description}</p>}
                  {(p.benefits || []).length > 0 && (
                    <ul className="mt-2 space-y-1">
                      {(p.benefits || []).map((b: string, bi: number) => (
                        <li key={bi} className="flex items-center gap-2 text-sm text-gray-700"><span className="text-green-600 font-bold">✓</span>{b}</li>
                      ))}
                    </ul>
                  )}
                  {(p.services || []).length > 0 && <p className="text-xs text-gray-400 mt-2">Services: {(p.services || []).join(', ')}</p>}
                  <div className="flex items-center justify-end gap-2 mt-3 pt-3 border-t border-gray-100">
                    <button type="button" onClick={() => setEditIdx(i)} className="px-4 py-1.5 rounded-lg text-sm font-semibold border border-[#405189] text-[#405189] hover:bg-[#405189]/5">✎ Edit</button>
                    <button type="button" onClick={() => setDelIdx(i)} data-del-plan={p._id} className="px-4 py-1.5 rounded-lg text-sm font-semibold border border-red-300 text-red-600 hover:bg-red-50">🗑 Delete</button>
                  </div>
                </div>
              ))}
              <button type="button" onClick={addPlan} className="text-sm font-semibold text-[#405189] border border-dashed border-[#405189] rounded-lg px-4 py-2 w-full hover:bg-[#405189]/5">+ Add Plan</button>
            </div>
          )}

          {tab === 'Ringtones' && (
            <div className="space-y-3 max-w-2xl">
              <p className="text-sm text-gray-500">Set a ringtone per service. It plays in the driver app when a request of that service arrives. (MP3 / WAV recommended)</p>
              {SERVICES.map(svc => {
                const url = settings?.driverApp?.ringtones?.[svc] || ''
                return (
                  <div key={svc} className="bg-white border rounded-xl p-4 flex items-center gap-3">
                    <div className="w-24 font-semibold text-gray-800 text-sm">{SERVICE_LABEL[svc]}</div>
                    <div className="flex-1 min-w-0">
                      {url
                        ? <audio controls src={url} className="w-full h-9">Audio</audio>
                        : <span className="text-xs text-gray-400">No ringtone (default sound)</span>}
                    </div>
                    <label className="cursor-pointer text-sm font-semibold text-[#405189] border border-[#405189] rounded-lg px-4 py-1.5 hover:bg-[#405189]/5 whitespace-nowrap">
                      Upload
                      <input type="file" accept="audio/*" className="hidden" title={`${SERVICE_LABEL[svc]} ringtone`}
                        onChange={e => { const f = e.target.files?.[0]; if (f) uploadRingtone(svc, f) }} />
                    </label>
                    {url && <button type="button" onClick={() => setRingtone(svc, '')} className="text-red-500 text-xs font-bold">Clear</button>}
                  </div>
                )
              })}
              <div className="flex justify-end pt-2">
                <button type="button" onClick={() => saveDriverApp('Ringtones saved ✓')} disabled={busy}
                  className="bg-[#405189] text-white px-6 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">Save</button>
              </div>
            </div>
          )}

          {tab === 'Referral' && (
            <div className="bg-white border rounded-xl p-5 space-y-4 max-w-md">
              <p className="text-sm text-gray-500">Rewards paid when a new driver signs up using another driver&apos;s referral code. Both get credited to their wallet.</p>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Referrer reward (₹)</label>
                <input className={inp} type="number" title="Referrer reward" placeholder="50"
                  value={(settings?.driverApp?.referral?.referrerReward) ?? 0}
                  onChange={e => setReferral('referrerReward', +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">Paid to the driver who <strong>shared</strong> the code (e.g. Yash).</p>
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">New driver reward (₹)</label>
                <input className={inp} type="number" title="New driver reward" placeholder="30"
                  value={(settings?.driverApp?.referral?.refereeReward) ?? 0}
                  onChange={e => setReferral('refereeReward', +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">Paid to the driver who <strong>joined</strong> using the code (e.g. Manoj).</p>
              </div>
              <div className="flex justify-end pt-2 border-t">
                <button type="button" onClick={() => saveDriverApp('Referral rewards saved ✓')} disabled={busy}
                  className="bg-[#405189] text-white px-6 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">Save</button>
              </div>
            </div>
          )}

          {tab === 'Registration Documents' && <DocumentTypesManager compact />}

          {tab === 'Wallet Rules' && (
            <div className="bg-white border rounded-xl p-5 space-y-4 max-w-md">
              <div className="flex items-center justify-between">
                <div>
                  <p className="font-medium text-gray-800">Block rides on low balance</p>
                  <p className="text-xs text-gray-500">Stop sending requests when a driver owes too much commission.</p>
                </div>
                <button type="button" title="Toggle low-balance block" aria-label="Toggle low-balance block"
                  onClick={() => setDriverApp('walletBlockEnabled', !(da.walletBlockEnabled !== false))}
                  className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${da.walletBlockEnabled !== false ? 'bg-[#405189]' : 'bg-gray-200'}`}>
                  <span className={`inline-block h-4 w-4 transform rounded-full bg-white shadow-sm transition-transform ${da.walletBlockEnabled !== false ? 'translate-x-6' : 'translate-x-1'}`} />
                </button>
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Max negative wallet allowed (₹)</label>
                <input className={inp} type="number" title="Max negative wallet" placeholder="500"
                  value={da.maxNegativeWallet ?? 500} onChange={e => setDriverApp('maxNegativeWallet', +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">Driver can owe up to this much (wallet goes to −₹{da.maxNegativeWallet ?? 500}). Beyond it, no rides until they recharge.</p>
              </div>
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Minimum withdrawal (₹)</label>
                <input className={inp} type="number" title="Minimum withdrawal" placeholder="100"
                  value={da.minWithdrawal ?? 100} onChange={e => setDriverApp('minWithdrawal', +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">Drivers can request withdrawals of at least this amount.</p>
              </div>
              <div className="flex justify-end pt-2 border-t">
                <button type="button" onClick={() => saveDriverApp('Wallet rules saved ✓')} disabled={busy}
                  className="bg-[#405189] text-white px-6 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">Save</button>
              </div>
            </div>
          )}
          {tab === 'Dispatch' && (
            <div className="bg-white border rounded-xl p-5 space-y-4 max-w-md">
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Max pickup time for instant rides (minutes)</label>
                <input className={inp} type="number" min={0} max={45} title="Max pickup ETA" placeholder="25"
                  value={da.maxPickupEtaMin ?? 0} onChange={e => setDriverApp('maxPickupEtaMin', +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">A driver further away than this (estimated drive time to the pickup) is not offered and cannot accept an instant ride. 5–45; 0 turns it off (the 15 km radius still applies).</p>
              </div>
              <div data-zone-ask>
                <label className="block text-sm font-medium text-gray-700 mb-1">Ask to switch zone after (minutes)</label>
                <input className={inp} type="number" min={0} max={240} title="Zone switch popup wait" placeholder="30"
                  value={da.zoneSwitchAskMin ?? 30} onChange={e => setDriverApp('zoneSwitchAskMin', +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">A driver who stays this long in another zone is asked “You are now in &lt;zone&gt;. Switch?”. Yes changes their city (an active Captain Pass ends — it works only in the city it was bought in). 10–240; 0 turns the question off. Drivers on automatic zone are moved without asking.</p>
              </div>
              {/* Go Home / destination mode (lib/go-home): settings.driverApp.goHome. */}
              <div className="pt-4 border-t space-y-3" data-go-home>
                <div className="flex items-center justify-between gap-4">
                  <div>
                    <p className="font-medium text-gray-800">Go Home mode</p>
                    <p className="text-xs text-gray-500">An online captain picks a place (their home, a searched place or a pin). While it is on they are offered only instant Taxi and Parcel rides whose drop takes them closer to it — at least 1.5 km and a quarter of the way closer. Rides booked for later, outstation, rental and hire are held back. It turns off by itself within 1 km of the place, after a ride that drops them within 2 km of it, or when the time limit is up.</p>
                  </div>
                  <button type="button" title="Go Home mode" aria-label="Go Home mode" data-switch="driverApp.goHome.enabled"
                    onClick={() => setDriverApp('goHome', { ...(da.goHome || {}), enabled: !(da.goHome?.enabled !== false) })}
                    className={`relative inline-flex h-6 w-11 flex-shrink-0 items-center rounded-full transition-colors ${da.goHome?.enabled !== false ? 'bg-[#405189]' : 'bg-gray-200'}`}>
                    <span className={`inline-block h-4 w-4 transform rounded-full bg-white shadow-sm transition-transform ${da.goHome?.enabled !== false ? 'translate-x-6' : 'translate-x-1'}`} />
                  </button>
                </div>
                <div className="grid grid-cols-2 gap-3">
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1">Uses per day</label>
                    <input className={inp} type="number" min={0} max={10} title="Go Home uses per day" placeholder="2"
                      value={da.goHome?.usesPerDay ?? 2} onChange={e => setDriverApp('goHome', { ...(da.goHome || {}), usesPerDay: e.target.value === '' ? '' : +e.target.value })} />
                    <p className="text-xs text-gray-500 mt-1">Per captain, per day (IST). 0–10; 0 turns it off.</p>
                  </div>
                  <div>
                    <label className="block text-sm font-medium text-gray-700 mb-1">Time limit (hours)</label>
                    <input className={inp} type="number" min={0.5} max={12} step={0.5} title="Go Home time limit" placeholder="2"
                      value={da.goHome?.maxHours ?? 2} onChange={e => setDriverApp('goHome', { ...(da.goHome || {}), maxHours: e.target.value === '' ? '' : +e.target.value })} />
                    <p className="text-xs text-gray-500 mt-1">One use lasts at most this long. 0.5–12.</p>
                  </div>
                </div>
              </div>
              <div className="flex justify-end pt-2 border-t">
                <button type="button" onClick={() => saveDriverApp('Dispatch rules saved ✓')} disabled={busy}
                  className="bg-[#405189] text-white px-6 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">Save</button>
              </div>
            </div>
          )}
          {tab === 'Trip Safety' && (
            <div className="bg-white border rounded-xl p-5 space-y-4 max-w-md" data-trip-safety>
              {([
                ['faceCheck', 'enforceAtStart', false, 'Face check before every trip start', 'On: no trip starts without a passed pickup face check, also from old driver apps. Off: only apps that run the pickup check need it.'],
                ['dispatch', 'redispatchOnDriverCancel', true, 'Find another driver when a driver cancels', 'A driver cancelling before the trip sends the ride back to dispatch instead of cancelling the rider’s booking (at most 3 times).'],
                ['dispatch', 'backToBack', false, 'Next ride during a trip (back-to-back)', 'A captain within 3 km of the drop of a taxi trip can get ONE more taxi request whose pickup is within 3 km of that drop. They drive it after the trip ends; the rider is told their captain is finishing a nearby trip.'],
                ['drivers', 'blockMockLocation', true, 'Block fake GPS', 'Location from a mock-location app is refused (it is always counted on the driver’s page).'],
                ['drivers', 'blockOnExpiredDocs', true, 'Block drivers with expired documents', 'A driver whose insurance or other dated document has expired cannot go online or get rides.'],
                ['fraud', 'deviceChecks', true, 'One referral / one-time coupon per phone', 'Refuses a referral or a once-per-rider coupon already used by another account on the same phone.'],
                ['rideCheck', 'enabled', true, 'RideCheck', 'During a taxi ride (and a one-way outstation trip), a long stop or the car going well away from the drop asks the rider “Is everything OK?” and the driver “Are you OK?”. A rider who does not answer in 5 minutes puts the ride in Needs review. It only asks — nothing is cancelled and no one is called.'],
              ] as [string, string, boolean, string, string][]).map(([sec, key, def, label, help]) => {
                const on = def ? settings?.[sec]?.[key] !== false : settings?.[sec]?.[key] === true
                return (
                  <div key={sec + key} className="flex items-center justify-between gap-4">
                    <div>
                      <p className="font-medium text-gray-800">{label}</p>
                      <p className="text-xs text-gray-500">{help}</p>
                    </div>
                    <button type="button" title={label} aria-label={label} data-switch={`${sec}.${key}`}
                      onClick={() => setSafety(sec, key, !on)}
                      className={`relative inline-flex h-6 w-11 flex-shrink-0 items-center rounded-full transition-colors ${on ? 'bg-[#405189]' : 'bg-gray-200'}`}>
                      <span className={`inline-block h-4 w-4 transform rounded-full bg-white shadow-sm transition-transform ${on ? 'translate-x-6' : 'translate-x-1'}`} />
                    </button>
                  </div>
                )
              })}
              <div>
                <label className="block text-sm font-medium text-gray-700 mb-1">Skip the pickup face check for (minutes)</label>
                <input className={inp} type="number" min={0} max={1440} title="Face check gap" placeholder="0"
                  value={settings?.faceCheck?.minGapMinutes ?? 0} onChange={e => setSafety('faceCheck', 'minGapMinutes', e.target.value === '' ? 0 : +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">A driver who passed a face check this recently is not asked again. 0 = ask at every pickup.</p>
              </div>
              <div data-ridecheck-minutes>
                <label className="block text-sm font-medium text-gray-700 mb-1">RideCheck: long stop after (minutes)</label>
                <input className={inp} type="number" min={3} max={30} title="RideCheck long stop minutes" placeholder="8"
                  value={settings?.rideCheck?.stopMinutes ?? 8} onChange={e => setSafety('rideCheck', 'stopMinutes', e.target.value === '' ? '' : +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">The car has not moved 150 m for this long while still more than 500 m from the drop (not while waiting at a booked stop). 3–30.</p>
              </div>
              <div data-cancel-limit>
                <label className="block text-sm font-medium text-gray-700 mb-1">Daily ride-cancel limit per driver</label>
                <input className={inp} type="number" min={0} max={50} title="Daily cancel limit" placeholder="0"
                  value={settings?.drivers?.maxCancelsPerDay ?? 0} onChange={e => setSafety('drivers', 'maxCancelsPerDay', e.target.value === '' ? 0 : +e.target.value)} />
                <p className="text-xs text-gray-500 mt-1">A driver who cancels this many rides in one day (IST) goes offline, gets no rides and cannot go online again until the next day. Raising the limit lifts the block. 1–50; 0 = no limit.</p>
              </div>
              <div className="flex justify-end pt-2 border-t">
                <button type="button" onClick={saveSafety} disabled={busy}
                  className="bg-[#405189] text-white px-6 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">Save</button>
              </div>
            </div>
          )}
          {tab === 'Support' && <AppSupportEditor app="driver" phoneHint="Drivers call this from Support, and from “Call Safety Team” in an emergency (112 is used while this is empty)." />}
          {tab === 'App Version' && <AppVersionEditor app="driver" />}
        </div>
      </div>
      {delIdx !== null && plans[delIdx] && (
        <ConfirmDialog title="Delete Captain Pass plan" confirmLabel="Delete plan"
          message={<>Delete the plan <strong>{plans[delIdx].name}</strong> (₹{Number(plans[delIdx].price) || 0})? Drivers can no longer buy it. Passes already bought keep running until they end.</>}
          onConfirm={() => delPlan(delIdx)} onClose={() => setDelIdx(null)} />
      )}
    </div>
  )
}
