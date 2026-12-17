'use client'
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { ArrowUp, ArrowDown, Trash2, Plus, PlayCircle, ExternalLink } from 'lucide-react'

// Batch D16: training videos captains see in the app (Account → Training
// videos), in this order. Paste a YouTube link (or any https video link).
type Video = { id?: string; title: string; description: string; url: string; active: boolean; thumbnail?: string | null }

// Same rule as the server (lib/training-videos youtubeIdOf) — for the preview only.
function ytId(url: string): string | null {
  try {
    const u = new URL(url.trim())
    const host = u.hostname.replace(/^www\.|^m\./, '')
    let id: string | null = null
    if (host === 'youtu.be') id = u.pathname.slice(1).split('/')[0]
    else if (host === 'youtube.com' || host === 'youtube-nocookie.com') {
      id = u.pathname === '/watch' ? u.searchParams.get('v') : (u.pathname.match(/^\/(?:shorts|embed|live|v)\/([^/?#]+)/)?.[1] ?? null)
    }
    return id && /^[A-Za-z0-9_-]{11}$/.test(id) ? id : null
  } catch { return null }
}

const EMPTY: Video = { title: '', description: '', url: '', active: true }

export default function TrainingVideosPage() {
  const [videos, setVideos] = useState<Video[]>([])
  const [saved, setSaved] = useState('[]')
  const [max, setMax] = useState(50)
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [draft, setDraft] = useState<Video>(EMPTY)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  const take = (d: any) => {
    const list: Video[] = (d.videos || []).map((v: any) => ({ id: v.id, title: v.title, description: v.description || '', url: v.url, active: v.active !== false }))
    setVideos(list)
    setSaved(JSON.stringify(list))
    if (d.max) setMax(d.max)
  }
  useEffect(() => {
    fetch('/api/training-videos').then(r => r.json()).then(take).catch(() => {}).finally(() => setLoading(false))
  }, [])

  const dirty = JSON.stringify(videos) !== saved
  const move = (i: number, by: number) => setVideos(v => {
    const j = i + by
    if (j < 0 || j >= v.length) return v
    const n = [...v]; [n[i], n[j]] = [n[j], n[i]]; return n
  })
  const patch = (i: number, p: Partial<Video>) => setVideos(v => v.map((x, k) => k === i ? { ...x, ...p } : x))

  const add = () => {
    if (!draft.title.trim() || !draft.url.trim()) { setToast({ msg: 'Add a title and a link', type: 'error' }); return }
    if (!/^https:\/\//i.test(draft.url.trim())) { setToast({ msg: 'The link must start with https://', type: 'error' }); return }
    setVideos(v => [...v, { ...draft, title: draft.title.trim(), description: draft.description.trim(), url: draft.url.trim() }])
    setDraft(EMPTY)
  }

  const save = async () => {
    setSaving(true)
    try {
      const res = await fetch('/api/training-videos', {
        method: 'PUT', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ videos: videos.map(({ thumbnail, ...v }) => v) }),
      })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { setToast({ msg: d.error || 'Could not save', type: 'error' }); return }
      take(d)
      setToast({ msg: 'Training videos saved — captains see them now', type: 'success' })
    } catch {
      setToast({ msg: 'Could not save', type: 'error' })
    } finally { setSaving(false) }
  }

  return (
    <div>
      <Header title="Training Videos" />
      <div className="p-6 space-y-6">
        <PageHeader title="Captain Training Videos"
          subtitle="Short 'how to use the app' videos. Captains see them in the app under Account → Training videos, in this order."
          action={
            <button type="button" data-training-save disabled={!dirty || saving} onClick={save}
              className="px-4 py-2 bg-primary text-white rounded-lg text-sm font-medium hover:bg-primary-dark disabled:opacity-50">
              {saving ? 'Saving…' : dirty ? 'Save changes' : 'Saved'}
            </button>
          } />

        {/* Add */}
        <div data-training-add className="bg-white rounded-xl border border-gray-100 shadow-sm p-5 space-y-3">
          <h3 className="font-semibold text-gray-800">Add a video</h3>
          <div className="grid md:grid-cols-2 gap-3">
            <input data-training-title value={draft.title} maxLength={100} onChange={e => setDraft({ ...draft, title: e.target.value })}
              placeholder="Title, e.g. How to go online and take a ride" className="px-3 py-2 border border-gray-200 rounded-lg text-sm" />
            <input data-training-url value={draft.url} onChange={e => setDraft({ ...draft, url: e.target.value })}
              placeholder="YouTube link, e.g. https://youtu.be/…" className="px-3 py-2 border border-gray-200 rounded-lg text-sm" />
          </div>
          <input data-training-desc value={draft.description} maxLength={300} onChange={e => setDraft({ ...draft, description: e.target.value })}
            placeholder="One line about it (optional)" className="w-full px-3 py-2 border border-gray-200 rounded-lg text-sm" />
          <div className="flex items-center justify-between">
            <p className="text-xs text-gray-400">
              {draft.url.trim() && (ytId(draft.url) ? 'YouTube video found ✓' : /youtu/.test(draft.url) ? 'This YouTube link has no video in it — use the Share button on the video' : 'Not YouTube: captains open the link in the browser')}
            </p>
            <button type="button" data-training-add-btn onClick={add} disabled={videos.length >= max}
              className="flex items-center gap-1.5 px-3 py-2 border border-gray-200 rounded-lg text-sm hover:bg-gray-50 disabled:opacity-50">
              <Plus className="w-4 h-4" /> Add to list
            </button>
          </div>
        </div>

        {/* List */}
        <div className="bg-white rounded-xl border border-gray-100 shadow-sm">
          <div className="px-5 py-3 border-b border-gray-100 flex items-center gap-2">
            <PlayCircle className="w-4 h-4 text-primary" />
            <h3 className="font-semibold text-gray-800">Videos ({videos.length})</h3>
            {dirty && <span className="text-xs text-amber-600 ml-2">Not saved yet</span>}
          </div>
          {loading ? <p className="p-5 text-sm text-gray-400">Loading…</p> : videos.length === 0 ? (
            <p className="p-8 text-center text-sm text-gray-400">No videos yet. Captains see nothing until you add one.</p>
          ) : (
            <ul className="divide-y divide-gray-50">
              {videos.map((v, i) => {
                const id = ytId(v.url)
                return (
                  <li key={v.id || `new-${i}`} data-training-row={i} className="p-4 flex gap-4 items-start">
                    <div className="w-36 h-20 rounded-lg bg-gray-100 overflow-hidden flex-shrink-0 flex items-center justify-center">
                      {id
                        ? <img src={`https://img.youtube.com/vi/${id}/mqdefault.jpg`} alt="" className="w-full h-full object-cover" />
                        : <PlayCircle className="w-8 h-8 text-gray-300" />}
                    </div>
                    <div className="flex-1 min-w-0 space-y-1.5">
                      <input value={v.title} maxLength={100} onChange={e => patch(i, { title: e.target.value })}
                        className="w-full px-2 py-1 border border-gray-100 rounded text-sm font-medium" />
                      <input value={v.description} maxLength={300} placeholder="One line about it (optional)" onChange={e => patch(i, { description: e.target.value })}
                        className="w-full px-2 py-1 border border-gray-100 rounded text-xs text-gray-600" />
                      <div className="flex items-center gap-2">
                        <input value={v.url} onChange={e => patch(i, { url: e.target.value })}
                          className="flex-1 px-2 py-1 border border-gray-100 rounded text-xs text-gray-500" />
                        <a href={v.url} target="_blank" rel="noreferrer" className="text-primary" title="Open"><ExternalLink className="w-4 h-4" /></a>
                      </div>
                    </div>
                    <div className="flex flex-col items-end gap-2">
                      <label className="flex items-center gap-1.5 text-xs text-gray-600">
                        <input type="checkbox" data-training-active={i} checked={v.active} onChange={e => patch(i, { active: e.target.checked })} />
                        Shown
                      </label>
                      <div className="flex gap-1">
                        <button type="button" title="Up" onClick={() => move(i, -1)} disabled={i === 0} className="p-1 rounded hover:bg-gray-100 disabled:opacity-30"><ArrowUp className="w-4 h-4" /></button>
                        <button type="button" title="Down" onClick={() => move(i, 1)} disabled={i === videos.length - 1} className="p-1 rounded hover:bg-gray-100 disabled:opacity-30"><ArrowDown className="w-4 h-4" /></button>
                        <button type="button" title="Remove" data-training-remove={i} onClick={() => setVideos(l => l.filter((_, k) => k !== i))} className="p-1 rounded hover:bg-red-50 text-red-500"><Trash2 className="w-4 h-4" /></button>
                      </div>
                    </div>
                  </li>
                )
              })}
            </ul>
          )}
        </div>
      </div>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
