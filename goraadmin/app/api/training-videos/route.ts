export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { guardAdmin } from '@/lib/admin-guard'
import { auditAdmin } from '@/lib/admin-audit'
import { requireAdmin } from '@/lib/auth'
import { getSettingsAsync, invalidateSettingsCache } from '@/lib/settings'
import { trainingVideosFrom, cleanTrainingVideos, thumbnailOf, TRAINING_MAX } from '@/lib/training-videos'

// Batch D16: captain training videos (lib/training-videos).
// GET → { videos: [{ id, title, description, url, active, thumbnail }], max }
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  const videos = trainingVideosFrom((await getSettingsAsync())?.driverTraining)
  return NextResponse.json({ videos: videos.map(v => ({ ...v, thumbnail: thumbnailOf(v.url) })), max: TRAINING_MAX })
}

// PUT { videos: [...] } — the whole list, in the order captains see it.
export async function PUT(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const c = cleanTrainingVideos(await req.json().catch(() => null))
    if ('error' in c) return NextResponse.json({ error: c.error }, { status: 400 })
    await connectDB()
    const before = trainingVideosFrom((await getSettingsAsync())?.driverTraining)
    await Settings.updateOne({ key: 'global' }, { $set: { driverTraining: c.value } }, { upsert: true })
    invalidateSettingsCache()
    const on = c.value.filter(v => v.active).length
    await auditAdmin(req, await requireAdmin(req), 'driver_training.save', {
      target: 'driverTraining',
      summary: `Training videos: ${c.value.length} (${on} shown to captains)`,
      details: { before: before.map(v => v.title), after: c.value.map(v => v.title) },
    })
    return NextResponse.json({ videos: c.value.map(v => ({ ...v, thumbnail: thumbnailOf(v.url) })), max: TRAINING_MAX })
  } catch (e) {
    console.error('[api/training-videos]', e)
    return NextResponse.json({ error: 'Could not save the videos' }, { status: 500 })
  }
}
