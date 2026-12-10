export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { driverIncentives } from '@/lib/incentives'

export async function OPTIONS() { return corsOptions() }

// GET → every active incentive with THIS driver's real progress, and whether
// this period's reward was already paid to their wallet (lib/incentives).
export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)
    await connectDB()
    return withCors({ incentives: await driverIncentives(String((payload as any).id)) })
  } catch (e: any) {
    console.error('[api/auth/driver/incentives]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
