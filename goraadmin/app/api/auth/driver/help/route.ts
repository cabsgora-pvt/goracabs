export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import HelpRequest from '@/models/HelpRequest'
import { requireActiveDriver } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { crowKm } from '@/lib/eta'
import {
  HELP_TYPES, HELP_KEYS, HELP_OPEN_MIN, helpSettings, expireOldHelp, isLive, notifyNearby, helpView,
} from '@/lib/driver-help'

export async function OPTIONS() { return corsOptions() }

// Batch D15: Captain Help Center (lib/driver-help).
//
// GET → { enabled, radiusKm, walletBalance, types: [{key, label, fee}],
//         mine: my request (open / accepted, or done in the last 2 h) | null,
//         helping: the request I accepted | null,
//         nearby: open requests within radiusKm of me, nearest first }
export async function GET(req: NextRequest) {
  try {
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    await connectDB()
    const me = String(auth.id)
    const d: any = await Driver.findById(me).select('walletBalance currentLat currentLng isDemo status').lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    const s = await helpSettings()
    await expireOldHelp()
    const now = new Date()
    const meId = new mongoose.Types.ObjectId(me)
    const [mine, helping, open] = await Promise.all([
      HelpRequest.findOne({ driverId: meId, $or: [{ status: { $in: ['open', 'accepted'] } }, { status: 'done', doneAt: { $gte: new Date(now.getTime() - 2 * 3600_000) } }] })
        .sort({ createdAt: -1 }).lean(),
      HelpRequest.findOne({ helperId: meId, status: 'accepted' }).sort({ acceptedAt: -1 }).lean(),
      d.currentLat != null && d.currentLng != null
        ? HelpRequest.find({ status: 'open', driverId: { $ne: meId }, declinedBy: { $ne: me }, isDemo: d.isDemo === true ? true : { $ne: true } })
          .sort({ createdAt: -1 }).limit(100).lean()
        : Promise.resolve([] as any[]),
    ])
    const from = d.currentLat != null && d.currentLng != null ? { lat: d.currentLat, lng: d.currentLng } : null
    const kmTo = (h: any) => from && typeof h.lat === 'number' && typeof h.lng === 'number'
      ? Math.round(crowKm(from, { lat: h.lat, lng: h.lng }) * 10) / 10 : null
    const nearby = (open as any[]).filter(h => isLive(h, now))
      .map(h => ({ h, km: kmTo(h) }))
      .filter(x => x.km != null && x.km <= s.radiusKm)
      .sort((a, b) => (a.km as number) - (b.km as number))
      .slice(0, 20)
      .map(x => helpView(x.h, me, { km: x.km }))
    // The asker sees where their helper is (and how far).
    let mineView: any = null
    if (mine) {
      const extra: Record<string, any> = {}
      if ((mine as any).status === 'accepted' && (mine as any).helperId) {
        const hd: any = await Driver.findById((mine as any).helperId).select('currentLat currentLng').lean()
        if (hd?.currentLat != null && hd?.currentLng != null) {
          extra.helperLat = hd.currentLat
          extra.helperLng = hd.currentLng
          if (typeof (mine as any).lat === 'number') extra.helperKm = Math.round(crowKm({ lat: hd.currentLat, lng: hd.currentLng }, { lat: (mine as any).lat, lng: (mine as any).lng }) * 10) / 10
        }
      }
      mineView = helpView(mine, me, extra)
    }
    return withCors({
      enabled: s.enabled,
      radiusKm: s.radiusKm,
      walletBalance: Math.round((Number(d.walletBalance) || 0) * 100) / 100,
      types: HELP_TYPES.map(t => ({ key: t.key, label: t.label, fee: d.isDemo === true ? 0 : s.fees[t.key] || 0 })),
      mine: mineView,
      helping: helping ? helpView(helping, me, { km: kmTo(helping) }) : null,
      nearby,
    })
  } catch (e: any) {
    console.error('[api/auth/driver/help GET]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}

// POST { type, note?, lat, lng } → { success, request, notified }
// One open / accepted request per captain. Paid help (fee > 0) needs that much
// in the wallet now; it is taken only when the captain confirms the help.
export async function POST(req: NextRequest) {
  try {
    const auth = await requireActiveDriver(req)
    if (!auth.ok) return withCors({ error: auth.error, code: auth.code }, auth.status)
    await connectDB()
    const me = String(auth.id)
    const b = await req.json().catch(() => ({}))
    const type = String(b?.type || '')
    if (!HELP_KEYS.includes(type)) return withCors({ error: 'Choose what the problem is', code: 'BAD_TYPE' }, 400)
    const lat = Number(b?.lat), lng = Number(b?.lng)
    if (!Number.isFinite(lat) || !Number.isFinite(lng) || Math.abs(lat) > 90 || Math.abs(lng) > 180 || (lat === 0 && lng === 0)) {
      return withCors({ error: 'Your location is needed so nearby captains can find you. Turn on location and try again.', code: 'NO_LOCATION' }, 400)
    }
    const s = await helpSettings()
    if (!s.enabled) return withCors({ error: 'The Help Center is turned off right now.', code: 'HELP_OFF' }, 409)
    const d: any = await Driver.findById(me).select('name phone status walletBalance zoneId isDemo').lean()
    if (!d) return withCors({ error: 'Driver not found' }, 404)
    if (d.status !== 'approved') return withCors({ error: 'Your account is not approved yet', code: 'NOT_APPROVED' }, 403)
    const active = await HelpRequest.exists({ driverId: d._id, status: { $in: ['open', 'accepted'] }, $or: [{ expiresAt: null }, { expiresAt: { $gt: new Date() } }, { status: 'accepted' }] })
    if (active) return withCors({ error: 'You already have a help request. Cancel it to ask again.', code: 'HELP_ACTIVE' }, 409)
    const fee = d.isDemo === true ? 0 : s.fees[type] || 0
    if (fee > 0 && (Number(d.walletBalance) || 0) < fee) {
      return withCors({ error: `This help costs ₹${fee} from your wallet. Add money to your wallet first.`, code: 'LOW_WALLET', fee, walletBalance: d.walletBalance || 0 }, 409)
    }
    const now = new Date()
    const h: any = await HelpRequest.create({
      driverId: d._id, askerName: d.name || '', askerPhone: d.phone || '',
      type, note: String(b?.note || '').trim().slice(0, 300),
      lat, lng, zoneId: d.zoneId ? String(d.zoneId) : undefined,
      isDemo: d.isDemo === true ? true : undefined,
      status: 'open', expiresAt: new Date(now.getTime() + HELP_OPEN_MIN * 60_000), fee,
    })
    const notified = await notifyNearby(h.toObject(), s.radiusKm).catch(() => 0)
    if (notified) await HelpRequest.updateOne({ _id: h._id }, { $set: { notified } })
    return withCors({ success: true, request: helpView(h.toObject(), me), notified })
  } catch (e: any) {
    console.error('[api/auth/driver/help POST]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
