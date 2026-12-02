'use client'
import { useEffect, useRef, useState } from 'react'
import { DEFAULT_SERVICE_TILES, SERVICE_TILE_LABEL_MAX, isTileImageUrl } from '@/lib/service-tiles'
import { DEFAULT_PARCEL_SIZES, PARCEL_SIZE_LIMITS } from '@/lib/parcel-sizes'

type Cfg = any
// 'Places' and 'Why Choose Us' were removed: nothing in the app reads them.
const TABS = ['Banners', 'Offers', 'Coupons', 'FAQs', 'Home Service Tiles', 'Parcel Sizes', 'Support', 'Referral', 'App Version'] as const

export default function UserAppSettings() {
  const [cfg, setCfg] = useState<Cfg | null>(null)
  const [tab, setTab] = useState<string>('Banners')
  const [saving, setSaving] = useState(false)
  const [msg, setMsg] = useState('')

  useEffect(() => { load() }, [])
  async function load() {
    const r = await fetch('/api/app-config?app=user').then(r => r.json())
    setCfg(r.config || {})
  }
  async function save() {
    setSaving(true); setMsg('')
    try {
      const r = await fetch('/api/app-config', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ...cfg, app: 'user' }) }).then(r => r.json())
      if (r.config) { setCfg(r.config); setMsg('Saved ✓') } else setMsg(r.error || 'Failed')
    } catch (e: any) { setMsg(e.message) }
    setSaving(false)
    setTimeout(() => setMsg(''), 2500)
  }

  if (!cfg) return <div className="p-8 text-gray-500">Loading…</div>

  // helpers to mutate arrays
  const arr = (k: string): any[] => cfg[k] || []
  const setArr = (k: string, v: any[]) => setCfg({ ...cfg, [k]: v })
  const addRow = (k: string, blank: any) => setArr(k, [...arr(k), blank])
  const delRow = (k: string, i: number) => setArr(k, arr(k).filter((_: any, x: number) => x !== i))
  const upd = (k: string, i: number, field: string, val: any) => setArr(k, arr(k).map((row: any, x: number) => x === i ? { ...row, [field]: val } : row))

  const inp = 'w-full border border-gray-300 rounded px-2 py-1.5 text-sm'

  return (
    <div className="p-6">
      <div className="flex items-center justify-between mb-5">
        <div>
          <h1 className="text-2xl font-bold">User App Content</h1>
          <p className="text-sm text-gray-500">Manage everything the user app shows — banners, offers, coupons, FAQs and more.</p>
        </div>
        <div className="flex items-center gap-3">
          {msg && <span className={`text-sm font-semibold ${msg.startsWith('Saved') ? 'text-green-600' : 'text-red-600'}`}>{msg}</span>}
          <button type="button" onClick={save} disabled={saving} className="bg-[#405189] text-white px-5 py-2 rounded-lg text-sm font-semibold disabled:opacity-50">{saving ? 'Saving…' : 'Save All'}</button>
        </div>
      </div>

      {/* Sidebar layout: vertical menu on the left, content on the right */}
      <div className="flex gap-6 items-start">
        {/* Left vertical menu */}
        <div className="w-52 flex-shrink-0 bg-white border border-gray-100 rounded-xl p-2 sticky top-4">
          {TABS.map(t => (
            <button type="button" key={t} onClick={() => setTab(t)}
              className={`w-full text-left px-3 py-2.5 rounded-lg text-sm font-semibold mb-1 transition-colors ${tab === t ? 'bg-[#405189] text-white' : 'text-gray-600 hover:bg-gray-100'}`}>{t}</button>
          ))}
        </div>

        {/* Right content */}
        <div className="flex-1 max-w-3xl">

      {/* BANNERS */}
      {tab === 'Banners' && (
        <Section onAdd={() => addRow('banners', { title: '', subtitle: '', imageUrl: '', color: '#1C2656', isActive: true })}>
          {arr('banners').map((b: any, i: number) => (
            <Card key={i} onDel={() => delRow('banners', i)}>
              <input className={inp} placeholder="Title" value={b.title || ''} onChange={e => upd('banners', i, 'title', e.target.value)} />
              <input className={inp} placeholder="Subtitle" value={b.subtitle || ''} onChange={e => upd('banners', i, 'subtitle', e.target.value)} />
              <input className={inp} placeholder="Image URL" value={b.imageUrl || ''} onChange={e => upd('banners', i, 'imageUrl', e.target.value)} />
              <div className="flex items-center gap-2">
                <input type="color" title="Banner color" aria-label="Banner color" value={b.color || '#1C2656'} onChange={e => upd('banners', i, 'color', e.target.value)} />
                <label className="text-xs flex items-center gap-1"><input type="checkbox" checked={b.isActive !== false} onChange={e => upd('banners', i, 'isActive', e.target.checked)} /> Active</label>
              </div>
            </Card>
          ))}
        </Section>
      )}

      {/* OFFERS */}
      {tab === 'Offers' && (
        <Section onAdd={() => addRow('offers', { title: '', desc: '', imageUrl: '', isActive: true, couponCode: '', validTill: null })}>
          {arr('offers').map((o: any, i: number) => (
            <Card key={i} onDel={() => delRow('offers', i)}>
              <input className={inp} placeholder="Title" value={o.title || ''} onChange={e => upd('offers', i, 'title', e.target.value)} />
              <input className={inp} placeholder="Description" value={o.desc || ''} onChange={e => upd('offers', i, 'desc', e.target.value)} />
              <input className={inp} placeholder="Image URL (optional)" value={o.imageUrl || ''} onChange={e => upd('offers', i, 'imageUrl', e.target.value)} />
              <input className={inp} placeholder="Coupon code (optional — riders get Copy / Apply to next ride; create it in Coupons)" value={o.couponCode || ''} onChange={e => upd('offers', i, 'couponCode', e.target.value.toUpperCase().trim())} />
              <label className="text-xs text-gray-500 block">Show until (optional)
                <input className={inp} type="date" value={o.validTill ? String(o.validTill).slice(0, 10) : ''} onChange={e => upd('offers', i, 'validTill', e.target.value || null)} />
              </label>
              <label className="text-xs flex items-center gap-1"><input type="checkbox" checked={o.isActive !== false} onChange={e => upd('offers', i, 'isActive', e.target.checked)} /> Active</label>
            </Card>
          ))}
        </Section>
      )}

      {/* COUPONS */}
      {tab === 'Coupons' && (
        <Section onAdd={() => addRow('coupons', { code: '', discountType: 'flat', value: 0, maxDiscount: 0, minFare: 0, service: 'all', desc: '', isActive: true })}>
          {arr('coupons').map((c: any, i: number) => (
            <Card key={i} onDel={() => delRow('coupons', i)}>
              <input className={inp} placeholder="CODE" value={c.code || ''} onChange={e => upd('coupons', i, 'code', e.target.value.toUpperCase())} />
              <div className="grid grid-cols-2 gap-2">
                <select className={inp} title="Discount type" aria-label="Discount type" value={c.discountType || 'flat'} onChange={e => upd('coupons', i, 'discountType', e.target.value)}>
                  <option value="flat">Flat ₹</option><option value="percent">Percent %</option>
                </select>
                <input className={inp} type="number" placeholder="Value" value={c.value || 0} onChange={e => upd('coupons', i, 'value', +e.target.value)} />
                <input className={inp} type="number" placeholder="Max discount (% cap)" value={c.maxDiscount || 0} onChange={e => upd('coupons', i, 'maxDiscount', +e.target.value)} />
                <input className={inp} type="number" placeholder="Min fare" value={c.minFare || 0} onChange={e => upd('coupons', i, 'minFare', +e.target.value)} />
                <select className={inp} title="Applicable service" aria-label="Applicable service" value={c.service || 'all'} onChange={e => upd('coupons', i, 'service', e.target.value)}>
                  <option value="all">All services</option><option value="taxi">Taxi</option><option value="outstation">Outstation</option><option value="rental">Rental</option><option value="hire_driver">Hire Driver</option><option value="delivery">Parcel</option>
                </select>
                <label className="text-xs flex items-center gap-1"><input type="checkbox" checked={c.isActive !== false} onChange={e => upd('coupons', i, 'isActive', e.target.checked)} /> Active</label>
              </div>
              <input className={inp} placeholder="Description shown to user" value={c.desc || ''} onChange={e => upd('coupons', i, 'desc', e.target.value)} />
            </Card>
          ))}
        </Section>
      )}

      {/* FAQs */}
      {tab === 'FAQs' && (
        <Section onAdd={() => addRow('faqs', { q: '', a: '' })}>
          {arr('faqs').map((f: any, i: number) => (
            <Card key={i} onDel={() => delRow('faqs', i)}>
              <input className={inp} placeholder="Question" value={f.q || ''} onChange={e => upd('faqs', i, 'q', e.target.value)} />
              <textarea className={inp} placeholder="Answer" value={f.a || ''} onChange={e => upd('faqs', i, 'a', e.target.value)} />
            </Card>
          ))}
        </Section>
      )}

      {/* HOME SERVICE TILES */}
      {tab === 'Home Service Tiles' && (
        <HomeServiceTiles value={arr('services')} onChange={v => setCfg({ ...cfg, services: v })} />
      )}

      {/* PARCEL SIZES */}
      {tab === 'Parcel Sizes' && (
        <ParcelSizes value={cfg.parcel?.sizes} onChange={sizes => setCfg({ ...cfg, parcel: { ...(cfg.parcel || {}), sizes } })} />
      )}

      {/* SUPPORT */}
      {tab === 'Support' && (
        <div className="bg-white border rounded-xl p-4 space-y-3 max-w-md">
          <Field label="Phone"><input className={inp} title="Phone" placeholder="Phone" value={cfg.support?.phone || ''} onChange={e => setCfg({ ...cfg, support: { ...cfg.support, phone: e.target.value } })} /></Field>
          <Field label="Email"><input className={inp} title="Email" placeholder="Email" value={cfg.support?.email || ''} onChange={e => setCfg({ ...cfg, support: { ...cfg.support, email: e.target.value } })} /></Field>
          <Field label="WhatsApp"><input className={inp} title="WhatsApp" placeholder="WhatsApp" value={cfg.support?.whatsapp || ''} onChange={e => setCfg({ ...cfg, support: { ...cfg.support, whatsapp: e.target.value } })} /></Field>
          <Field label="Address"><input className={inp} title="Address" placeholder="Address" value={cfg.support?.address || ''} onChange={e => setCfg({ ...cfg, support: { ...cfg.support, address: e.target.value } })} /></Field>
        </div>
      )}

      {/* REFERRAL */}
      {tab === 'Referral' && (
        <div className="bg-white border rounded-xl p-4 space-y-3 max-w-md">
          <label className="flex items-start gap-2 text-sm">
            <input type="checkbox" className="mt-1" checked={cfg.referral?.enabled === true} onChange={e => setCfg({ ...cfg, referral: { ...cfg.referral, enabled: e.target.checked } })} />
            <span><b>Refer &amp; Earn is ON</b><br /><span className="text-xs text-gray-500">When a new rider signs up with a friend&apos;s code and completes their first ride, BOTH get the reward below in their Gora wallet (once). While OFF, nothing is paid and the app hides Refer &amp; Earn. Save after changing.</span></span>
          </label>
          <Field label="Reward Amount (₹)"><input className={inp} title="Reward amount" placeholder="Reward amount" type="number" value={cfg.referral?.rewardAmount || 0} onChange={e => setCfg({ ...cfg, referral: { ...cfg.referral, rewardAmount: +e.target.value } })} /></Field>
          <Field label="Message"><input className={inp} title="Message" placeholder="Message" value={cfg.referral?.message || ''} onChange={e => setCfg({ ...cfg, referral: { ...cfg.referral, message: e.target.value } })} /></Field>
        </div>
      )}

      {/* APP VERSION (force update) */}
      {tab === 'App Version' && (
        <div className="bg-white border rounded-xl p-4 space-y-3 max-w-md">
          <p className="text-xs text-gray-500">Riders on a version below the minimum must update before using the app. With &quot;Force update&quot; on, anyone below the latest version must update.</p>
          <Field label="Latest version"><input className={inp} title="Latest version" placeholder="1.5.0" value={cfg.version?.latestVersion || ''} onChange={e => setCfg({ ...cfg, version: { ...cfg.version, latestVersion: e.target.value } })} /></Field>
          <Field label="Minimum supported version"><input className={inp} title="Minimum version" placeholder="1.4.0" value={cfg.version?.minVersion || ''} onChange={e => setCfg({ ...cfg, version: { ...cfg.version, minVersion: e.target.value } })} /></Field>
          <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={!!cfg.version?.forceUpdate} onChange={e => setCfg({ ...cfg, version: { ...cfg.version, forceUpdate: e.target.checked } })} /> Force update to the latest version</label>
          <Field label="Message"><input className={inp} title="Update message" placeholder="A new version is available" value={cfg.version?.message || ''} onChange={e => setCfg({ ...cfg, version: { ...cfg.version, message: e.target.value } })} /></Field>
          <Field label="Store link (https://)"><input className={inp} title="Store link" placeholder="https://play.google.com/store/apps/details?id=…" value={cfg.version?.storeUrl || ''} onChange={e => setCfg({ ...cfg, version: { ...cfg.version, storeUrl: e.target.value } })} /></Field>
        </div>
      )}

        </div>
      </div>
    </div>
  )
}

