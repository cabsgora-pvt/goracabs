'use client'
import { useState } from 'react'

// phone → OTP → reason (+ wallet tick when there is a balance) → request.
// Talks only to /api/public/delete-account; the 15-minute step token it gets
// works for this page alone (it is not a login).
type Deletion = { processInDays: number; walletBalance: number; needsWalletAck: boolean; blockedReason: null | 'ACTIVE_RIDE' | 'DRIVER_DUES'; duesAmount?: number; declineReason?: string | null }

async function call(body: any) {
  const res = await fetch('/api/public/delete-account', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
  const data = await res.json().catch(() => ({}))
  return { ok: res.ok, status: res.status, data }
}

const inr = (n: number) => `₹${(Math.round(n * 100) / 100).toLocaleString('en-IN')}`

export function DeleteAccountForm({ days }: { days: number }) {
  const [step, setStep] = useState<'phone' | 'otp' | 'confirm' | 'done'>('phone')
  const [app, setApp] = useState<'rider' | 'driver'>('rider')
  const [phone, setPhone] = useState('')
  const [otp, setOtp] = useState('')
  const [token, setToken] = useState('')
  const [deletion, setDeletion] = useState<Deletion | null>(null)
  const [reasons, setReasons] = useState<string[]>([])
  const [reason, setReason] = useState('')
  const [note, setNote] = useState('')
  const [ack, setAck] = useState(false)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState('')
  const [info, setInfo] = useState('')

  const sendOtp = async () => {
    setBusy(true); setErr(''); setInfo('')
    const r = await call({ action: 'send-otp', phone, app })
    setBusy(false)
    if (!r.ok) return setErr(r.data?.error || 'Could not send the OTP')
    setInfo(r.data?.message || 'OTP sent'); setStep('otp')
  }
  const verify = async () => {
    setBusy(true); setErr('')
    const r = await call({ action: 'verify', phone, app, otp })
    setBusy(false)
    if (!r.ok) return setErr(r.data?.error || 'Could not verify the OTP')
    setToken(r.data.token); setDeletion(r.data.deletion); setReasons(r.data.reasons || [])
    if (r.data.pending) { setStep('done'); setInfo(`A deletion request is already pending. Your account will be deleted within ${r.data.deletion?.processInDays ?? days} days.`); return }
    setInfo(''); setStep('confirm')
  }
  const submit = async () => {
    setBusy(true); setErr('')
    const r = await call({ action: 'request', token, reason, note, walletAck: ack })
    setBusy(false)
    if (!r.ok) return setErr(r.data?.error || 'Could not submit the request')
    setStep('done')
    setInfo(`Request received. Your account will be deleted within ${r.data?.deletion?.processInDays ?? days} days. You can cancel it from the app before then.`)
  }

  const inp = 'w-full border border-gray-300 rounded-lg px-3 py-2 text-sm'
  const btn = 'px-5 py-2.5 bg-gora-ink hover:bg-black text-white rounded-xl text-sm font-semibold disabled:opacity-50'
  const needsAck = !!deletion?.needsWalletAck
  return (
    <section className="mt-8 border rounded-xl p-5 space-y-4 max-w-md" data-delete-form data-step={step}>
      {step === 'phone' && (<>
        <div className="flex gap-4 text-sm">
          <label className="flex items-center gap-2"><input type="radio" name="app" checked={app === 'rider'} onChange={() => setApp('rider')} /> Rider (Gora Cabs)</label>
          <label className="flex items-center gap-2"><input type="radio" name="app" checked={app === 'driver'} onChange={() => setApp('driver')} /> Driver (Gora Captain)</label>
        </div>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Mobile number</label>
          <input className={inp} inputMode="numeric" maxLength={13} value={phone} onChange={e => setPhone(e.target.value)} placeholder="10-digit mobile number" />
        </div>
        <button className={btn} disabled={busy || phone.replace(/\D/g, '').length < 10} onClick={sendOtp}>{busy ? 'Sending…' : 'Send OTP'}</button>
      </>)}
      {step === 'otp' && (<>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">OTP sent to {phone}</label>
          <input className={inp} inputMode="numeric" maxLength={6} value={otp} onChange={e => setOtp(e.target.value.replace(/\D/g, ''))} placeholder="6-digit OTP" autoComplete="one-time-code" />
        </div>
        <div className="flex gap-3">
          <button className={btn} disabled={busy || otp.length < 4} onClick={verify}>{busy ? 'Checking…' : 'Verify'}</button>
          <button className="text-sm text-gray-600 underline" onClick={() => { setStep('phone'); setOtp(''); setInfo('') }}>Change number</button>
        </div>
      </>)}
      {step === 'confirm' && deletion && (<>
        {deletion.declineReason && <p className="text-sm text-amber-800 bg-amber-50 rounded p-2">Your last request was declined: {deletion.declineReason}</p>}
        {deletion.blockedReason === 'ACTIVE_RIDE' && <p className="text-sm text-amber-800 bg-amber-50 rounded p-2">You have a ride in progress. Your request will be processed after it ends.</p>}
        {deletion.blockedReason === 'DRIVER_DUES' && <p className="text-sm text-amber-800 bg-amber-50 rounded p-2">Clear your dues of {inr(deletion.duesAmount || 0)} first; your request will be processed after that.</p>}
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Why are you leaving?</label>
          <select className={inp} value={reason} onChange={e => setReason(e.target.value)}>
            <option value="">Choose a reason</option>
            {reasons.map(r => <option key={r} value={r}>{r}</option>)}
          </select>
        </div>
        <div>
          <label className="block text-sm font-medium text-gray-700 mb-1">Anything else? (optional)</label>
          <textarea className={inp} rows={2} maxLength={500} value={note} onChange={e => setNote(e.target.value)} />
        </div>
        {needsAck && (
          <label className="flex items-start gap-2 text-sm text-gray-800" data-wallet-ack>
            <input type="checkbox" className="mt-1" checked={ack} onChange={e => setAck(e.target.checked)} />
            <span>I understand my wallet balance of <strong>{inr(deletion.walletBalance)}</strong> will be lost.</span>
          </label>
        )}
        <button className={`${btn} bg-red-700`} disabled={busy || !reason || (needsAck && !ack)} onClick={submit}>{busy ? 'Sending…' : 'Delete my account'}</button>
      </>)}
      {info && <p className="text-sm text-green-800" data-info>{info}</p>}
      {err && <p className="text-sm text-red-700" role="alert">{err}</p>}
    </section>
  )
}
