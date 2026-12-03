export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { requireActiveDriver, bumpTokenVersion } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() { return corsOptions() }

// POST → { success } — "Log out from all devices": ends every session of this
// driver, this one included (tokenVersion bumped; the app then signs out).
export async function POST(req: NextRequest) {
  const a = await requireActiveDriver(req)
  if (!a.ok) return withCors({ error: a.error, code: a.code }, a.status)
  await bumpTokenVersion('driver', a.id)
  const res = withCors({ success: true })
  res.cookies.set('driver_token', '', { httpOnly: true, path: '/', maxAge: 0 })
  return res
}
