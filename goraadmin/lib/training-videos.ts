// ─────────────────────────────────────────────────────────────────────────────
// Batch D16: captain training videos ("how to use the app").
//
// The admin keeps a short list (Settings.driverTraining): title, a line about
// it, and a link — YouTube (watch / youtu.be / shorts / embed) or any https
// video file. Captains see the active ones in the app, in this order; a tap
// opens the video (YouTube app or the browser). Nothing is uploaded here.
// ─────────────────────────────────────────────────────────────────────────────
import { randomBytes } from 'crypto'

export const TRAINING_MAX = 50
export const TITLE_MAX = 100
export const DESC_MAX = 300

export type TrainingVideo = { id: string; title: string; description: string; url: string; active: boolean }

/** The 11-character YouTube id in a link, else null. */
export function youtubeIdOf(url: any): string | null {
  let u: URL
  try { u = new URL(String(url || '').trim()) } catch { return null }
  const host = u.hostname.replace(/^www\.|^m\./, '')
  let id: string | null = null
  if (host === 'youtu.be') id = u.pathname.slice(1).split('/')[0]
  else if (host === 'youtube.com' || host === 'youtube-nocookie.com') {
    if (u.pathname === '/watch') id = u.searchParams.get('v')
    else {
      const m = u.pathname.match(/^\/(?:shorts|embed|live|v)\/([^/?#]+)/)
      id = m ? m[1] : null
    }
  }
  return id && /^[A-Za-z0-9_-]{11}$/.test(id) ? id : null
}

/** The link a captain opens: YouTube links in their plain watch form. */
export function watchUrlOf(url: string): string {
  const id = youtubeIdOf(url)
  return id ? `https://www.youtube.com/watch?v=${id}` : url
}

export function thumbnailOf(url: string): string | null {
  const id = youtubeIdOf(url)
  return id ? `https://img.youtube.com/vi/${id}/hqdefault.jpg` : null
}

/** The stored list, junk dropped. */
export function trainingVideosFrom(raw: any): TrainingVideo[] {
  if (!Array.isArray(raw)) return []
  return raw
    .filter(v => v && typeof v === 'object' && typeof v.url === 'string' && typeof v.title === 'string')
    .map(v => ({
      id: String(v.id || ''),
      title: String(v.title).slice(0, TITLE_MAX),
      description: String(v.description || '').slice(0, DESC_MAX),
      url: String(v.url),
      active: v.active !== false,
    }))
    .slice(0, TRAINING_MAX)
}

const newId = () => randomBytes(6).toString('hex')

/** Checks an admin's save of the whole list (in order); { value } or { error }. */
export function cleanTrainingVideos(b: any): { value: TrainingVideo[] } | { error: string } {
  const list = b?.videos
  if (!Array.isArray(list)) return { error: 'Send the list of videos' }
  if (list.length > TRAINING_MAX) return { error: `At most ${TRAINING_MAX} videos` }
  const out: TrainingVideo[] = []
  const seen = new Set<string>()
  for (let i = 0; i < list.length; i++) {
    const v = list[i] || {}
    const n = i + 1
    const title = String(v.title ?? '').trim()
    if (!title) return { error: `Video ${n}: add a title` }
    if (title.length > TITLE_MAX) return { error: `Video ${n}: title is too long (max ${TITLE_MAX})` }
    const description = String(v.description ?? '').trim()
    if (description.length > DESC_MAX) return { error: `Video ${n}: description is too long (max ${DESC_MAX})` }
    const url = String(v.url ?? '').trim()
    let u: URL | null = null
    try { u = new URL(url) } catch { u = null }
    if (!u || u.protocol !== 'https:') return { error: `Video ${n}: the link must start with https://` }
    if (/(^|\.)youtube\.com$|(^|\.)youtu\.be$/.test(u.hostname) && !youtubeIdOf(url)) {
      return { error: `Video ${n}: this YouTube link has no video in it — copy the link from the video's Share button` }
    }
    let id = typeof v.id === 'string' && /^[a-f0-9]{12}$/.test(v.id) ? v.id : newId()
    if (seen.has(id)) id = newId()
    seen.add(id)
    out.push({ id, title, description, url, active: v.active !== false })
  }
  return { value: out }
}

/** As a captain's app sees one. */
export function videoForApp(v: TrainingVideo) {
  return {
    id: v.id, title: v.title, description: v.description,
    url: watchUrlOf(v.url), youtubeId: youtubeIdOf(v.url), thumbnail: thumbnailOf(v.url),
  }
}
