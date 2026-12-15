import { NextRequest } from 'next/server'
import mongoose from 'mongoose'
import { guardAdmin } from '@/lib/admin-guard'
import { requireAdminPassword } from '@/lib/admin-password'
import { requireAdmin } from '@/lib/auth'
import { connectDB } from '@/lib/mongodb'
import User from '@/models/User'
import WalletTransaction from '@/models/WalletTransaction'
import { auditAdminBody } from '@/lib/admin-audit'
import { adminAdjustToken } from '@/lib/admin-adjust-key'

// GET /api/wallet/admin?userId=  → { balance, transactions } (admin user-detail page)
export async function GET(req: NextRequest) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const userId = req.nextUrl.searchParams.get('userId')
    if (!userId) return Response.json({ error: 'userId required' }, { status: 400 })
    const user = await User.findById(userId).select('walletBalance name phone').lean() as any
    if (!user) return Response.json({ error: 'User not found' }, { status: 404 })
    const transactions = await WalletTransaction.find({ userId }).sort({ createdAt: -1 }).limit(100).lean()
    return Response.json({ balance: user.walletBalance || 0, transactions })
  } catch (e: any) {
    console.error('[api/wallet/admin]', e)
    return Response.json({ error: e.message }, { status: 500 })
  }
}

// POST /api/wallet/admin  body: { userId, amount, type: 'credit'|'debit', note, requestId? }
// Admin manually increases/decreases a user's balance. A reason (note) is
// required; the row records which admin did it (ref `admin:<email>`). The
// change is one atomic $inc — a debit only applies while the balance covers it.
// requestId (lib/admin-adjust-key): a retry of an adjust that already went
// through moves no money and answers { balance, duplicate: true }.
export async function POST(req: NextRequest) {
  try {
    // A manual credit/debit is real money: the admin confirms it with their
    // password (5-minute window), and every adjust is in the audit log.
    const denied = await guardAdmin(req); if (denied) return denied
    const pwdDenied = await requireAdminPassword(req); if (pwdDenied) return pwdDenied
    await auditAdminBody(req, (await requireAdmin(req)), 'rider.wallet.adjust', undefined)
    const admin: any = (await requireAdmin(req))
    const adminEmail = String(admin?.email || admin?.id || 'unknown')
    await connectDB()
    const { userId, amount, type, note, requestId } = await req.json()
    const token = adminAdjustToken(requestId)
    if (token === false) return Response.json({ error: 'Invalid requestId' }, { status: 400 })
    const amt = Math.round(Number(amount) || 0)
    const reason = typeof note === 'string' ? note.trim().slice(0, 300) : ''
    if (!userId || !mongoose.isValidObjectId(userId) || amt <= 0 || amt > 100000 || !['credit', 'debit'].includes(type)) {
      return Response.json({ error: 'userId, amount (1-100000) and valid type required' }, { status: 400 })
    }
    if (!reason) return Response.json({ error: 'A reason is required' }, { status: 400 })

    const filter: any = { _id: userId }
    if (type === 'debit') filter.walletBalance = { $gte: amt }
    const update: any = { $inc: { walletBalance: type === 'credit' ? amt : -amt } }
    if (token) { filter.walletRechargeRefs = { $ne: token }; update.$push = { walletRechargeRefs: token } }
    const user: any = await User.findOneAndUpdate(filter, update, { returnDocument: 'after' })
      .select('walletBalance').lean()
    if (!user) {
      if (token) {
        const done: any = await User.findOne({ _id: userId, walletRechargeRefs: token }).select('walletBalance').lean()
        if (done) return Response.json({ balance: done.walletBalance || 0, duplicate: true })
      }
      const exists = await User.exists({ _id: userId })
      if (!exists) return Response.json({ error: 'User not found' }, { status: 404 })
      return Response.json({ error: 'Amount exceeds balance' }, { status: 400 })
    }
    await WalletTransaction.create({
      userId: user._id, type, amount: amt, balanceAfter: user.walletBalance,
      note: `${type === 'credit' ? 'Added by admin' : 'Deducted by admin'}: ${reason}`, source: 'admin',
      ref: `admin:${adminEmail}`,
    })
    return Response.json({ balance: user.walletBalance })
  } catch (e: any) {
    return Response.json({ error: e.message }, { status: 400 })
  }
}