function Section({ children, onAdd }: { children: React.ReactNode; onAdd: () => void }) {
  return (
    <div className="space-y-3">
      {children}
      <button type="button" onClick={onAdd} className="text-sm font-semibold text-[#405189] border border-dashed border-[#405189] rounded-lg px-4 py-2 w-full hover:bg-[#405189]/5">+ Add</button>
    </div>
  )
}
function Card({ children, onDel }: { children: React.ReactNode; onDel: () => void }) {
  return (
    <div className="bg-white border rounded-xl p-3 space-y-2 relative">
      <button type="button" onClick={onDel} className="absolute top-2 right-2 text-red-500 text-xs font-bold">✕ Remove</button>
      {children}
    </div>
  )
}
function Field({ label, children }: { label: string; children: React.ReactNode }) {
  return <div><label className="block text-xs font-medium text-gray-600 mb-1">{label}</label>{children}</div>
}

// ── Home service tiles ──────────────────────────────────────────────────────
// The 8 tiles on the rider app's home grid. A tile left at its default (no
// label, no image, shown) keeps the app's bundled label / artwork; when every
// tile is at its default the list is saved empty and the app uses its own.
type Tile = { key: string; label: string; imageUrl: string; active: boolean; bgColor: string }
const blankTile = (key: string): Tile => ({ key, label: '', imageUrl: '', active: true, bgColor: '' })
const isDefaultTile = (t: Tile) => !t.label && !t.imageUrl && t.active !== false && !t.bgColor
// The app's own tile background (AppTheme.blueSoft) when none is set.
const TILE_BLUE = '#EAF0FF'

