export const dynamic = 'force-dynamic'
import { withCors, corsOptions } from '@/lib/cors'
import { NextRequest } from 'next/server'
import { getRazorpayConfig, razorpayModeRefusal } from '@/lib/razorpay'
import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import { requireAuth } from '@/lib/auth'
import { isDemoAccount } from '@/lib/review-access'

export async function OPTIONS() { return corsOptions() }

// GET /api/payment/config → public-safe payment config for the app.
// Returns which methods are enabled + the Razorpay public keyId (NO secret).
// Razorpay shows as disabled for a caller who may not pay in the active mode
// (lib/razorpay razorpayModeRefusal: test mode in production unless a demo
// account; live mode for a demo account). No token = a real account.
export async function GET(req: NextRequest) {
  try {
    const cfg = await getRazorpayConfig()
    await connectDB()
    const s: any = await Settings.findOne({ key: 'global' }).lean()
    const pay = s?.payment || {}
    const p: any = requireAuth(req)
    const demo = p?.id && (p.type === 'driver' || p.type === 'user') ? await isDemoAccount(p.type === 'driver' ? 'driver' : 'rider', p.id) : false
    const enabled = cfg.enabled && !razorpayModeRefusal(cfg.mode, demo)
    return withCors({
      razorpay: { enabled, keyId: enabled ? cfg.keyId : '', mode: cfg.mode },
      cashEnabled: pay.cashEnabled !== false,
      walletEnabled: pay.walletEnabled !== false,
    })
  } catch {
    return withCors({ razorpay: { enabled: false, keyId: '', mode: 'test' }, cashEnabled: true, walletEnabled: true })
  }
}
