export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { getSettingsAsync } from '@/lib/settings'
import { trainingVideosFrom, videoForApp } from '@/lib/training-videos'

export async function OPTIONS() { return corsOptions() }

// Batch D16: the training videos a captain sees ("how to use the app"), in the
// admin's order. Any signed-in captain — new ones still registering too.
// GET → { videos: [{ id, title, description, url, youtubeId, thumbnail }] }
export async function GET(req: NextRequest) {
  try {
    if (!requireDriverAuth(req)) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()
    const videos = trainingVideosFrom((await getSettingsAsync())?.driverTraining).filter(v => v.active).map(videoForApp)
    return withCors({ videos })
  } catch (e) {
    console.error('[api/auth/driver/training-videos]', e)
    return withCors({ error: 'Could not load the videos' }, 500)
  }
}
