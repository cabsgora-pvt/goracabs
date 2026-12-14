export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { guardAdmin } from '@/lib/admin-guard'
import { smsCaps, smsUsage } from '@/lib/otp'

// GET → { caps: { hourly, daily }, usage: { lastHour, last24h }, capHit }
// OTP SMS sent in the last hour / 24 hours against the global caps (lib/otp);
// capHit is the last time a cap refused a send (null if never).
export async function GET(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  await connectDB()
  const s: any = await Settings.findOne({ key: 'global' }).select('sms smsCapHit').lean()
  const caps = smsCaps(s?.sms || {})
  const usage = await smsUsage()
  return NextResponse.json({ caps, usage, capHit: s?.smsCapHit || null })
}
