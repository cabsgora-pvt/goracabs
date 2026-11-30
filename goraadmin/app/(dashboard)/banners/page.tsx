'use client'
import { useState, useEffect, useRef } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Modal } from '@/components/ui/modal'
import { Toast } from '@/components/ui/toast'
import { Plus, Trash2, Pencil, Upload } from 'lucide-react'

type Form = {
  title: string; targetScreen: string; app: string; imageUrl: string; linkUrl: string
  buttonText: string; showEvery: string; startsAt: string; endsAt: string; isActive: boolean; color: string
}
const defaultForm: Form = {
  title: '', targetScreen: 'home', app: 'user', imageUrl: '', linkUrl: '', buttonText: '',
  showEvery: 'day', startsAt: '', endsAt: '', isActive: true, color: '#1565C0',
}

const PLACEMENT: Record<string, string> = {
  home: 'Rider home — Offers for you',
  popup: 'App-open popup',
  promo: 'Promo (not shown in the apps)',
  splash: 'Splash (not shown in the apps)',
}
const APP: Record<string, string> = { user: 'Rider app', driver: 'Driver app', both: 'Both apps' }
const EVERY: Record<string, string> = { open: 'Every time the app opens', day: 'Once a day', once: 'Only once' }

// ISO date ⇄ the browser's <input type="datetime-local"> value (local time).
const toLocal = (v: any) => {
  if (!v) return ''
  const d = new Date(v); if (isNaN(d.getTime())) return ''
  const p = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`
}
const fromLocal = (v: string) => (v ? new Date(v).toISOString() : null)
const fmt = (v: any) => (v ? new Date(v).toLocaleString('en-IN', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '')

// Live now, waiting for its start, or past its end.
function scheduleState(b: any): 'live' | 'scheduled' | 'ended' | 'off' {
  if (!b.isActive) return 'off'
  const now = Date.now()
  if (b.startsAt && new Date(b.startsAt).getTime() > now) return 'scheduled'
  if (b.endsAt && new Date(b.endsAt).getTime() < now) return 'ended'
  return 'live'
}

export default function BannersPage() {
  const [banners, setBanners] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [showModal, setShowModal] = useState(false)
  const [editItem, setEditItem] = useState<any>(null)
  const [form, setForm] = useState<Form>(defaultForm)
  const [saving, setSaving] = useState(false)
  const [uploading, setUploading] = useState(false)
  const [formError, setFormError] = useState('')
  const fileRef = useRef<HTMLInputElement>(null)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  const fetchBanners = () => {
    fetch('/api/banners')
      .then(r => r.json())
      .then(d => { setBanners(d.banners || []); setLoading(false) })
      .catch(() => setLoading(false))
  }

  useEffect(() => { fetchBanners() }, [])

  const isPopup = form.targetScreen === 'popup'

  const openAdd = (targetScreen = 'home') => {
    setForm({ ...defaultForm, targetScreen, app: targetScreen === 'popup' ? 'both' : 'user' })
    setEditItem(null); setFormError(''); setShowModal(true)
  }
  const openEdit = (b: any) => {
    setForm({
      title: b.title || '', targetScreen: b.targetScreen || 'home', app: b.app || 'user',
      imageUrl: b.imageUrl || '', linkUrl: b.linkUrl || '', buttonText: b.buttonText || '',
      showEvery: b.showEvery || 'day', startsAt: toLocal(b.startsAt), endsAt: toLocal(b.endsAt),
      isActive: b.isActive !== false, color: b.color || '#1565C0',
    })
    setEditItem(b); setFormError(''); setShowModal(true)
  }

  const uploadImage = async (f: File | undefined) => {
    if (!f) return
    setUploading(true); setFormError('')
    try {
      const fd = new FormData(); fd.append('file', f); fd.append('purpose', 'banner')
      const r = await fetch('/api/upload', { method: 'POST', body: fd })
      const d = await r.json().catch(() => ({}))
      if (!r.ok || !d.url) { setFormError(d.error || 'Upload failed'); return }
      setForm(prev => ({ ...prev, imageUrl: String(d.url) }))
    } finally {
      setUploading(false)
      if (fileRef.current) fileRef.current.value = ''
    }
  }

  const handleSave = async (e: React.FormEvent) => {
    e.preventDefault()
    setFormError('')
    if (isPopup && !form.imageUrl) { setFormError('A popup needs an image'); return }
    if (!form.title.trim() && !form.imageUrl) { setFormError('Add a title or an image'); return }
    // Home banners are rider-only and have no popup settings.
    const body = {
      ...form,
      app: isPopup ? form.app : 'user',
      buttonText: isPopup ? form.buttonText : '',
      startsAt: fromLocal(form.startsAt), endsAt: fromLocal(form.endsAt),
    }
    setSaving(true)
    try {
      const res = await fetch(editItem ? `/api/banners/${editItem._id}` : '/api/banners', {
        method: editItem ? 'PUT' : 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
      })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { setFormError(d.error || 'Could not save'); return }
      fetchBanners()
      setToast({ msg: editItem ? 'Banner updated' : 'Banner added', type: 'success' })
      setShowModal(false)
    } catch {
      setFormError('Network error — try again')
    } finally {
      setSaving(false)
    }
  }

  const toggleBanner = async (id: string, current: boolean) => {
    const res = await fetch(`/api/banners/${id}`, {
      method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ isActive: !current }),
    })
    if (res.ok) setBanners(prev => prev.map(b => b._id === id ? { ...b, isActive: !current } : b))
    else setToast({ msg: 'Could not change it', type: 'error' })
  }

  const deleteBanner = async (b: any) => {
    if (!confirm(`Delete "${b.title || 'this banner'}"? This cannot be undone.`)) return
    const res = await fetch(`/api/banners/${b._id}`, { method: 'DELETE' })
    if (res.ok) { fetchBanners(); setToast({ msg: 'Banner deleted', type: 'success' }) }
    else setToast({ msg: 'Could not delete it', type: 'error' })
  }

  const popups = banners.filter(b => b.targetScreen === 'popup')
  const others = banners.filter(b => b.targetScreen !== 'popup')

  const card = (b: any) => {
    const st = scheduleState(b)
    const chip = { live: 'bg-green-50 text-green-700', scheduled: 'bg-amber-50 text-amber-700', ended: 'bg-gray-100 text-gray-500', off: 'bg-gray-100 text-gray-500' }[st]
    const label = { live: 'Live', scheduled: 'Scheduled', ended: 'Ended', off: 'Off' }[st]
    return (
      <div key={b._id} className="bg-white rounded-xl border border-gray-100 shadow-sm overflow-hidden">
        <div className="h-36 flex items-center justify-center relative"
          style={{ background: b.targetScreen === 'popup' ? '#f3f4f6' : (b.color || '#1565C0') }}>
          {b.imageUrl
            ? <img src={b.imageUrl} alt={b.title || 'Banner image'} className="h-full w-full object-contain" />
            : <p className="text-white font-bold text-lg px-4 text-center">{b.title}</p>}
          <div className="absolute top-2 right-2 flex gap-1">
            <button type="button" title="Edit banner" onClick={() => openEdit(b)}
              className="w-7 h-7 bg-black/30 hover:bg-black/50 rounded-lg flex items-center justify-center text-white">
              <Pencil className="w-3.5 h-3.5" />
            </button>
            <button type="button" title="Delete banner" onClick={() => deleteBanner(b)}
              className="w-7 h-7 bg-black/30 hover:bg-red-500 rounded-lg flex items-center justify-center text-white">
              <Trash2 className="w-3.5 h-3.5" />
            </button>
          </div>
        </div>
        <div className="p-4 space-y-2">
          <div className="flex items-start justify-between gap-2">
            <div className="min-w-0">
              <p className="font-semibold text-gray-900 truncate">{b.title || <span className="text-gray-400 font-normal">No title</span>}</p>
              <p className="text-xs text-gray-500 mt-0.5">
                {PLACEMENT[b.targetScreen] || b.targetScreen}
                {b.targetScreen === 'popup' && <> · {APP[b.app] || 'Rider app'} · {EVERY[b.showEvery] || EVERY.day}</>}
              </p>
            </div>
            <button type="button" title={b.isActive ? 'Turn off' : 'Turn on'}
              onClick={() => toggleBanner(b._id, b.isActive)}
              className={`relative inline-flex h-5 w-9 shrink-0 items-center rounded-full transition-colors ${b.isActive ? 'bg-primary' : 'bg-gray-200'}`}>
              <span className={`inline-block h-3 w-3 transform rounded-full bg-white shadow-sm transition-transform ${b.isActive ? 'translate-x-5' : 'translate-x-1'}`} />
            </button>
          </div>
          <div className="flex flex-wrap items-center gap-2 text-xs">
            <span className={`px-2 py-0.5 rounded-full font-medium ${chip}`}>{label}</span>
            {(b.startsAt || b.endsAt) && (
              <span className="text-gray-500">{b.startsAt ? fmt(b.startsAt) : 'Now'} → {b.endsAt ? fmt(b.endsAt) : 'no end'}</span>
            )}
          </div>
          {b.linkUrl && <p className="text-xs text-blue-600 truncate">{b.buttonText ? `${b.buttonText} → ` : ''}{b.linkUrl}</p>}
        </div>
      </div>
    )
  }

  const input = 'w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500'

  return (
    <div>
      <Header title="Banners" />
      <div className="p-6 space-y-8">
        <PageHeader
          title="Banners & app popups"
          subtitle="Offers on the rider home screen, and an image that pops up when the rider or driver app opens"
          action={
            <div className="flex gap-2">
              <button type="button" onClick={() => openAdd('popup')}
                className="flex items-center gap-2 px-4 py-2 border border-primary text-primary rounded-lg text-sm font-medium hover:bg-blue-50">
                <Plus className="w-4 h-4" /> Add popup
              </button>
              <button type="button" onClick={() => openAdd('home')}
                className="flex items-center gap-2 px-4 py-2 bg-primary text-white rounded-lg text-sm font-medium hover:bg-primary-dark">
                <Plus className="w-4 h-4" /> Add banner
              </button>
            </div>
          }
        />

        {loading ? (
          <div className="flex items-center justify-center py-12">
            <div className="w-6 h-6 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
          </div>
        ) : (
          <>
            <section className="space-y-3">
              <div>
                <h2 className="text-sm font-semibold text-gray-900">App-open popups</h2>
                <p className="text-xs text-gray-500">Shown once when the app opens on the home screen (never over a ride or a ride request). If several are live, the first one in the list is shown.</p>
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-4">
                {popups.map(card)}
                {popups.length === 0 && <div className="col-span-full text-center text-gray-400 py-8 border border-dashed border-gray-200 rounded-xl text-sm">No popups yet</div>}
              </div>
            </section>
            <section className="space-y-3">
              <div>
                <h2 className="text-sm font-semibold text-gray-900">Rider home banners</h2>
                <p className="text-xs text-gray-500">The &ldquo;Offers for you&rdquo; strip on the rider app&rsquo;s home screen.</p>
              </div>
              <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-4">
                {others.map(card)}
                {others.length === 0 && <div className="col-span-full text-center text-gray-400 py-8 border border-dashed border-gray-200 rounded-xl text-sm">No banners yet</div>}
              </div>
            </section>
          </>
        )}
      </div>

      {showModal && (
        <Modal title={editItem ? (isPopup ? 'Edit popup' : 'Edit banner') : (isPopup ? 'Add popup' : 'Add banner')} onClose={() => setShowModal(false)}>
          <form onSubmit={handleSave} className="space-y-4">
            <div>
              <label htmlFor="bannerScreen" className="block text-sm font-medium text-gray-700 mb-1">Where</label>
              <select id="bannerScreen" value={form.targetScreen} onChange={e => setForm({ ...form, targetScreen: e.target.value })}
                className={`${input} bg-white`}>
                <option value="home">{PLACEMENT.home}</option>
                <option value="popup">{PLACEMENT.popup}</option>
                {['promo', 'splash'].includes(form.targetScreen) && <option value={form.targetScreen}>{PLACEMENT[form.targetScreen]}</option>}
              </select>
            </div>

            {isPopup && (
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                <div>
                  <label htmlFor="bannerApp" className="block text-sm font-medium text-gray-700 mb-1">Show in</label>
                  <select id="bannerApp" value={form.app} onChange={e => setForm({ ...form, app: e.target.value })} className={`${input} bg-white`}>
                    <option value="both">{APP.both}</option>
                    <option value="user">{APP.user}</option>
                    <option value="driver">{APP.driver}</option>
                  </select>
                </div>
                <div>
                  <label htmlFor="bannerEvery" className="block text-sm font-medium text-gray-700 mb-1">How often</label>
                  <select id="bannerEvery" value={form.showEvery} onChange={e => setForm({ ...form, showEvery: e.target.value })} className={`${input} bg-white`}>
                    <option value="day">{EVERY.day}</option>
                    <option value="open">{EVERY.open}</option>
                    <option value="once">{EVERY.once}</option>
                  </select>
                </div>
              </div>
            )}

            <div>
              <label htmlFor="bannerTitle" className="block text-sm font-medium text-gray-700 mb-1">Title {isPopup && <span className="text-gray-400 font-normal">(optional)</span>}</label>
              <input id="bannerTitle" maxLength={120} value={form.title} onChange={e => setForm({ ...form, title: e.target.value })} className={input} />
            </div>

            <div>
              <span className="block text-sm font-medium text-gray-700 mb-1">Image {isPopup && '*'}</span>
              {form.imageUrl && (
                <div className="mb-2 rounded-lg border border-gray-200 bg-gray-50 h-40 flex items-center justify-center overflow-hidden">
                  <img src={form.imageUrl} alt="Banner preview" className="max-h-full max-w-full object-contain" />
                </div>
              )}
              <div className="flex gap-2">
                <input id="bannerImage" aria-label="Image link" value={form.imageUrl} onChange={e => setForm({ ...form, imageUrl: e.target.value.trim() })}
                  placeholder="Upload, or paste an https:// link" className={input} />
                <input ref={fileRef} type="file" accept="image/jpeg,image/png,image/webp" className="hidden" aria-label="Upload image"
                  onChange={e => uploadImage(e.target.files?.[0])} />
                <button type="button" onClick={() => fileRef.current?.click()} disabled={uploading}
                  className="shrink-0 flex items-center gap-1.5 px-3 py-2 border border-gray-300 rounded-lg text-sm hover:bg-gray-50 disabled:opacity-50">
                  <Upload className="w-4 h-4" /> {uploading ? 'Uploading…' : 'Upload'}
                </button>
              </div>
              {isPopup && <p className="text-xs text-gray-500 mt-1">Portrait or square works best (e.g. 1080 × 1350). JPG or WebP under 500 KB opens fast on slow networks — the app skips a popup whose image takes over 10 seconds.</p>}
            </div>

            <div>
              <label htmlFor="bannerLink" className="block text-sm font-medium text-gray-700 mb-1">Link <span className="text-gray-400 font-normal">(optional)</span></label>
              <input id="bannerLink" value={form.linkUrl} onChange={e => setForm({ ...form, linkUrl: e.target.value.trim() })}
                placeholder={isPopup ? 'https://…' : 'https://… or /offers'} className={input} />
            </div>

            {isPopup && form.linkUrl && (
              <div>
                <label htmlFor="bannerButton" className="block text-sm font-medium text-gray-700 mb-1">Button text</label>
                <input id="bannerButton" maxLength={30} value={form.buttonText} onChange={e => setForm({ ...form, buttonText: e.target.value })}
                  placeholder="Know more" className={input} />
              </div>
            )}

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <label htmlFor="bannerStart" className="block text-sm font-medium text-gray-700 mb-1">Start <span className="text-gray-400 font-normal">(optional)</span></label>
                <input id="bannerStart" type="datetime-local" value={form.startsAt} onChange={e => setForm({ ...form, startsAt: e.target.value })} className={input} />
              </div>
              <div>
                <label htmlFor="bannerEnd" className="block text-sm font-medium text-gray-700 mb-1">End <span className="text-gray-400 font-normal">(optional)</span></label>
                <input id="bannerEnd" type="datetime-local" value={form.endsAt} min={form.startsAt || undefined} onChange={e => setForm({ ...form, endsAt: e.target.value })} className={input} />
              </div>
            </div>

            {!isPopup && (
              <div>
                <label htmlFor="bannerColor" className="block text-sm font-medium text-gray-700 mb-1">Background colour</label>
                <div className="flex gap-3 items-center">
                  <input id="bannerColor" type="color" value={form.color} onChange={e => setForm({ ...form, color: e.target.value })}
                    className="h-10 w-16 border border-gray-300 rounded-lg cursor-pointer" />
                  <span className="text-sm text-gray-600">{form.color}</span>
                </div>
              </div>
            )}

            <label className="flex items-center gap-2 text-sm text-gray-700">
              <input type="checkbox" checked={form.isActive} onChange={e => setForm({ ...form, isActive: e.target.checked })} />
              On
            </label>

            {formError && <p role="alert" className="text-sm text-red-600 bg-red-50 border border-red-200 rounded-lg px-3 py-2">{formError}</p>}

            <div className="flex gap-3 pt-2">
              <button type="button" onClick={() => setShowModal(false)}
                className="flex-1 border border-gray-300 text-gray-700 rounded-lg py-2 text-sm font-medium hover:bg-gray-50">Cancel</button>
              <button type="submit" disabled={saving || uploading}
                className="flex-1 bg-primary text-white rounded-lg py-2 text-sm font-medium hover:bg-primary-dark disabled:opacity-50">{saving ? 'Saving…' : 'Save'}</button>
            </div>
          </form>
        </Modal>
      )}

      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
