export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import { requireRiderSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() { return corsOptions() }

// The rider's Home / Work favourites, kept on the server so they survive a
// reinstall or a new phone.
//   GET → { places: { home: {address, lat, lng} | null, work: … | null } }
//   PUT { home?, work? } (null clears one) → same shape
type Place = { address: string; lat: number; lng: number } | null

/** A place from the request: undefined = not sent, null = clear, 'bad' = invalid. */
function clean(v: any): Place | undefined | 'bad' {
  if (v === undefined) return undefined
  if (v === null) return null
  if (typeof v !== 'object' || Array.isArray(v)) return 'bad'
  const address = String(v.address ?? '').trim().slice(0, 300)
  const lat = Number(v.lat), lng = Number(v.lng)
  if (!address || !Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180 || (lat === 0 && lng === 0)) return 'bad'
  return { address, lat: Math.round(lat * 1e6) / 1e6, lng: Math.round(lng * 1e6) / 1e6 }
}

const shape = (u: any) => ({ places: { home: u?.savedPlaces?.home || null, work: u?.savedPlaces?.work || null } })

export async function GET(req: NextRequest) {
  try {
    const payload: any = await requireRiderSession(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()
    const u: any = await User.findById(payload.id).select('savedPlaces').lean()
    if (!u) return withCors({ error: 'User not found' }, 404)
    return withCors(shape(u))
  } catch (err) {
    console.error('[api/auth/user/saved-places]', err)
    return withCors({ error: 'Server error' }, 500)
  }
}

export async function PUT(req: NextRequest) {
  try {
    const payload: any = await requireRiderSession(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    const b = await req.json().catch(() => null)
    if (!b || typeof b !== 'object') return withCors({ error: 'Invalid request' }, 400)
    const set: any = {}
    for (const k of ['home', 'work'] as const) {
      const v = clean(b[k])
      if (v === 'bad') return withCors({ error: `Invalid ${k} place` }, 400)
      if (v !== undefined) set[`savedPlaces.${k}`] = v
    }
    await connectDB()
    const u: any = Object.keys(set).length
      ? await User.findByIdAndUpdate(payload.id, { $set: set }, { returnDocument: 'after' }).select('savedPlaces').lean()
      : await User.findById(payload.id).select('savedPlaces').lean()
    if (!u) return withCors({ error: 'User not found' }, 404)
    return withCors(shape(u))
  } catch (err) {
    console.error('[api/auth/user/saved-places]', err)
    return withCors({ error: 'Server error' }, 500)
  }
}
