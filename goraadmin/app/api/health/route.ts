export const dynamic = 'force-dynamic'
import { NextResponse } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import { cronState } from '@/lib/cron-beat'

// Liveness + DB check for uptime monitors / the deploy script. Public, and
// deliberately says nothing beyond up/down (no versions, hosts or errors).
// `cron` is 'ok' | 'starting' | 'stale' | 'step_errors' (lib/cron-beat): an
// uptime monitor can alert on anything but "ok"/"starting". It never changes
// the status code — a just-restarted app must still pass the deploy check.
export async function GET() {
  const started = Date.now()
  try {
    await Promise.race([
      (async () => {
        await connectDB()
        await mongoose.connection.db!.admin().command({ ping: 1 })
      })(),
      new Promise((_, rej) => setTimeout(() => rej(new Error('timeout')), 5000)),
    ])
    return NextResponse.json({ ok: true, db: 'up', cron: cronState(), ms: Date.now() - started }, { headers: { 'Cache-Control': 'no-store' } })
  } catch {
    return NextResponse.json({ ok: false, db: 'down', cron: cronState() }, { status: 503, headers: { 'Cache-Control': 'no-store' } })
  }
}
