export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Banner from '@/models/Banner'
import { withCors, corsOptions } from '@/lib/cors'
import { rateLimitAsync } from '@/lib/rate-limit'

export async function OPTIONS() { return corsOptions() }

// GET /api/banners/popup?app=user|driver
//   → { popup: { id, title, imageUrl, linkUrl, buttonText, showEvery } | null }
// The image an app shows when it opens (Admin → Banners, placement "App-open
// popup"): active, for this app (or both), inside its dates, the admin's
// first by order. The app decides how often from showEvery
// ('open' every start, 'day' once a day, 'once' once ever).
export async function GET(req: NextRequest) {
  try {
    if (!(await rateLimitAsync(req, 'banners-popup', 60, 60_000))) {
      return withCors({ popup: null, error: 'Too many requests', code: 'RATE_LIMITED' }, 429)
    }
    const app = req.nextUrl.searchParams.get('app') === 'driver' ? 'driver' : 'user'
    await connectDB()
    const now = new Date()
    const b: any = await Banner.findOne({
      targetScreen: 'popup', isActive: true, app: { $in: [app, 'both'] }, imageUrl: { $nin: [null, ''] },
      $and: [
        { $or: [{ startsAt: null }, { startsAt: { $exists: false } }, { startsAt: { $lte: now } }] },
        { $or: [{ endsAt: null }, { endsAt: { $exists: false } }, { endsAt: { $gte: now } }] },
      ],
    }).sort({ sortOrder: 1, createdAt: -1 }).lean()
    if (!b) return withCors({ popup: null })
    return withCors({
      popup: {
        id: String(b._id),
        title: String(b.title || '').slice(0, 120),
        imageUrl: String(b.imageUrl || '').slice(0, 500),
        linkUrl: String(b.linkUrl || '').slice(0, 500),
        buttonText: String(b.buttonText || '').slice(0, 30),
        showEvery: ['open', 'day', 'once'].includes(b.showEvery) ? b.showEvery : 'day',
      },
    })
  } catch (e: any) {
    console.error('[banners/popup]', e?.message)
    return withCors({ popup: null })
  }
}
