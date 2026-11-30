// What an admin may set on a banner / app-open popup, checked. Used by POST
// /api/banners and PUT /api/banners/:id (which used to save any body).
export function cleanBanner(b: any, partial: boolean): { set: Record<string, any> } | { error: string } {
  const set: Record<string, any> = {}
  const has = (k: string) => b && Object.prototype.hasOwnProperty.call(b, k)
  if (!partial || has('title')) set.title = String(b?.title ?? '').trim().slice(0, 120)
  if (!partial || has('imageUrl')) {
    const u = String(b?.imageUrl ?? '').trim()
    if (u && !/^(\/uploads\/[\w./-]+|https:\/\/\S+)$/.test(u)) return { error: 'Image must be an uploaded file or an https:// link' }
    set.imageUrl = u.slice(0, 500)
  }
  if (!partial || has('linkUrl')) {
    const u = String(b?.linkUrl ?? '').trim()
    // A web link, or an in-app path like /offers (home banners). App-open
    // popups open only web links.
    if (u && !/^(https?:\/\/\S+|\/[\w./?=&-]*)$/i.test(u)) return { error: 'Link must start with https:// (or be an app path like /offers)' }
    set.linkUrl = u.slice(0, 500)
  }
  if (!partial || has('targetScreen')) set.targetScreen = ['home', 'promo', 'splash', 'popup'].includes(b?.targetScreen) ? b.targetScreen : 'home'
  if (!partial || has('app')) set.app = ['user', 'driver', 'both'].includes(b?.app) ? b.app : 'user'
  if (!partial || has('showEvery')) set.showEvery = ['open', 'day', 'once'].includes(b?.showEvery) ? b.showEvery : 'day'
  if (!partial || has('buttonText')) set.buttonText = String(b?.buttonText ?? '').trim().slice(0, 30)
  for (const k of ['startsAt', 'endsAt'] as const) {
    if (!partial || has(k)) {
      const v = b?.[k]
      if (v === null || v === '' || v === undefined) set[k] = null
      else { const d = new Date(v); if (isNaN(d.getTime())) return { error: `Invalid ${k === 'startsAt' ? 'start' : 'end'} date` }; set[k] = d }
    }
  }
  if (set.startsAt && set.endsAt && set.endsAt < set.startsAt) return { error: 'The end date is before the start date' }
  if (!partial || has('isActive')) set.isActive = b?.isActive !== false
  if (has('sortOrder')) set.sortOrder = Math.round(Number(b.sortOrder) || 0)
  if (!partial || has('color')) { const c = String(b?.color ?? '#1565C0'); set.color = /^#[0-9a-fA-F]{6}$/.test(c) ? c : '#1565C0' }
  if (!partial && set.targetScreen === 'popup' && !set.imageUrl) return { error: 'A popup needs an image' }
  // The apps open a popup's link in the browser, so it must be a web link.
  if (set.targetScreen === 'popup' && set.linkUrl && !/^https?:\/\//i.test(set.linkUrl)) return { error: 'A popup link must start with https://' }
  if (!partial && !set.title && !set.imageUrl) return { error: 'Add a title or an image' }
  return { set }
}
