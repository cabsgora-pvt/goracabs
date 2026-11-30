export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { withCors, corsOptions } from '@/lib/cors'
import { rateLimitAsync } from '@/lib/rate-limit'
import Banner from '@/models/Banner'

export async function OPTIONS() { return corsOptions() }

// GET /api/banners/active → { banners: [{ id, title, imageUrl, color, linkUrl }] }
// The ads made on the dashboard's "Banners" page, for the rider app's home
// ("Offers for you"): active, home screen only, within its dates, in the
// admin's order. Public and read-only — the page's own /api/banners list
// stays admin-only.
export async function GET(req: NextRequest) {
  try {
    if (!(await rateLimitAsync(req, 'banners-active', 60, 60_000))) {
      return withCors({ banners: [], error: 'Too many requests', code: 'RATE_LIMITED' }, 429)
    }
    await connectDB()
    const now = new Date()
    // Rider home only (a banner marked for the driver app is not shown here),
    // inside the admin's start / end dates when set.
    const rows: any[] = await Banner.find({
      isActive: true, targetScreen: { $in: ['home', null] }, app: { $ne: 'driver' },
      $and: [
        { $or: [{ startsAt: null }, { startsAt: { $exists: false } }, { startsAt: { $lte: now } }] },
        { $or: [{ endsAt: null }, { endsAt: { $exists: false } }, { endsAt: { $gte: now } }] },
      ],
    })
      .sort({ sortOrder: 1, createdAt: -1 })
      .limit(10)
      .lean()
    const banners = rows
      .map(b => ({
        id: String(b._id),
        title: String(b.title || '').slice(0, 120),
        imageUrl: String(b.imageUrl || '').slice(0, 500),
        color: String(b.color || ''),
        linkUrl: String(b.linkUrl || '').slice(0, 500),
      }))
      .filter(b => b.title || b.imageUrl)
    return withCors({ banners })
  } catch (e: any) {
    console.error('[banners/active]', e?.message)
    return withCors({ banners: [], error: 'Server error' }, 500)
  }
}
