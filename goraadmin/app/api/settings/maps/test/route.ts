export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { guardAdmin } from '@/lib/admin-guard'
import { getSettingsAsync } from '@/lib/settings'
import { isMasked } from '@/lib/settings-secrets'

// POST { key? } → tries the Google Maps key (the one typed, else the saved
// one) against the three APIs the platform calls, and says what Google said.
// Replaces a button that always answered "Key looks valid".
export async function POST(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  const b = await req.json().catch(() => ({}))
  let key = typeof b?.key === 'string' ? b.key.trim() : ''
  if (!key || isMasked(key)) {
    const s = await getSettingsAsync().catch(() => ({}))
    key = (s as any)?.maps?.googleMapsApiKey || (s as any)?.maps?.javascriptApiKey || ''
  }
  if (!key) return NextResponse.json({ error: 'No Google Maps key saved yet' }, { status: 400 })

  const k = encodeURIComponent(key)
  const tries: { api: string; url: string }[] = [
    { api: 'Geocoding', url: `https://maps.googleapis.com/maps/api/geocode/json?address=Jodhpur%2C%20Rajasthan&key=${k}` },
    { api: 'Directions', url: `https://maps.googleapis.com/maps/api/directions/json?origin=26.2389,73.0243&destination=26.2978,73.0187&key=${k}` },
    { api: 'Places (autocomplete)', url: `https://maps.googleapis.com/maps/api/place/autocomplete/json?input=railway%20station&location=26.2389,73.0243&radius=20000&key=${k}` },
  ]
  const results = await Promise.all(tries.map(async t => {
    try {
      const ctl = new AbortController(); const timer = setTimeout(() => ctl.abort(), 8000)
      const r = await fetch(t.url, { signal: ctl.signal }); clearTimeout(timer)
      const j: any = await r.json().catch(() => ({}))
      const status = String(j.status || r.status)
      const ok = status === 'OK' || status === 'ZERO_RESULTS'
      return { api: t.api, ok, status, message: ok ? 'Works' : (j.error_message || status) }
    } catch {
      return { api: t.api, ok: false, status: 'NETWORK', message: 'Could not reach Google' }
    }
  }))
  return NextResponse.json({ ok: results.every(r => r.ok), results })
}
