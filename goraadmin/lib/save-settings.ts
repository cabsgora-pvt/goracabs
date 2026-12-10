// Client helper for the Settings pages: POST /api/settings with ONLY the
// section(s) the page edits (the server ignores the rest and merges each
// section into what is stored), and throw the server's error so a page never
// shows "Saved" for a change that was not made.
export async function saveSettingsSections(sections: Record<string, unknown>): Promise<any> {
  const body: Record<string, unknown> = {}
  for (const [k, v] of Object.entries(sections)) if (v && typeof v === 'object') body[k] = v
  if (!Object.keys(body).length) throw new Error('Settings did not load — reload the page before saving')
  const res = await fetch('/api/settings', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  const data = await res.json().catch(() => ({}))
  if (!res.ok) throw new Error(data?.error || 'Failed to save settings')
  return data
}