function HomeServiceTiles({ value, onChange }: { value: any[]; onChange: (v: Tile[]) => void }) {
  const [uploading, setUploading] = useState<string | null>(null)
  const [err, setErr] = useState('')
  const fileRefs = useRef<Record<string, HTMLInputElement | null>>({})
  const stored = new Map<string, Tile>((value || []).filter(t => t && t.key).map((t: any) => [t.key, {
    key: t.key, label: t.label || '', imageUrl: t.imageUrl || '', active: t.active !== false, bgColor: t.bgColor || '',
  }]))
  const tiles: Tile[] = DEFAULT_SERVICE_TILES.map(d => stored.get(d.key) || blankTile(d.key))
  const commit = (next: Tile[]) => onChange(next.every(isDefaultTile) ? [] : next)
  const update = (key: string, patch: Partial<Tile>) => commit(tiles.map(t => t.key === key ? { ...t, ...patch } : t))

  async function upload(key: string, file: File) {
    setErr('')
    if (!/^image\/(png|jpe?g|webp|gif)$/i.test(file.type)) { setErr('Use a PNG, JPG or WebP image'); return }
    setUploading(key)
    try {
      const fd = new FormData()
      fd.append('file', file)
      const r = await fetch('/api/upload', { method: 'POST', body: fd }).then(r => r.json()).catch(() => ({}))
      if (r?.url && isTileImageUrl(String(r.url))) update(key, { imageUrl: String(r.url) })
      else setErr(r?.error || 'Upload failed')
    } finally {
      setUploading(null)
      const el = fileRefs.current[key]; if (el) el.value = ''
    }
  }

  const inp = 'w-full border border-gray-300 rounded px-2 py-1.5 text-sm'
  return (
    <div className="space-y-3">
      <div className="flex items-start justify-between gap-3">
        <p className="text-xs text-gray-500">The service tiles on the rider app&apos;s home screen. Change a tile&apos;s picture or name, or hide it. Leave a tile at its default to keep the app&apos;s own artwork and name. Click <b>Save All</b> to publish.</p>
        <button type="button" onClick={() => onChange([])} disabled={!value?.length}
          className="flex-shrink-0 text-xs font-semibold text-[#405189] border border-[#405189] rounded-lg px-3 py-1.5 disabled:opacity-40">Reset all tiles</button>
      </div>
      {err && <p className="text-sm font-semibold text-red-600">{err}</p>}
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
        {tiles.map(t => {
          const d = DEFAULT_SERVICE_TILES.find(x => x.key === t.key)!
          const img = t.imageUrl || d.defaultImage
          const hidden = t.active === false
          return (
            <div key={t.key} data-tile={t.key} className={`bg-white border rounded-xl p-3 space-y-2 ${hidden ? 'opacity-60' : ''}`}>
              <div className="flex items-center gap-3">
                <div className="w-20 h-16 rounded-lg flex items-center justify-center overflow-hidden flex-shrink-0 p-1"
                  style={{ background: t.bgColor || TILE_BLUE }}>
                  {img
                    ? <img src={img} alt={`${d.label} tile`} className="max-w-full max-h-full object-contain" />
                    : <span className="text-[10px] text-gray-400 text-center px-1">App icon</span>}
                </div>
                <div className="min-w-0 flex-1">
                  <div className="text-sm font-bold truncate">{t.label || d.label}</div>
                  <div className="text-[11px] text-gray-500">{t.key}{t.imageUrl ? ' · custom image' : ' · default image'}{hidden ? ' · hidden' : ''}</div>
                </div>
              </div>
              <Field label={`Label (max ${SERVICE_TILE_LABEL_MAX})`}>
                <input className={inp} title={`${d.label} label`} placeholder={d.label} maxLength={SERVICE_TILE_LABEL_MAX}
                  value={t.label} onChange={e => update(t.key, { label: e.target.value })} />
              </Field>
              <div className="flex flex-wrap items-center gap-2">
                <input ref={el => { fileRefs.current[t.key] = el }} type="file" accept="image/png,image/jpeg,image/webp,image/gif" className="hidden"
                  title={`Upload ${d.label} image`} aria-label={`Upload ${d.label} image`}
                  onChange={e => { const f = e.target.files?.[0]; if (f) upload(t.key, f) }} />
                <button type="button" onClick={() => fileRefs.current[t.key]?.click()} disabled={uploading === t.key}
                  className="text-xs font-semibold border border-gray-300 rounded-lg px-3 py-1.5 hover:bg-gray-50 disabled:opacity-60">
                  {uploading === t.key ? 'Uploading…' : 'Upload image'}
                </button>
                <label className="text-xs flex items-center gap-1">
                  <input type="checkbox" checked={!hidden} onChange={e => update(t.key, { active: e.target.checked })} /> Show
                </label>
                <label className="text-xs flex items-center gap-1" title="Tile background colour">
                  <input type="color" className="w-7 h-6 border border-gray-300 rounded cursor-pointer" aria-label={`${d.label} background colour`}
                    value={t.bgColor || TILE_BLUE} onChange={e => update(t.key, { bgColor: e.target.value.toUpperCase() })} />
                  Background
                </label>
                {t.bgColor && (
                  <button type="button" onClick={() => update(t.key, { bgColor: '' })} className="text-[11px] text-gray-500 underline">app blue</button>
                )}
                <button type="button" onClick={() => update(t.key, blankTile(t.key))} disabled={isDefaultTile(t)}
                  className="ml-auto text-xs font-semibold text-red-500 disabled:opacity-30">Reset to default</button>
              </div>
            </div>
          )
        })}
      </div>
      <p className="text-[11px] text-gray-400">PNG / WebP with a transparent background looks best (about 368×300 px). Every tile has the app&apos;s soft blue background unless you pick a colour.</p>
    </div>
  )
}

