'use client'
// Captain Pass GST and terms & conditions (lib/captain-pass,
// /api/settings/captain-pass). GST is added on top of every pass price —
// a money change, so it is 0 (off) until set here, with the admin password.
import { useEffect, useState } from 'react'

type PassSettings = { gstPercent: number; terms: string[] }

// What the driver app shows when no own terms are saved (its built-in list,
// gora_driver captainPassTerms; the GST line only when GST is on).
export const BUILT_IN_TERMS = (gst: number) => [
  ...(gst > 0 ? [`GST of ${gst}% is added to the pass price.`] : []),
  'Once bought, a pass cannot be refunded.',
  'Without an active pass, the normal commission is taken on every ride. (When only Captain Pass is on: you get ride requests only while your pass is active.)',
  'A pass works only on the services written on it.',
  'Every pass has an expiry date and stops working after it.',
  'A pass bought while another is active starts after the current one ends.',
]

const money = (n: number) => (Number.isInteger(n) ? String(n) : n.toFixed(2))

export function CaptainPassTerms() {
  const [saved, setSaved] = useState<PassSettings | null>(null)
  const [gst, setGst] = useState('0')
  const [terms, setTerms] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ text: string; ok: boolean } | null>(null)

  useEffect(() => {
    fetch('/api/settings/captain-pass').then(r => r.json()).then(d => {
      if (typeof d?.gstPercent === 'number') {
        setSaved(d); setGst(String(d.gstPercent)); setTerms((d.terms || []).join('\n'))
      }
    }).catch(() => {})
  }, [])

  const g = Number(gst)
  const gstOk = gst.trim() !== '' && Number.isFinite(g) && g >= 0 && g <= 28
  const list = terms.split('\n').map(s => s.trim()).filter(Boolean)
  const changed = !!saved && (saved.gstPercent !== g || saved.terms.join('\n') !== list.join('\n'))
  const example = 149
  const exGst = gstOk ? Math.round(example * g) / 100 : 0

  async function save() {
    if (!changed || !gstOk) return
    const gstChanged = saved!.gstPercent !== g
    if (gstChanged && !confirm(
      g > 0
        ? `Add ${g}% GST on every Captain Pass?\n\nDrivers will pay the price + GST (a ₹${example} pass costs ₹${money(example + exGst)}). Passes already bought are not changed.`
        : 'Remove GST from Captain Pass? Drivers will pay the plan price only.')) return
    setBusy(true); setMsg(null)
    try {
      const r = await fetch('/api/settings/captain-pass', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ gstPercent: g, terms: list }) })
      const d = await r.json().catch(() => ({}))
      if (!r.ok) { setMsg({ text: d.error || 'Could not save', ok: false }); return }
      setSaved(d); setGst(String(d.gstPercent)); setTerms((d.terms || []).join('\n'))
      setMsg({ text: 'Saved ✓', ok: true })
    } finally { setBusy(false) }
  }

  const shown = list.length ? list : BUILT_IN_TERMS(gstOk ? g : 0)

  return (
    <div className="bg-white border rounded-xl p-4" data-captain-pass-terms>
      <h3 className="font-extrabold text-gray-800">Captain Pass: GST & terms</h3>
      <p className="text-xs text-gray-500 mt-1">Drivers see these terms and the price breakdown before they pay for a pass.</p>

      <div className="mt-3 grid grid-cols-1 sm:grid-cols-2 gap-3 items-start">
        <div>
          <label className="block text-xs text-gray-500 mb-1">GST on pass price (%) — 0 = no GST</label>
          <input className="w-full border border-gray-300 rounded px-2 py-1.5 text-sm" type="number" min={0} max={28} step="0.01"
            title="GST on Captain Pass" placeholder="0" value={gst} onChange={e => setGst(e.target.value)} />
          {!gstOk && <p className="text-xs text-red-600 mt-1">Enter a number from 0 to 28.</p>}
        </div>
        <p className="text-xs bg-blue-50 border border-blue-100 text-blue-900 rounded-lg px-3 py-2">
          {gstOk && g > 0
            ? <>A ₹{example} pass: driver pays <b>₹{example} + ₹{money(exGst)} ({g}% GST) = ₹{money(example + exGst)}</b>. Pass revenue in Finance stays ₹{example}; the GST is recorded with each purchase.</>
            : <>No GST: drivers pay the plan price only.</>}
        </p>
      </div>

      <div className="mt-3">
        <label className="block text-xs text-gray-500 mb-1">Your own terms (one per line, max 10) — leave empty to use the built-in terms</label>
        <textarea className="w-full border border-gray-300 rounded px-2 py-1.5 text-sm" rows={4} title="Captain Pass terms"
          placeholder={'Once bought, a pass cannot be refunded.\nEvery pass has an expiry date.'}
          value={terms} onChange={e => setTerms(e.target.value)} />
      </div>

      <div className="mt-2 bg-gray-50 border border-gray-100 rounded-lg px-3 py-2">
        <p className="text-[11px] font-bold text-gray-500 uppercase tracking-wide">{list.length ? 'Drivers will see' : 'Drivers will see (built-in, in their language)'}</p>
        <ul className="mt-1 space-y-0.5 list-disc pl-5">
          {shown.map((t, i) => <li key={i} className="text-xs text-gray-700">{t}</li>)}
        </ul>
      </div>

      <div className="flex items-center gap-3 mt-3">
        <button type="button" onClick={save} disabled={!changed || !gstOk || busy}
          className="bg-[#405189] text-white px-4 py-2 rounded-lg text-sm font-semibold disabled:opacity-40">{busy ? 'Saving…' : 'Save'}</button>
        {msg && <span className={`text-sm font-semibold ${msg.ok ? 'text-green-600' : 'text-red-600'}`}>{msg.text}</span>}
      </div>
    </div>
  )
}
