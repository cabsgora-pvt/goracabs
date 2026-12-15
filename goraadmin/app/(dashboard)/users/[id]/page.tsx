'use client'
import { useState, useEffect, useRef } from 'react'
import { useParams, useRouter } from 'next/navigation'
import { Header } from '@/components/header'
import { Badge } from '@/components/ui/badge'
import { Toast } from '@/components/ui/toast'
import { ConfirmDialog } from '@/components/ui/confirm-dialog'
import { ArrowLeft, Phone, Mail, Calendar, TrendingUp, Wallet, Car, Ban, Trash2, MapPin, CreditCard, User } from 'lucide-react'
import Link from 'next/link'
import { EditAccountButton, HoldCard } from '@/components/account-admin'
import { RiderPhotoCard } from '@/components/account-admin-extra'
import { makeAdjustRequestIds } from '@/lib/adjust-request-id'

export default function UserDetailPage() {
  const { id } = useParams()
  const router = useRouter()
  const [user, setUser] = useState<any>(null)
  const [recentRides, setRecentRides] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)
  const [imgModal, setImgModal] = useState<string | null>(null)
  // Wallet
  const [wTxns, setWTxns] = useState<any[]>([])
  const [wAmount, setWAmount] = useState('')
  const [wType, setWType] = useState<'credit' | 'debit'>('credit')
  const [wNote, setWNote] = useState('')
  const [wBusy, setWBusy] = useState(false)
  const adjustIds = useRef(makeAdjustRequestIds())
  // Server total of completed, paid rides (GET /api/users/[id]).
  const [totalSpent, setTotalSpent] = useState<number | null>(null)
  // Waiting for the admin's confirmation: a wallet adjust, or block/unblock.
  const [confirmWallet, setConfirmWallet] = useState<{ amt: number; type: 'credit' | 'debit'; note: string } | null>(null)
  const [confirmBlock, setConfirmBlock] = useState(false)

  const loadWallet = () => fetch(`/api/wallet/admin?userId=${id}`).then(r => r.json())
    .then(d => { if (d.balance != null) { setUser((u: any) => u ? { ...u, walletBalance: d.balance } : u); setWTxns(d.transactions || []) } }).catch(() => {})

  useEffect(() => {
    fetch(`/api/users/${id}`)
      .then(r => r.json())
      .then(d => { setUser(d.user); setRecentRides(d.recentRides || []); setTotalSpent(typeof d.totalSpent === 'number' ? d.totalSpent : null); setLoading(false) })
      .catch(() => setLoading(false))
    loadWallet()
  }, [id])

  // Apply asks first (confirmation dialog), then the password prompt.
  const askAdjustWallet = () => {
    const amt = Math.round(Number(wAmount) || 0)
    if (amt <= 0) { setToast({ msg: 'Enter a valid amount', type: 'error' }); return }
    if (!wNote.trim()) { setToast({ msg: 'A reason is required', type: 'error' }); return }
    setConfirmWallet({ amt, type: wType, note: wNote })
  }

  const adjustWallet = async () => {
    if (!confirmWallet) return
    const { amt, type, note } = confirmWallet
    setWBusy(true)
    try {
      const res = await fetch('/api/wallet/admin', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ userId: id, amount: amt, type, note, requestId: adjustIds.current.idFor(`${type}|${amt}|${note}`) }),
      })
      const d = await res.json().catch(() => ({}))
      if (res.ok) {
        adjustIds.current.done()
        setWAmount(''); setWNote(''); await loadWallet()
        setToast(d.duplicate
          ? { msg: 'This adjustment was already applied — nothing added again', type: 'success' }
          : { msg: `Wallet ${type === 'credit' ? 'credited' : 'debited'} ₹${amt}`, type: 'success' })
      }
      else setToast({ msg: d.error || 'Failed', type: 'error' })
    } catch (e: any) { setToast({ msg: e?.message || 'Failed', type: 'error' }) }
    setWBusy(false)
    setConfirmWallet(null)
  }

  const toggleBlock = async () => {
    const newStatus = user.status === 'blocked' ? 'active' : 'blocked'
    try {
      const res = await fetch(`/api/users/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ status: newStatus }),
      })
      const d = await res.json().catch(() => ({}))
      if (res.ok) {
        setUser((u: any) => ({ ...u, status: newStatus }))
        setToast({ msg: `User ${newStatus}`, type: 'success' })
      } else {
        setToast({ msg: d.error || `Could not ${newStatus === 'blocked' ? 'block' : 'unblock'} the user`, type: 'error' })
      }
    } catch (e: any) {
      setToast({ msg: e?.message || 'Failed', type: 'error' })
    }
    setConfirmBlock(false)
  }

  const deleteUser = async () => {
    if (!confirm(`Delete this user? This cannot be undone.`)) return
    const res = await fetch(`/api/users/${id}`, { method: 'DELETE' })
    if (res.ok) {
      setToast({ msg: 'User deleted', type: 'success' })
      setTimeout(() => router.push('/users'), 1000)
    } else {
      const d = await res.json().catch(() => ({}))
      setToast({ msg: d.error || 'Delete failed', type: 'error' })
    }
  }

  if (loading) return (
    <div>
      <Header title="User Profile" />
      <div className="p-6 flex items-center justify-center h-64">
        <div className="w-8 h-8 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
      </div>
    </div>
  )

  if (!user) return (
    <div>
      <Header title="User Not Found" />
      <div className="p-6"><p className="text-gray-500">User not found.</p></div>
    </div>
  )

  const fields = [
    { icon: User,       label: 'Full Name',    value: user.name },
    { icon: Phone,      label: 'Phone',        value: user.phone },
    { icon: Mail,       label: 'Email',        value: user.email },
    { icon: MapPin,     label: 'City',         value: user.city },
    { icon: CreditCard, label: 'ID Number',    value: user.idNumber },
    { icon: Calendar,   label: 'Joined',       value: user.createdAt ? new Date(user.createdAt).toLocaleDateString('en-IN', { day:'2-digit', month:'short', year:'numeric' }) : '—' },
  ]

  return (
    <div>
      <Header title="User Profile" />
      <div className="p-6 space-y-6">
        {/* Back + title */}
        <div className="flex items-center gap-3">
          <Link href="/users" className="p-2 hover:bg-gray-100 rounded-lg text-gray-600">
            <ArrowLeft className="w-5 h-5" />
          </Link>
          <h1 className="text-xl font-bold text-gray-900">User Profile</h1>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">

          {/* ── Left: profile card ── */}
          <div className="space-y-4">

            {/* Profile photo + basic info */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-6">
              <div className="text-center mb-5">
                {user.profilePicUrl ? (
                  <img
                    src={user.profilePicUrl}
                    alt="Profile"
                    className="w-24 h-24 rounded-full object-cover mx-auto mb-3 border-4 border-blue-100 cursor-pointer hover:opacity-90"
                    onClick={() => setImgModal(user.profilePicUrl)}
                  />
                ) : (
                  <div className="w-24 h-24 rounded-full bg-blue-100 flex items-center justify-center text-blue-700 font-bold text-4xl mx-auto mb-3">
                    {user.name?.charAt(0)?.toUpperCase() || '?'}
                  </div>
                )}
                <h2 className="text-lg font-bold text-gray-900">{user.name || 'No name yet'}</h2>
                <Badge status={user.status} className="mt-2" />
              </div>

              {/* All signup fields */}
              <div className="space-y-3">
                {fields.map(({ icon: Icon, label, value }) => value ? (
                  <div key={label} className="flex items-start gap-3 text-sm">
                    <Icon className="w-4 h-4 text-gray-400 mt-0.5 flex-shrink-0" />
                    <div>
                      <p className="text-xs text-gray-400">{label}</p>
                      <p className="text-gray-800 font-medium">{value}</p>
                    </div>
                  </div>
                ) : null)}
              </div>

              {/* Actions */}
              <div className="mt-5 space-y-2">
                <EditAccountButton
                  title="Edit rider"
                  url={`/api/users/${id}`}
                  value={user}
                  onSaved={(u: any) => setUser((old: any) => ({ ...old, ...u }))}
                  onToast={setToast}
                  fields={[
                    { key: 'name', label: 'Full name' },
                    { key: 'phone', label: 'Phone (10 digits)', type: 'tel', half: true },
                    { key: 'email', label: 'Email', type: 'email', half: true },
                    { key: 'city', label: 'City', half: true },
                    { key: 'gender', label: 'Gender', type: 'select', half: true, options: [{ value: 'male', label: 'Male' }, { value: 'female', label: 'Female' }, { value: 'other', label: 'Other' }] },
                    { key: 'idNumber', label: 'ID number' },
                  ]}
                />
                <button
                  type="button"
                  onClick={() => setConfirmBlock(true)}
                  data-block-user
                  className={`w-full flex items-center justify-center gap-2 py-2 rounded-lg text-sm font-medium ${
                    user.status !== 'blocked'
                      ? 'bg-red-50 text-red-600 hover:bg-red-100 border border-red-200'
                      : 'bg-green-50 text-green-700 hover:bg-green-100 border border-green-200'
                  }`}
                >
                  <Ban className="w-4 h-4" />
                  {user.status !== 'blocked' ? 'Block User' : 'Unblock User'}
                </button>
                <button
                  type="button"
                  onClick={deleteUser}
                  className="w-full flex items-center justify-center gap-2 py-2 rounded-lg text-sm font-medium bg-red-600 text-white hover:bg-red-700"
                >
                  <Trash2 className="w-4 h-4" />
                  Delete User
                </button>
              </div>
            </div>

            <HoldCard doc={user} url={`/api/users/${id}/hold`} isDriver={false} onToast={setToast}
              onChanged={(h: any) => setUser((u: any) => ({ ...u, accountHold: h }))} />

            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4">
              <p className="text-sm font-semibold text-gray-800 mb-3">Photos</p>
              <div className="grid grid-cols-2 gap-3">
                <RiderPhotoCard userId={String(id)} label="Profile photo" field="profilePicUrl" url={user.profilePicUrl || user.profilePic}
                  onSaved={(u: any) => setUser((old: any) => ({ ...old, ...u }))} onToast={setToast} />
                <RiderPhotoCard userId={String(id)} label="ID proof" field="idPhotoUrl" url={user.idPhotoUrl}
                  onSaved={(u: any) => setUser((old: any) => ({ ...old, ...u }))} onToast={setToast} />
              </div>
            </div>

            {/* ID Proof image */}
            {user.idPhotoUrl && (
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4">
                <p className="text-sm font-semibold text-gray-700 mb-3">ID Proof</p>
                <img
                  src={user.idPhotoUrl}
                  alt="ID Proof"
                  className="w-full rounded-lg object-cover cursor-pointer hover:opacity-90 border border-gray-100"
                  onClick={() => setImgModal(user.idPhotoUrl)}
                />
                <p className="text-xs text-gray-400 mt-2 text-center">Click to enlarge</p>
              </div>
            )}
          </div>

          {/* ── Right: stats + rides ── */}
          <div className="lg:col-span-2 space-y-4">

            {/* Stats cards */}
            <div className="grid grid-cols-3 gap-4">
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
                <Car className="w-7 h-7 text-blue-600 mb-2" />
                <p className="text-2xl font-bold text-gray-900">{user.totalRides || 0}</p>
                <p className="text-xs text-gray-500 mt-1">Total Rides</p>
              </div>
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
                <TrendingUp className="w-7 h-7 text-green-600 mb-2" />
                <p className="text-2xl font-bold text-gray-900" data-total-spent>{totalSpent == null ? '—' : `₹${totalSpent.toLocaleString()}`}</p>
                <p className="text-xs text-gray-500 mt-1">Total Spent</p>
              </div>
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
                <Wallet className="w-7 h-7 text-purple-600 mb-2" />
                <p className="text-2xl font-bold text-gray-900">₹{user.walletBalance || 0}</p>
                <p className="text-xs text-gray-500 mt-1">Wallet Balance</p>
              </div>
            </div>

            {/* Recent rides */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4">Recent Rides</h3>
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="border-b border-gray-100">
                      {['Route', 'Service', 'Fare', 'Payment', 'Status', 'Date'].map(h => (
                        <th key={h} className="text-left text-xs text-gray-500 font-semibold pb-3">{h}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-50">
                    {recentRides.map((r: any) => (
                      <tr key={r._id} className="hover:bg-gray-50">
                        <td className="py-2.5 text-gray-500 text-xs max-w-[180px] truncate">{r.pickupAddress} → {r.dropAddress}</td>
                        <td className="py-2.5 text-gray-600 capitalize">{r.service}</td>
                        <td className="py-2.5 font-medium">₹{r.fare}</td>
                        <td className="py-2.5 text-gray-500 capitalize">{r.paymentMode}</td>
                        <td className="py-2.5"><Badge status={r.status} /></td>
                        <td className="py-2.5 text-gray-500 text-xs">{r.createdAt ? new Date(r.createdAt).toLocaleDateString() : '—'}</td>
                      </tr>
                    ))}
                    {recentRides.length === 0 && (
                      <tr><td colSpan={6} className="text-center text-gray-400 py-8">No rides yet</td></tr>
                    )}
                  </tbody>
                </table>
              </div>
            </div>

            {/* ── Wallet ── */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <div className="flex items-center justify-between mb-4">
                <h3 className="font-semibold text-gray-800 flex items-center gap-2"><Wallet className="w-4 h-4 text-purple-600" /> Wallet</h3>
                <span className="text-lg font-bold text-purple-700">₹{user.walletBalance || 0}</span>
              </div>

              {/* Adjust balance */}
              <div className="bg-gray-50 rounded-lg p-3 mb-4">
                <p className="text-xs font-semibold text-gray-600 mb-2">Adjust balance (with note)</p>
                <div className="flex flex-wrap gap-2 items-center">
                  <select aria-label="Adjustment type" title="Adjustment type" value={wType} onChange={e => setWType(e.target.value as any)} className="border border-gray-300 rounded-lg px-2 py-1.5 text-sm">
                    <option value="credit">Add (+)</option>
                    <option value="debit">Deduct (−)</option>
                  </select>
                  <input type="number" min="1" placeholder="Amount ₹" value={wAmount} onChange={e => setWAmount(e.target.value)}
                    className="border border-gray-300 rounded-lg px-2 py-1.5 text-sm w-28" />
                  <input type="text" placeholder="Note (e.g. refund for ride)" value={wNote} onChange={e => setWNote(e.target.value)}
                    className="border border-gray-300 rounded-lg px-2 py-1.5 text-sm flex-1 min-w-[160px]" />
                  <button type="button" onClick={askAdjustWallet} disabled={wBusy} data-wallet-apply
                    className="bg-[#405189] text-white px-4 py-1.5 rounded-lg text-sm font-semibold disabled:opacity-50">{wBusy ? '…' : 'Apply'}</button>
                </div>
                <p className="text-[11px] text-gray-400 mt-2">Note shown to the user inside their wallet transactions.</p>
              </div>

              {/* Transactions */}
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead><tr className="border-b border-gray-100">
                    {['Type', 'Amount', 'Note', 'Source', 'Balance', 'Date'].map(h => (
                      <th key={h} className="text-left text-xs text-gray-500 font-semibold pb-2">{h}</th>
                    ))}
                  </tr></thead>
                  <tbody className="divide-y divide-gray-50">
                    {wTxns.map((t: any) => (
                      <tr key={t._id} className="hover:bg-gray-50">
                        <td className="py-2"><span className={t.type === 'credit' ? 'text-green-600 font-semibold' : 'text-red-600 font-semibold'}>{t.type === 'credit' ? 'Credit' : 'Debit'}</span></td>
                        <td className="py-2 font-medium">{t.type === 'credit' ? '+' : '−'}₹{t.amount}</td>
                        <td className="py-2 text-gray-600 max-w-[180px] truncate">{t.note}</td>
                        <td className="py-2 text-gray-500 capitalize">{t.source}</td>
                        <td className="py-2 text-gray-500">₹{t.balanceAfter}</td>
                        <td className="py-2 text-gray-500 text-xs">{t.createdAt ? new Date(t.createdAt).toLocaleDateString() : '—'}</td>
                      </tr>
                    ))}
                    {wTxns.length === 0 && (<tr><td colSpan={6} className="text-center text-gray-400 py-6">No transactions yet</td></tr>)}
                  </tbody>
                </table>
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* Image lightbox */}
      {imgModal && (
        <div
          className="fixed inset-0 bg-black/80 z-50 flex items-center justify-center p-4"
          onClick={() => setImgModal(null)}
        >
          <img src={imgModal} alt="Preview" className="max-w-full max-h-full rounded-xl object-contain" />
          <button type="button" className="absolute top-4 right-4 text-white text-3xl font-bold" onClick={() => setImgModal(null)}>×</button>
        </div>
      )}

      {confirmWallet && (
        <ConfirmDialog
          title={confirmWallet.type === 'credit' ? 'Add to wallet' : 'Deduct from wallet'}
          confirmLabel={confirmWallet.type === 'credit' ? `Add ₹${confirmWallet.amt}` : `Deduct ₹${confirmWallet.amt}`}
          tone={confirmWallet.type === 'credit' ? 'primary' : 'danger'}
          message={<>{confirmWallet.type === 'credit' ? 'Add' : 'Deduct'} <b>₹{confirmWallet.amt}</b> {confirmWallet.type === 'credit' ? 'to' : 'from'} {user?.name || 'this rider'}&apos;s wallet? Reason: <i>{confirmWallet.note}</i>. You&apos;ll be asked for your password.</>}
          onConfirm={adjustWallet}
          onClose={() => setConfirmWallet(null)}
        />
      )}
      {confirmBlock && user && (
        <ConfirmDialog
          title={user.status === 'blocked' ? 'Unblock rider' : 'Block rider'}
          confirmLabel={user.status === 'blocked' ? 'Unblock' : 'Block'}
          tone={user.status === 'blocked' ? 'primary' : 'danger'}
          message={user.status === 'blocked'
            ? <>Unblock <b>{user.name || 'this rider'}</b>? They can sign in and book again.</>
            : <>Block <b>{user.name || 'this rider'}</b>? They are signed out and can&apos;t book. A rider on a live ride can&apos;t be blocked until it ends.</>}
          onConfirm={toggleBlock}
          onClose={() => setConfirmBlock(false)}
        />
      )}
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