// ── Parcel sizes ────────────────────────────────────────────────────────────
// The sizes a rider picks when sending a parcel; each is a weight limit, and
// the parcel is priced at that weight (the zone's per-kg delivery rate).
type PSize = { label: string; maxKg: number | ''; note: string }

function ParcelSizes({ value, onChange }: { value: any; onChange: (v: PSize[]) => void }) {
  const sizes: PSize[] = (Array.isArray(value) && value.length ? value : DEFAULT_PARCEL_SIZES)
    .map((s: any) => ({ label: s.label || '', maxKg: s.maxKg ?? '', note: s.note || '' }))
  const set = (i: number, patch: Partial<PSize>) => onChange(sizes.map((s, x) => (x === i ? { ...s, ...patch } : s)))
  const inp = 'w-full border border-gray-300 rounded px-2 py-1.5 text-sm'
  const L = PARCEL_SIZE_LIMITS
  return (
    <div className="space-y-3 max-w-2xl">
      <p className="text-xs text-gray-500">
        The sizes riders choose from when they send a parcel, lightest first. Each size is a weight limit — the parcel is
        priced at that weight with the zone&apos;s per-kg delivery rate (Zones → Pricing → Delivery). {L.min}–{L.max} sizes,
        whole kg from {L.minKg} to {L.maxKg}. Click <b>Save All</b> to publish.
      </p>
      {sizes.map((s, i) => (
        <div key={i} className="bg-white border rounded-xl p-3 grid grid-cols-12 gap-2 items-end" data-parcel-size={i}>
          <div className="col-span-4"><Field label="Name">
            <input className={inp} maxLength={L.label} placeholder="Small" title="Size name" value={s.label} onChange={e => set(i, { label: e.target.value })} />
          </Field></div>
          <div className="col-span-2"><Field label="Up to (kg)">
            <input className={inp} type="number" min={L.minKg} max={L.maxKg} step={1} title="Weight limit in kg" value={s.maxKg}
              onChange={e => set(i, { maxKg: e.target.value === '' ? '' : +e.target.value })} />
          </Field></div>
          <div className="col-span-5"><Field label="Note (optional)">
            <input className={inp} maxLength={L.note} placeholder="Documents, keys, phone" title="Size note" value={s.note} onChange={e => set(i, { note: e.target.value })} />
          </Field></div>
          <div className="col-span-1 flex justify-end">
            <button type="button" disabled={sizes.length <= L.min} onClick={() => onChange(sizes.filter((_, x) => x !== i))}
              className="text-red-500 text-xs font-bold disabled:opacity-30" title="Remove size">✕</button>
          </div>
        </div>
      ))}
      <div className="flex gap-2">
        <button type="button" disabled={sizes.length >= L.max}
          onClick={() => onChange([...sizes, { label: '', maxKg: '', note: '' }])}
          className="text-sm font-semibold text-[#405189] border border-dashed border-[#405189] rounded-lg px-4 py-2 hover:bg-[#405189]/5 disabled:opacity-40">+ Add size</button>
        <button type="button" onClick={() => onChange(DEFAULT_PARCEL_SIZES.map(s => ({ label: s.label, maxKg: s.maxKg, note: s.note })))}
          className="text-xs font-semibold text-gray-500 underline">Reset to Small 5 kg / Medium 10 kg</button>
      </div>
    </div>
  )
}
