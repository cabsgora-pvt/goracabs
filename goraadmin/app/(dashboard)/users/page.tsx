'use client'
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { StatsCard } from '@/components/ui/stats-card'
import { Badge } from '@/components/ui/badge'
import { Modal } from '@/components/ui/modal'
import { Toast } from '@/components/ui/toast'
import { PageHeader } from '@/components/ui/page-header'
import { Pager } from '@/components/ui/pager'
import { ConfirmDialog } from '@/components/ui/confirm-dialog'
import { Users, UserCheck, UserX, UserPlus, Search, Eye, Ban, Trash2 } from 'lucide-react'

const LIMIT = 50

export default function UsersPage() {
  const [users, setUsers] = useState<any[]>([])
  const [total, setTotal] = useState(0)
  const [counts, setCounts] = useState<Record<string, number>>({})
  const [page, setPage] = useState(1)
  const [deleting, setDeleting] = useState<any | null>(null)
  // The rider waiting for a block / unblock confirmation.
  const [blocking, setBlocking] = useState<any | null>(null)
  const [ready, setReady] = useState(false)
  const [loading, setLoading] = useState(true)
  const [search, setSearch] = useState('')
  const [statusFilter, setStatusFilter] = useState('all')
  // Set by dashboard links (?filter=held / ?filter=negative)
  const [quickFilter, setQuickFilter] = useState<string>('')
  useEffect(() => { setQuickFilter(new URLSearchParams(window.location.search).get('filter') || ''); setReady(true) }, [])
  const [showAddModal, setShowAddModal] = useState(false)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' | 'info' } | null>(null)
  const [newUser, setNewUser] = useState({ name: '', phone: '', email: '' })

  const fetchUsers = () => {
    setLoading(true)
    const params = new URLSearchParams({ page: String(page), limit: String(LIMIT) })
    if (statusFilter !== 'all') params.set('status', statusFilter)
    if (quickFilter) params.set('filter', quickFilter)
    if (search) params.set('search', search)
    fetch(`/api/users?${params}`)
      .then(r => r.json())
      .then(d => { setUsers(d.users || []); setTotal(d.total || 0); setCounts(d.counts || {}); setLoading(false) })
      .catch(() => setLoading(false))
  }

  useEffect(() => { if (ready) fetchUsers() }, [statusFilter, quickFilter, page, ready]) // eslint-disable-line react-hooks/exhaustive-deps

  // Search runs on the server (Enter); the rows are this page of results.
  const filtered = users

  const stats = {
    total: counts.all || 0,
    active: counts.active || 0,
    blocked: counts.blocked || 0,
  }

  const deleteUser = async (id: string) => {
    const res = await fetch(`/api/users/${id}`, { method: 'DELETE' })
    if (res.ok) {
      setDeleting(null)
      fetchUsers()
      setToast({ msg: 'User deleted', type: 'success' })
    } else {
      const d = await res.json().catch(() => ({}))
      setToast({ msg: d.error || 'Delete failed', type: 'error' })
    }
  }

  const toggleBlock = async (id: string, current: string) => {
    const newStatus = current === 'blocked' ? 'active' : 'blocked'
    try {
      const res = await fetch(`/api/users/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ status: newStatus }),
      })
      const d = await res.json().catch(() => ({}))
      if (res.ok) {
        setUsers(prev => prev.map(u => u._id === id ? { ...u, status: newStatus } : u))
        setToast({ msg: 'User status updated', type: 'success' })
      } else {
        // e.g. 409 ON_LIVE_RIDE — the rider is on a ride right now.
        setToast({ msg: d.error || `Could not ${newStatus === 'blocked' ? 'block' : 'unblock'} the user`, type: 'error' })
      }
    } catch (e: any) {
      setToast({ msg: e?.message || 'Failed', type: 'error' })
    }
    setBlocking(null)
  }

  const handleAdd = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!newUser.name || !newUser.phone || !newUser.email) {
      setToast({ msg: 'Please fill all required fields', type: 'error' })
      return
    }
    const res = await fetch('/api/users', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(newUser),
    })
    if (res.ok) {
      setShowAddModal(false)
      setNewUser({ name: '', phone: '', email: '' })
      setToast({ msg: 'User added successfully', type: 'success' })
      fetchUsers()
    } else {
      const d = await res.json()
      setToast({ msg: d.error || 'Failed to add user', type: 'error' })
    }
  }

  return (
    <div>
      <Header title="Users" />
      {quickFilter && (
        <div className="px-6 pt-4">
          <span className="inline-flex items-center gap-2 bg-primary/10 text-primary text-xs font-semibold px-3 py-1.5 rounded-full">
            Showing: {({ held: 'Riders on hold' } as Record<string, string>)[quickFilter] || quickFilter}
            <button type="button" aria-label="Clear filter" onClick={() => { setPage(1); setQuickFilter(''); window.history.replaceState(null, '', window.location.pathname) }} className="hover:text-red-600">✕</button>
          </span>
        </div>
      )}
      <div className="p-6 space-y-6">
        <PageHeader
          title="Users"
          subtitle="Manage all registered users"
          action={
            <button
              type="button"
              onClick={() => setShowAddModal(true)}
              className="flex items-center gap-2 px-4 py-2 bg-primary text-white rounded-lg text-sm font-medium hover:bg-primary-dark"
            >
              <UserPlus className="w-4 h-4" /> Add User
            </button>
          }
        />

        <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-4 gap-4">
          <StatsCard icon={Users} label="Total Users" value={stats.total} iconColor="text-blue-600" iconBg="bg-blue-50" />
          <StatsCard icon={UserCheck} label="Active" value={stats.active} iconColor="text-green-600" iconBg="bg-green-50" />
          <StatsCard icon={UserX} label="Blocked" value={stats.blocked} iconColor="text-red-600" iconBg="bg-red-50" />
          <StatsCard icon={UserPlus} label="New Today" value={counts.newToday || 0} iconColor="text-purple-600" iconBg="bg-purple-50" />
        </div>

        <div className="bg-white rounded-xl border border-gray-100 shadow-sm">
          <div className="p-4 border-b border-gray-100 flex flex-wrap gap-3 items-center">
            <div className="flex items-center gap-2 bg-gray-50 border border-gray-200 rounded-lg px-3 py-2 flex-1 min-w-48">
              <Search className="w-4 h-4 text-gray-400" />
              <input
                value={search}
                onChange={e => setSearch(e.target.value)}
                onKeyDown={e => { if (e.key === 'Enter') { if (page === 1) fetchUsers(); else setPage(1) } }}
                placeholder="Search name, phone, email (Enter)"
                aria-label="Search users"
                className="bg-transparent text-sm outline-none w-full"
              />
            </div>
            <select
              aria-label="Filter by status"
              value={statusFilter}
              onChange={e => { setPage(1); setStatusFilter(e.target.value) }}
              className="border border-gray-200 rounded-lg px-3 py-2 text-sm text-gray-700 bg-white focus:outline-none focus:ring-2 focus:ring-blue-500"
            >
              <option value="all">All Status</option>
              <option value="active">Active</option>
              <option value="blocked">Blocked</option>
            </select>
          </div>

          {loading ? (
            <div className="flex items-center justify-center py-12">
              <div className="w-6 h-6 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
            </div>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead>
                  <tr className="bg-gray-50 border-b border-gray-100">
                    {['User', 'Phone', 'Email', 'Total Rides', 'Wallet', 'Status', 'Join Date', 'Actions'].map(h => (
                      <th key={h} className="text-left text-xs font-semibold text-gray-500 uppercase tracking-wide px-4 py-3">{h}</th>
                    ))}
                  </tr>
                </thead>
                <tbody className="divide-y divide-gray-50">
                  {filtered.map(u => (
                    <tr key={u._id} className="hover:bg-gray-50">
                      <td className="px-4 py-3">
                        <div className="flex items-center gap-3">
                          <div className="w-8 h-8 rounded-full bg-blue-100 flex items-center justify-center text-blue-700 font-semibold text-xs">
                            {u.name?.charAt(0) || '?'}
                          </div>
                          <span className="font-medium text-gray-800">{u.name} {u.isDemo && <span data-demo-badge className="ml-1.5 px-1.5 py-0.5 rounded bg-amber-100 text-amber-800 text-[10px] font-bold align-middle" title="Store reviewer demo account: kept out of real dispatch, payments and totals">DEMO</span>}</span>
                        </div>
                      </td>
                      <td className="px-4 py-3 text-gray-600">{u.phone}</td>
                      <td className="px-4 py-3 text-gray-600">{u.email}</td>
                      <td className="px-4 py-3 text-gray-800 font-medium">{u.totalRides || 0}</td>
                      <td className="px-4 py-3 text-gray-800">₹{u.walletBalance || 0}</td>
                      <td className="px-4 py-3"><Badge status={u.status} /></td>
                      <td className="px-4 py-3 text-gray-500">{u.createdAt ? new Date(u.createdAt).toLocaleDateString() : '—'}</td>
                      <td className="px-4 py-3">
                        <div className="flex items-center gap-2">
                          <a href={`/users/${u._id}`} className="p-1.5 hover:bg-blue-50 rounded-lg text-blue-600" title="View">
                            <Eye className="w-4 h-4" />
                          </a>
                          <button
                            type="button"
                            onClick={() => setBlocking(u)} data-block-user={u._id}
                            className={`p-1.5 rounded-lg ${u.status !== 'blocked' ? 'hover:bg-red-50 text-red-500' : 'hover:bg-green-50 text-green-600'}`}
                            title={u.status !== 'blocked' ? 'Block' : 'Unblock'}
                          >
                            <Ban className="w-4 h-4" />
                          </button>
                          <button
                            type="button"
                            onClick={() => setDeleting(u)}
                            className="p-1.5 hover:bg-red-50 rounded-lg text-red-500"
                            title="Delete"
                          >
                            <Trash2 className="w-4 h-4" />
                          </button>
                        </div>
                      </td>
                    </tr>
                  ))}
                  {filtered.length === 0 && (
                    <tr><td colSpan={8} className="text-center text-gray-400 py-12">No users found</td></tr>
                  )}
                </tbody>
              </table>
            </div>
          )}
          <div className="px-4 border-t border-gray-100">
            <Pager page={page} limit={LIMIT} total={total} onPage={setPage} noun={['rider', 'riders']} />
          </div>
        </div>
      </div>

      {blocking && (
        <ConfirmDialog
          title={blocking.status === 'blocked' ? 'Unblock rider' : 'Block rider'}
          confirmLabel={blocking.status === 'blocked' ? 'Unblock' : 'Block'}
          tone={blocking.status === 'blocked' ? 'primary' : 'danger'}
          message={blocking.status === 'blocked'
            ? <>Unblock rider <strong>{blocking.name || blocking.phone}</strong>? They can sign in and book again.</>
            : <>Block rider <strong>{blocking.name || blocking.phone}</strong>? They are signed out and can&apos;t book. A rider on a live ride can&apos;t be blocked until it ends.</>}
          onConfirm={() => toggleBlock(blocking._id, blocking.status)} onClose={() => setBlocking(null)} />
      )}
      {deleting && (
        <ConfirmDialog title="Delete rider" confirmLabel="Delete rider"
          message={<>Delete rider <strong>{deleting.name || deleting.phone}</strong>? This cannot be undone.</>}
          onConfirm={() => deleteUser(deleting._id)} onClose={() => setDeleting(null)} />
      )}

      {showAddModal && (
        <Modal title="Add New User" onClose={() => setShowAddModal(false)}>
          <form onSubmit={handleAdd} className="space-y-4">
            <div>
              <label className="block text-sm font-medium text-gray-700 mb-1">Full Name *</label>
              <input required value={newUser.name} onChange={e => setNewUser({ ...newUser, name: e.target.value })}
                className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" placeholder="Enter full name" />
            </div>
            <div>
              <label className="block text-sm font-medium text-gray-700 mb-1">Phone *</label>
              <input required value={newUser.phone} onChange={e => setNewUser({ ...newUser, phone: e.target.value })}
                className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" placeholder="+91 XXXXX XXXXX" />
            </div>
            <div>
              <label className="block text-sm font-medium text-gray-700 mb-1">Email *</label>
              <input required type="email" value={newUser.email} onChange={e => setNewUser({ ...newUser, email: e.target.value })}
                className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm focus:outline-none focus:ring-2 focus:ring-blue-500" placeholder="user@example.com" />
            </div>
            <div className="flex gap-3 pt-2">
              <button type="button" onClick={() => setShowAddModal(false)}
                className="flex-1 border border-gray-300 text-gray-700 rounded-lg py-2 text-sm font-medium hover:bg-gray-50">Cancel</button>
              <button type="submit"
                className="flex-1 bg-primary text-white rounded-lg py-2 text-sm font-medium hover:bg-primary-dark">Add User</button>
            </div>
          </form>
        </Modal>
      )}

      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
