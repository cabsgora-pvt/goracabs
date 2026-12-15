'use client'
// Settings → General: the signed-in admin's own two-step login
// (/api/admin/2fa, lib/totp). Turning it on: password → add the key to an
// authenticator app → enter its code → save the 10 recovery codes (shown once).
// Turning it off needs the password and a current code.
import { useEffect, useState } from 'react'
import { ShieldCheck, ShieldOff } from 'lucide-react'

type Status = { enabled: boolean; recoveryLeft: number }

export function TwoFactorCard() {
  const [st, setSt] = useState<Status | null>(null)
  const [setup, setSetup] = useState<{ secret: string; uri: string } | null>(null)
  const [codes, setCodes] = useState<string[] | null>(null)
  const [code, setCode] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState('')
  const [disabling, setDisabling] = useState(false)

  const load = () => fetch('/api/admin/2fa').then(r => r.json()).then(j => setSt({ enabled: !!j.enabled, recoveryLeft: Number(j.recoveryLeft) || 0 })).catch(() => setSt(null))
  useEffect(() => { load() }, [])

  const post = async (body: any) => {
    const r = await fetch('/api/admin/2fa', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
    const j = await r.json().catch(() => ({}))
    if (!r.ok) throw new Error(j.error || 'Could not save')
    return j
  }

  const begin = async () => {
    setBusy(true); setMsg('')
    try { const j = await post({ action: 'begin' }); setSetup({ secret: j.secret, uri: j.uri }); setCode('') }
    catch (e: any) { setMsg(e.message) } finally { setBusy(false) }
  }
  const confirmSetup = async () => {
    setBusy(true); setMsg('')
    try { const j = await post({ action: 'confirm', code: code.trim() }); setCodes(j.recoveryCodes || []); setSetup(null); setCode(''); load() }
    catch (e: any) { setMsg(e.message) } finally { setBusy(false) }
  }
  const disable = async () => {
    setBusy(true); setMsg('')
    try { await post({ action: 'disable', code: code.trim() }); setDisabling(false); setCode(''); setMsg('Two-step login is OFF'); load() }
    catch (e: any) { setMsg(e.message) } finally { setBusy(false) }
  }

  const grouped = (s: string) => s.replace(/(.{4})/g, '$1 ').trim()
  const input = (
    <input type="text" inputMode="numeric" autoComplete="one-time-code" value={code} onChange={e => setCode(e.target.value)}
      placeholder={disabling ? '6-digit code or recovery code' : '6-digit code'}
      className="w-48 rounded-lg border border-gray-300 px-3 py-1.5 text-sm tracking-widest" />
  )

  return (
    <div className={`rounded-xl border p-4 ${st?.enabled ? 'bg-green-50 border-green-200' : 'bg-white border-gray-200'}`}>
      <div className="flex items-start gap-3">
        {st?.enabled ? <ShieldCheck className="w-6 h-6 text-green-600 shrink-0" /> : <ShieldOff className="w-6 h-6 text-gray-400 shrink-0" />}
        <div className="flex-1">
          <p className="font-semibold text-sm text-gray-900">
            Two-step login for your account: {st == null ? '…' : st.enabled ? 'ON' : 'OFF'}
          </p>
          <p className="text-xs text-gray-600 mt-1">
            After your password, the panel also asks for a 6-digit code from an authenticator app on your phone
            (Google Authenticator, Microsoft Authenticator, Authy). Someone who learns your password still cannot sign in.
            {st?.enabled ? ` Recovery codes left: ${st.recoveryLeft}.` : ''}
          </p>

          {codes && (
            <div className="mt-3 rounded-lg border border-amber-300 bg-amber-50 p-3">
              <p className="text-xs font-semibold text-amber-900">Save these recovery codes now — they are shown only once.</p>
              <p className="text-xs text-amber-900 mt-1">Each one signs you in once if you lose your phone. Keep them somewhere safe (not on the same phone).</p>
              <div className="grid grid-cols-2 gap-1 mt-2 font-mono text-sm">{codes.map(c => <span key={c}>{c}</span>)}</div>
              <div className="flex gap-2 mt-2">
                <button type="button" onClick={() => navigator.clipboard?.writeText(codes.join('\n'))} className="rounded-lg border border-amber-400 px-3 py-1 text-xs">Copy</button>
                <button type="button" onClick={() => setCodes(null)} className="rounded-lg bg-gray-900 text-white px-3 py-1 text-xs">I saved them</button>
              </div>
            </div>
          )}

          {setup && (
            <div className="mt-3 space-y-2">
              <p className="text-xs text-gray-700">1. In your authenticator app choose <b>Add account → Enter a setup key</b>, name it “Gora Admin”, type this key (time based):</p>
              <p className="font-mono text-sm bg-gray-100 rounded px-3 py-2 select-all break-all">{grouped(setup.secret)}</p>
              <p className="text-xs text-gray-500">On a phone you can also <a href={setup.uri} className="underline">open it in the app</a>.</p>
              <p className="text-xs text-gray-700">2. Enter the 6-digit code the app now shows:</p>
              <div className="flex flex-wrap gap-2 items-center">
                {input}
                <button type="button" onClick={confirmSetup} disabled={busy || !/^\d{6}$/.test(code.trim())} className="rounded-lg bg-gray-900 text-white text-sm px-4 py-1.5 disabled:opacity-50">Turn ON</button>
                <button type="button" onClick={() => { setSetup(null); setCode('') }} className="text-xs text-gray-600 underline">Cancel</button>
              </div>
            </div>
          )}

          {disabling && (
            <div className="mt-3 flex flex-wrap gap-2 items-center">
              {input}
              <button type="button" onClick={disable} disabled={busy || !code.trim()} className="rounded-lg bg-red-600 text-white text-sm px-4 py-1.5 disabled:opacity-50">Turn OFF</button>
              <button type="button" onClick={() => { setDisabling(false); setCode('') }} className="text-xs text-gray-600 underline">Cancel</button>
            </div>
          )}

          {msg && <p className="text-xs mt-2 text-gray-700">{msg}</p>}
        </div>
        {st && !setup && !codes && !disabling && (
          st.enabled
            ? <button type="button" onClick={() => { setDisabling(true); setMsg('') }} className="shrink-0 rounded-lg border border-gray-300 text-sm px-3 py-1.5">Turn off</button>
            : <button type="button" onClick={begin} disabled={busy} className="shrink-0 rounded-lg bg-gray-900 text-white text-sm px-3 py-1.5 disabled:opacity-50">Turn on</button>
        )}
      </div>
    </div>
  )
}
