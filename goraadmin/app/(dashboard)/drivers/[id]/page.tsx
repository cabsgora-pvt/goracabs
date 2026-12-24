'use client'
import { useState, useEffect, useRef } from 'react'
import { useParams } from 'next/navigation'
import { Header } from '@/components/header'
import { Badge } from '@/components/ui/badge'
import { Modal } from '@/components/ui/modal'
import { Toast } from '@/components/ui/toast'
import { ConfirmDialog } from '@/components/ui/confirm-dialog'
import { Pager } from '@/components/ui/pager'
import { refreshAlerts } from '@/components/admin-alerts'
import { ReviewBadge, VehicleDocs, VehicleReviewActions, fmtWhen } from '@/components/vehicle-review'
import {
  ArrowLeft, Phone, Car, Star, TrendingUp, DollarSign,
  CheckCircle, XCircle, Mail, MapPin, CreditCard, FileText,
  Trash2, Ban, CalendarClock, ArrowDownToLine, SlidersHorizontal,
  ShieldAlert, ShieldCheck, Plus, Pencil, Activity, BookOpen,
} from 'lucide-react'

const LEDGER_LIMIT = 25
const LEDGER_LABEL: Record<string, string> = {
  ride_earning: 'Ride earning', commission: 'Commission', recharge: 'Recharge / bonus', withdrawal: 'Withdrawal',
  subscription: 'Captain Pass', cod_remittance: 'COD remittance', withdrawal_hold: 'Withdrawal hold',
  withdrawal_released: 'Withdrawal released', admin_credit: 'Admin credit', admin_debit: 'Admin debit', split_reversal: 'Split reversal',
  cancellation_fee: 'Cancellation fee', incentive: 'Incentive bonus',
}
const fmtIst = (d?: string) => d ? new Date(d).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' }) : '—'

/** Dispatch fairness numbers (models/Driver dispatchStats, rolling 24 h) and the offer cool-down. */
function DispatchCard({ driver }: { driver: any }) {
  const st = driver.dispatchStats || {}
  const cool = driver.offerCooldownUntil ? new Date(driver.offerCooldownUntil) : null
  const cooling = !!cool && cool.getTime() > Date.now()
  const offers = Number(st.offers || 0), accepts = Number(st.accepts || 0)
  const rate = offers ? Math.round((accepts / offers) * 100) : null
  return (
    <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
      <h3 className="font-semibold text-gray-800 mb-1 flex items-center gap-2"><Activity className="w-4 h-4" /> Dispatch (last 24 h)</h3>
      <p className="text-xs text-gray-400 mb-3">{st.windowStart ? `Window started ${fmtIst(st.windowStart)}` : 'No offers recorded yet'}</p>
      <div className="grid grid-cols-2 sm:grid-cols-5 gap-3 text-center">
        {[['Offers', st.offers], ['Accepts', st.accepts], ['Rejects', st.rejects], ['Cancels', st.cancels]].map(([l, v]) => (
          <div key={String(l)} className="bg-gray-50 rounded-lg py-2">
            <p className="text-lg font-bold text-gray-900">{Number(v || 0)}</p>
            <p className="text-xs text-gray-500">{l}</p>
          </div>
        ))}
        <div className="bg-gray-50 rounded-lg py-2">
          <p className="text-lg font-bold text-gray-900">{rate === null ? '—' : `${rate}%`}</p>
          <p className="text-xs text-gray-500">Accept rate</p>
        </div>
      </div>
      <p className={`mt-3 text-sm ${cooling ? 'text-amber-700' : 'text-gray-500'}`}>
        {cooling
          ? `Offer cool-down until ${fmtIst(cool!.toISOString())} — too many rejects; the driver still sees the open pool but gets no direct offers.`
          : 'No offer cool-down.'}
      </p>
      {/* Fix s2: fake GPS (C7), expired documents (C8), dropped rides sent back to dispatch (C5). */}
      <div className="mt-3 pt-3 border-t border-gray-100 space-y-1 text-sm" data-trip-safety>
        <p className={Number(driver.mockLocationCount) > 0 ? 'text-red-700 font-medium' : 'text-gray-500'}>
          Fake GPS: {Number(driver.mockLocationCount) > 0 ? `${driver.mockLocationCount} time${driver.mockLocationCount > 1 ? 's' : ''}, last ${fmtIst(driver.mockLocationAt)}` : 'never seen'}
        </p>
        <p className={(driver.docsExpired || []).length ? 'text-red-700 font-medium' : 'text-gray-500'}>
          Expired documents: {(driver.docsExpired || []).length
            ? (driver.docsExpired as any[]).map(x => `${x.name || x.type} (${x.expiry})`).join(', ')
            : 'none'}
        </p>
        <p className={Number(driver.reassignedCancels) > 0 ? 'text-amber-700' : 'text-gray-500'}>
          Rides dropped before the trip (sent to another driver): {Number(driver.reassignedCancels || 0)}
        </p>
        <GoHomeLine driver={driver} />
      </div>
    </div>
  )
}

const GO_HOME_END: Record<string, string> = {
  driver: 'turned off by the driver', arrived: 'reached the place', completed_near: 'a ride dropped them near it',
  expired: 'time limit reached', disabled: 'feature turned off',
}

/** Go Home / destination mode (lib/go-home): on now (towards where, until when), else how it last ended. */
function GoHomeLine({ driver }: { driver: any }) {
  const g = driver.goHome
  const istDay = new Date(Date.now() + 5.5 * 3600e3).toISOString().slice(0, 10)
  const usesToday = driver.goHomeUses?.day === istDay ? Number(driver.goHomeUses.count || 0) : 0
  const on = !!g?.active && !!g.expiresAt && new Date(g.expiresAt).getTime() > Date.now()
  return (
    <p className={on ? 'text-blue-700 font-medium' : 'text-gray-500'} data-go-home>
      Go Home: {on
        ? `on — towards ${g.address || `${Number(g.lat).toFixed(4)}, ${Number(g.lng).toFixed(4)}`} until ${fmtIst(g.expiresAt)}`
        : g?.endReason ? `off (last use ${GO_HOME_END[g.endReason] || g.endReason}${g.endedAt ? `, ${fmtIst(g.endedAt)}` : ''})` : 'never used'}
      {` · ${usesToday} use${usesToday === 1 ? '' : 's'} today`}
    </p>
  )
}

/** Wallet ledger: every Transaction / WalletTransaction of the driver, newest first. */
function LedgerCard({ id, refreshKey }: { id: string; refreshKey: number }) {
  const [rows, setRows] = useState<any[]>([])
  const [total, setTotal] = useState(0)
  const [page, setPage] = useState(1)
  const [loading, setLoading] = useState(true)
  useEffect(() => {
    setLoading(true)
    fetch(`/api/drivers/${id}/ledger?page=${page}&limit=${LEDGER_LIMIT}`).then(r => r.json())
      .then(d => { setRows(d.rows || []); setTotal(d.total || 0); setLoading(false) })
      .catch(() => setLoading(false))
  }, [id, page, refreshKey])
  return (
    <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
      <h3 className="font-semibold text-gray-800 mb-3 flex items-center gap-2"><BookOpen className="w-4 h-4" /> Wallet ledger</h3>
      <div className="overflow-x-auto">
        <table className="w-full text-sm">
          <thead>
            <tr className="bg-gray-50 border-b border-gray-100 text-left text-xs text-gray-500 uppercase">
              <th className="px-3 py-2">When (IST)</th><th className="px-3 py-2">Type</th><th className="px-3 py-2">Description</th>
              <th className="px-3 py-2 text-right">Amount</th><th className="px-3 py-2 text-right">Balance after</th>
            </tr>
          </thead>
          <tbody className="divide-y divide-gray-50">
            {loading && rows.length === 0 ? (
              <tr><td colSpan={5} className="px-3 py-6 text-center text-gray-400">Loading…</td></tr>
            ) : rows.length === 0 ? (
              <tr><td colSpan={5} className="px-3 py-6 text-center text-gray-400">No wallet movements yet</td></tr>
            ) : rows.map(r => (
              <tr key={r.source + r._id}>
                <td className="px-3 py-2 whitespace-nowrap text-gray-600">{fmtIst(r.at)}</td>
                <td className="px-3 py-2 text-xs">{LEDGER_LABEL[r.type] || r.type}</td>
                <td className="px-3 py-2 text-gray-600 max-w-sm">
                  {r.description || '—'}
                  {r.rideId && <Link href={`/rides/${r.rideId}`} className="ml-2 text-xs text-blue-600 hover:underline">ride</Link>}
                </td>
                <td className={`px-3 py-2 text-right font-medium whitespace-nowrap ${r.amount < 0 ? 'text-red-600' : 'text-green-700'}`}>
                  {r.amount < 0 ? '−' : '+'}₹{Math.abs(r.amount).toLocaleString('en-IN')}
                </td>
                <td className="px-3 py-2 text-right text-gray-700 whitespace-nowrap">{r.balanceAfter === undefined || r.balanceAfter === null ? '—' : `₹${Number(r.balanceAfter).toLocaleString('en-IN')}`}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <Pager page={page} limit={LEDGER_LIMIT} total={total} onPage={setPage} noun={['entry', 'entries']} />
    </div>
  )
}
import Link from 'next/link'
import { EditAccountButton, HoldCard, ZoneCard } from '@/components/account-admin'
import { DriverDocModal } from '@/components/account-admin-extra'
import { DriverFleetSelect } from '@/components/driver-fleet-select'
import { lowerTierNames } from '@/lib/vehicle-tiers-client'
import { makeAdjustRequestIds } from '@/lib/adjust-request-id'

/**
 * Does the vehicle meet its type's rules (server: lib/vehicle-check), and the
 * "also takes lower-tier rides" switch — shown only when the type has lower
 * tiers (same category, lower level) in the vehicle types list.
 */
function VehicleCheckCard({ driver, check, types, onSaved, onToast }: {
  driver: any
  check: { type: string | null; problems: string[]; rules: string } | null
  types: any[]
  onSaved: (d: any) => void
  onToast: (t: { msg: string; type: 'success' | 'error' }) => void
}) {
  const [busy, setBusy] = useState(false)
  const typeName = driver.selectedVehicleTypeName || driver.vehicleType || ''
  const lower = lowerTierNames(types, driver.selectedVehicleTypeName || driver.vehicleType)
  // Batch D13/D14: which lower tiers the driver takes, one by one. A driver
  // who switched lower tiers on before the per-tier choice takes all of them.
  const takenTiers: string[] = driver.acceptLowerTiers !== true ? []
    : Array.isArray(driver.lowerTiersAccepted) ? lower.filter((t: string) => driver.lowerTiersAccepted.includes(t)) : lower
  const setTier = async (tier: string, on: boolean) => {
    const next = on ? Array.from(new Set([...takenTiers, tier])) : takenTiers.filter(t => t !== tier)
    setBusy(true)
    try {
      const res = await fetch(`/api/drivers/${driver._id}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ lowerTiersAccepted: lower.filter((t: string) => next.includes(t)) }) })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) onToast({ msg: d.error || 'Could not save', type: 'error' })
      else { onSaved(d); onToast({ msg: next.length ? `Takes ${next.join(', ')} rides too` : 'Lower-tier rides off', type: 'success' }) }
    } catch { onToast({ msg: 'Could not save', type: 'error' }) }
    setBusy(false)
  }
  const problems = check?.problems || []
  return (
    <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4">
      <p className="text-sm font-semibold text-gray-800 flex items-center gap-2 mb-2">
        {problems.length ? <ShieldAlert className="w-4 h-4 text-red-600" /> : <ShieldCheck className="w-4 h-4" />} Vehicle check
      </p>
      {!typeName ? (
        <p className="text-sm text-gray-400">No vehicle type chosen yet.</p>
      ) : !check?.type ? (
        <p className="text-sm text-amber-700">Vehicle type &ldquo;{typeName}&rdquo; is not in the vehicle types list — rules can&apos;t be checked.</p>
      ) : (
        <>
          <p className="text-xs text-gray-500 mb-2">
            {driver.vehicleModel || 'Model not given'} · {driver.vehicleYear ? `${driver.vehicleYear} model` : 'model year not given'}
            {' · '}{check.rules ? `${check.type} rules: ${check.rules}` : `${check.type} has no vehicle rules`}
          </p>
          {problems.length ? (
            <ul className="text-sm text-red-700 bg-red-50 border border-red-200 rounded-lg p-3 list-disc pl-8 space-y-0.5">
              {problems.map((p, i) => <li key={i}>{p}</li>)}
            </ul>
          ) : (
            <p className="text-sm text-green-700 bg-green-50 border border-green-200 rounded-lg px-3 py-2">✓ Meets {check.type} rules</p>
          )}
        </>
      )}
      {lower.length > 0 && (
        <div className="mt-3 text-sm text-gray-700" data-lower-tiers>
          <p>Also takes lower-tier rides</p>
          <p className="text-xs text-gray-400 mb-1.5">The rider pays the fare of the tier they booked; the driver earns from that fare. The driver can change this in the app (Preferences).</p>
          <div className="flex flex-wrap gap-3">
            {lower.map((t: string) => (
              <label key={t} className="flex items-center gap-1.5 cursor-pointer">
                <input type="checkbox" checked={takenTiers.includes(t)} disabled={busy}
                  aria-label={`Also takes ${t} rides`} title={`Also takes ${t} rides`}
                  onChange={e => setTier(t, e.target.checked)} />
                {t}
              </label>
            ))}
          </div>
        </div>
      )}
    </div>
  )
}

/** R2: renewed documents the captain sent from the app (lib/doc-renewal),
 *  waiting for an admin. Approve makes the renewed copy the document (and the
 *  active vehicle's copy); reject asks the captain to send it again. */
function DocRenewalsCard({ driver, onChanged, onToast }: {
  driver: any; onChanged: () => void; onToast: (msg: string, type: 'success' | 'error') => void
}) {
  const [approve, setApprove] = useState<any | null>(null)
  const [reject, setReject] = useState<any | null>(null)
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const list: any[] = Array.isArray(driver?.docRenewals) ? driver.docRenewals : []
  if (!list.length) return null
  const send = async (r: any, action: 'approve' | 'reject', why = '') => {
    setBusy(true)
    try {
      const res = await fetch(`/api/drivers/${driver._id}/documents/renewals`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ type: r.type, action, ...(why ? { reason: why } : {}) }),
      })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { onToast(d.error || 'Failed', 'error'); return false }
      onToast(action === 'approve'
        ? `${d.name || r.name} renewal approved${(d.docsExpired || []).length ? ` — still expired: ${d.docsExpired.map((x: any) => x.name).join(', ')}` : ''}`
        : `${d.name || r.name} renewal rejected`, action === 'approve' ? 'success' : 'error')
      onChanged()
      return true
    } finally { setBusy(false) }
  }
  const current = (type: string) => {
    const exp = (driver.docsExpired || []).find((x: any) => x.type === type)
    const doc = (driver.documents || []).find((x: any) => x.type === type)
    return { expiry: exp?.expiry || doc?.expiryDate || '', number: doc?.number || '', expired: !!exp }
  }
  return (
    <div className="bg-white rounded-xl border border-amber-200 shadow-sm p-5">
      <h3 className="font-semibold text-gray-800 mb-1 flex items-center gap-2"><CalendarClock className="w-4 h-4 text-amber-600" /> Document renewals</h3>
      <p className="text-xs text-gray-500 mb-4">Renewed copies the captain sent from the app. Check the photos and the new expiry date. Until you approve, the old document stays as it is{(driver.docsExpired || []).length ? ' and the captain cannot go online' : ''}.</p>
      <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
        {list.map((r: any) => {
          const cur = current(r.type)
          return (
            <div key={r.type} className="border border-gray-200 rounded-lg overflow-hidden">
              <div className={r.backUrl ? 'grid grid-cols-2 gap-px bg-gray-100' : ''}>
                {[{ label: 'Front', url: r.frontUrl }, ...(r.backUrl ? [{ label: 'Back', url: r.backUrl }] : [])].map((img: any, i: number) => (
                  <a key={i} href={img.url} target="_blank" rel="noopener noreferrer" className="block relative">
                    <img src={img.url} alt={`${r.name} ${img.label} (renewal)`} className="w-full h-32 object-cover bg-gray-100" />
                    <span className="absolute bottom-0 left-0 bg-black/50 text-white text-[9px] px-1 rounded-tr">{img.label}</span>
                  </a>
                ))}
              </div>
              <div className="p-3 space-y-1 text-xs">
                <div className="flex items-center justify-between">
                  <p className="text-sm font-medium text-gray-800">{r.name || r.type}</p>
                  <Badge status={r.status === 'rejected' ? 'rejected' : 'pending'} />
                </div>
                <p className="text-gray-500">New expiry: <span className="font-semibold text-gray-800">{r.expiryDate || '—'}</span>
                  {cur.expiry && <> · now <span className={cur.expired ? 'text-red-600 font-medium' : 'text-gray-700'}>{cur.expiry}{cur.expired ? ' (expired)' : ''}</span></>}</p>
                <p className="text-gray-500">Number: <span className="font-medium text-gray-700">{r.number || (cur.number ? `${cur.number} (unchanged)` : '—')}</span></p>
                <p className="text-gray-500">Sent: {fmtIst(r.uploadedAt)}</p>
                {r.status === 'rejected' && <p className="text-red-600">Rejected{r.reason ? `: ${r.reason}` : ''} — waiting for the captain to send it again.</p>}
                {r.status === 'pending' && (
                  <div className="flex gap-2 pt-2">
                    <button type="button" disabled={busy} onClick={() => setApprove(r)}
                      className="flex-1 inline-flex items-center justify-center gap-1 px-3 py-1.5 rounded-lg text-xs font-semibold bg-green-600 text-white hover:bg-green-700 disabled:opacity-50">
                      <CheckCircle className="w-3.5 h-3.5" /> Approve</button>
                    <button type="button" disabled={busy} onClick={() => { setReason(''); setReject(r) }}
                      className="flex-1 inline-flex items-center justify-center gap-1 px-3 py-1.5 rounded-lg text-xs font-semibold bg-red-50 text-red-700 border border-red-200 hover:bg-red-100 disabled:opacity-50">
                      <XCircle className="w-3.5 h-3.5" /> Reject</button>
                  </div>
                )}
              </div>
            </div>
          )
        })}
      </div>
      {approve && (
        <ConfirmDialog title={`Approve ${approve.name} renewal`} tone="primary" confirmLabel="Approve"
          message={<>The renewed copy becomes the captain&apos;s {approve.name}, verified, valid until <strong>{approve.expiryDate}</strong>. Check the photos match that date first.</>}
          onClose={() => setApprove(null)}
          onConfirm={async () => { if (await send(approve, 'approve')) setApprove(null) }} />
      )}
      {reject && (
        <Modal title={`Reject ${reject.name} renewal`} onClose={() => !busy && setReject(null)} size="sm">
          <div className="space-y-3">
            <p className="text-sm text-gray-600">The captain is told the reason and asked to upload it again.</p>
            <textarea value={reason} onChange={e => setReason(e.target.value)} rows={3} maxLength={300} aria-label="Reason"
              placeholder="Reason, e.g. photo is blurred / expiry date does not match"
              className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm" />
            <div className="flex justify-end gap-2">
              <button type="button" onClick={() => setReject(null)} disabled={busy} className="px-4 py-2 border rounded-lg text-sm">Cancel</button>
              <button type="button" disabled={busy || !reason.trim()}
                onClick={async () => { if (await send(reject, 'reject', reason.trim())) setReject(null) }}
                className="px-4 py-2 bg-red-600 text-white rounded-lg text-sm font-semibold disabled:opacity-50">{busy ? 'Working…' : 'Reject'}</button>
            </div>
          </div>
        </Modal>
      )}
    </div>
  )
}

/**
 * The driver's vehicles (driver app → My vehicles; lib/driver-vehicles). A
 * vehicle the captain adds in the app waits for an admin to check its
 * documents (lib/vehicle-review): Approve / Reject here (a reject asks for the
 * reason the captain sees). Only an approved vehicle can be made active; the
 * active one is what dispatch uses. Approving does not switch it on — the
 * captain chooses. Support can delete one (audited) — never the last, and the
 * active one not during a ride (another approved one becomes active).
 */
function VehiclesCard({ driverId, vehicles, onChanged, onToast }: {
  driverId: string
  vehicles: any[]
  onChanged: (r: { vehicles: any[]; driver?: any }) => void
  onToast: (t: { msg: string; type: 'success' | 'error' }) => void
}) {
  const [confirm, setConfirm] = useState<any | null>(null)
  const remove = async (v: any) => {
    try {
      const res = await fetch(`/api/drivers/${driverId}/vehicles/${v.id}`, { method: 'DELETE' })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { onToast({ msg: d.error || 'Could not delete the vehicle', type: 'error' }); return }
      onChanged({ vehicles: d.vehicles || [], driver: d.driver })
      onToast({ msg: `Vehicle ${v.registrationNumber} deleted`, type: 'success' })
      setConfirm(null)
    } catch { onToast({ msg: 'Could not delete the vehicle', type: 'error' }) }
  }
  const fmtDate = (d?: string) => d ? new Date(d).toLocaleDateString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium' }) : '—'
  const waiting = vehicles.filter(v => v.reviewStatus === 'pending').length
  return (
    <div className={`bg-white rounded-xl border shadow-sm p-4 ${waiting ? 'border-amber-200' : 'border-gray-100'}`} data-vehicles-card>
      <p className="text-sm font-semibold text-gray-800 flex items-center gap-2 mb-1">
        <Car className="w-4 h-4" /> Vehicles <span className="text-xs font-normal text-gray-400">({vehicles.length})</span>
        {waiting > 0 && <span className="text-[11px] font-semibold bg-amber-100 text-amber-800 px-2 py-0.5 rounded-full">{waiting} to review</span>}
      </p>
      <p className="text-xs text-gray-400 mb-3">A vehicle the captain adds in the app waits for you to check its documents. They can use it only after you approve it.</p>
      {vehicles.length === 0 ? (
        <p className="text-sm text-gray-400">No vehicle added yet.</p>
      ) : (
        <div className="divide-y divide-gray-100">
          {vehicles.map(v => (
            <div key={v.id} className={`py-3 ${v.reviewStatus === 'pending' ? 'bg-amber-50/40 -mx-2 px-2 rounded-lg' : ''}`} data-testid={`vehicle-${v.id}`}>
              <div className="flex items-start justify-between gap-3">
                <div className="min-w-0">
                  <p className="text-sm font-semibold text-gray-900 flex items-center gap-2 flex-wrap">
                    <span className="font-mono tracking-wide">{v.registrationNumber || '—'}</span>
                    {v.active && <span className="text-[11px] font-semibold bg-green-100 text-green-700 px-2 py-0.5 rounded-full">Active</span>}
                    {v.owned !== false && <ReviewBadge status={v.reviewStatus} />}
                    {v.source === 'registration' && <span className="text-[11px] text-gray-400">from registration</span>}
                    {v.owned === false && <span className="text-[11px] text-gray-400">shared by {v.sharedFrom?.name || 'owner'} — follows the owner&apos;s vehicle ({v.reviewStatus === 'pending' ? 'waiting for review' : v.reviewStatus === 'rejected' ? 'not approved' : 'approved'})</span>}
                  </p>
                  <p className="text-xs text-gray-500">
                    {v.vehicleTypeName || '—'} · {v.model || 'model —'} · {v.year ? `${v.year} model` : 'year —'} · added {fmtDate(v.addedAt)}
                    {v.reviewStatus === 'pending' && v.reviewSubmittedAt && <> · sent {fmtWhen(v.reviewSubmittedAt)}</>}
                  </p>
                  {v.reviewStatus === 'rejected' && v.owned !== false && (
                    <p className="text-xs text-red-600 mt-0.5">Not approved{v.reviewNote ? `: ${v.reviewNote}` : ''}{v.reviewedBy ? ` — ${v.reviewedBy}` : ''}{v.reviewedAt ? `, ${fmtWhen(v.reviewedAt)}` : ''}. Waiting for the captain to upload the documents again.</p>
                  )}
                  {v.reviewStatus === 'approved' && v.reviewedAt && v.owned !== false && (
                    <p className="text-[11px] text-gray-400 mt-0.5">Approved{v.reviewedBy ? ` by ${v.reviewedBy}` : ''}, {fmtWhen(v.reviewedAt)}</p>
                  )}
                </div>
                <button type="button" onClick={() => setConfirm(v)} disabled={vehicles.length <= 1}
                  title={vehicles.length <= 1 ? 'The last vehicle cannot be deleted' : 'Delete vehicle'}
                  aria-label={`Delete vehicle ${v.registrationNumber}`}
                  className="p-1.5 rounded-lg text-red-600 hover:bg-red-50 disabled:opacity-30 disabled:hover:bg-transparent shrink-0">
                  <Trash2 className="w-4 h-4" />
                </button>
              </div>
              {v.owned !== false && (v.reviewStatus !== 'approved' || (Array.isArray(v.documents) && v.documents.length > 0)) && (
                <div className="mt-2"><VehicleDocs documents={v.documents || []} size={v.reviewStatus === 'pending' ? 'md' : 'sm'} /></div>
              )}
              {v.reviewStatus === 'pending' && v.owned !== false && (
                <div className="mt-2">
                  <VehicleReviewActions vehicle={v} url={`/api/drivers/${driverId}/vehicles/${v.id}/review`}
                    onToast={(msg, type) => onToast({ msg, type })}
                    onDone={(d) => { if (Array.isArray(d?.vehicles)) onChanged({ vehicles: d.vehicles }); else onChanged({ vehicles }); refreshAlerts() }} />
                </div>
              )}
            </div>
          ))}
        </div>
      )}
      {confirm && (
        <ConfirmDialog
          title="Delete vehicle"
          confirmLabel="Delete"
          message={<>
            Delete <strong>{confirm.registrationNumber}</strong> ({confirm.vehicleTypeName}{confirm.model ? `, ${confirm.model}` : ''}) from this driver&apos;s vehicles?
            {confirm.active && <span className="block mt-1 text-gray-500">It is the active vehicle: the driver&apos;s next approved vehicle becomes active. Not allowed during a ride.</span>}
          </>}
          onConfirm={() => remove(confirm)}
          onClose={() => setConfirm(null)}
        />
      )}
    </div>
  )
}

export default function DriverDetailPage() {
  const { id } = useParams()
  const [driver, setDriver] = useState<any>(null)
  const [recentRides, setRecentRides] = useState<any[]>([])
  const [subs, setSubs] = useState<any[]>([])
  const [withdrawals, setWithdrawals] = useState<any[]>([])
  const [loading, setLoading] = useState(true)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)
  const [vehicleTypeOptions, setVehicleTypeOptions] = useState<{ value: string; label: string }[]>([])
  const [docTypes, setDocTypes] = useState<any[]>([])
  // Document being edited (an existing one), or { add: true, type? } to add one.
  const [docEdit, setDocEdit] = useState<any | null>(null)
  const [prefNames, setPrefNames] = useState<Record<string, string>>({})
  const [vehicleTypes, setVehicleTypes] = useState<any[]>([])
  const [vehicleCheck, setVehicleCheck] = useState<{ type: string | null; problems: string[]; rules: string } | null>(null)
  const [vehicles, setVehicles] = useState<any[]>([])
  useEffect(() => {
    fetch('/api/vehicles/types').then(r => r.json()).then(d => {
      setVehicleTypes(d.types || [])
      setVehicleTypeOptions((d.types || []).map((v: any) => ({ value: v.name, label: v.name })))
    }).catch(() => {})
    fetch('/api/document-types?all=1').then(r => r.json()).then(d => setDocTypes(d.documents || [])).catch(() => {})
    fetch('/api/ride-preferences?all=1').then(r => r.json()).then(d => {
      const m: Record<string, string> = {}; for (const p of d.preferences || []) m[p.key] = p.name; setPrefNames(m)
    }).catch(() => {})
  }, [])
  const [rejectModal, setRejectModal] = useState(false)
  const [rejectReason, setRejectReason] = useState('')
  const [deleteModal, setDeleteModal] = useState(false)
  const [actionLoading, setActionLoading] = useState(false)
  const [wAmount, setWAmount] = useState('')
  const [wType, setWType] = useState<'credit' | 'debit'>('credit')
  const [wNote, setWNote] = useState('')
  const [wBusy, setWBusy] = useState(false)
  const adjustIds = useRef(makeAdjustRequestIds())
  const [wConfirm, setWConfirm] = useState(false)
  // Block / unblock waiting for the admin's confirmation.
  const [blockConfirm, setBlockConfirm] = useState<'block' | 'unblock' | null>(null)
  const [ledgerKey, setLedgerKey] = useState(0)
  const [allowTaxi, setAllowTaxi] = useState(true)
  const [allowRental, setAllowRental] = useState(true)
  const [allowOutstation, setAllowOutstation] = useState(true)
  const [allowHireDriver, setAllowHireDriver] = useState(true)
  const [allowDelivery, setAllowDelivery] = useState(true)
  const [prefsBusy, setPrefsBusy] = useState(false)
  const [photoBusy, setPhotoBusy] = useState(false)
  const [faceVerifications, setFaceVerifications] = useState<any[]>([])
  const [clearingLock, setClearingLock] = useState(false)

  const fetchDriver = () => {
    fetch(`/api/drivers/${id}`)
      .then(r => r.json())
      .then(d => { setDriver(d.driver); setRecentRides(d.recentRides || []); setSubs(d.subscriptions || []); setWithdrawals(d.withdrawals || []); setVehicleCheck(d.vehicleCheck || null); setVehicles(d.vehicles || []); setLoading(false) })
      .catch(() => setLoading(false))
    fetch(`/api/drivers/${id}/face-verifications`)
      .then(r => r.json())
      .then(d => setFaceVerifications(d.verifications || []))
      .catch(() => {})
  }

  const clearFaceLock = async () => {
    setClearingLock(true)
    try {
      const res = await fetch(`/api/drivers/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ faceVerificationRequired: false, faceVerificationReason: null }),
      })
      if (res.ok) { fetchDriver(); setToast({ msg: 'Verification lock cleared', type: 'success' }) }
      else setToast({ msg: 'Failed to clear lock', type: 'error' })
    } catch { setToast({ msg: 'Failed to clear lock', type: 'error' }) }
    setClearingLock(false)
  }

  useEffect(() => { fetchDriver() }, [id])

  useEffect(() => {
    if (!driver) return
    setAllowTaxi(driver.allowTaxi !== false)
    setAllowRental(driver.allowRental !== false)
    setAllowOutstation(driver.allowOutstation !== false)
    setAllowHireDriver(driver.allowHireDriver !== false)
    setAllowDelivery(driver.allowDelivery !== false)
  }, [driver])

  const saveServicePreferences = async () => {
    setPrefsBusy(true)
    try {
      const res = await fetch(`/api/drivers/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ allowTaxi, allowRental, allowOutstation, allowHireDriver, allowDelivery }),
      })
      if (res.ok) {
        fetchDriver()
        setToast({ msg: 'Service preferences saved', type: 'success' })
      } else {
        setToast({ msg: 'Failed to save service preferences', type: 'error' })
      }
    } catch {
      setToast({ msg: 'Failed to save service preferences', type: 'error' })
    }
    setPrefsBusy(false)
  }

  const uploadPhoto = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0]
    e.target.value = ''
    if (!file) return
    setPhotoBusy(true)
    try {
      const fd = new FormData()
      fd.append('file', file)
      const upRes = await fetch('/api/upload', { method: 'POST', body: fd })
      const upData = await upRes.json()
      if (!upRes.ok || !upData.url) {
        setToast({ msg: upData.error || 'Failed to upload photo', type: 'error' })
        setPhotoBusy(false)
        return
      }
      const putRes = await fetch(`/api/drivers/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ profilePicUrl: upData.url }),
      })
      if (putRes.ok) {
        fetchDriver()
        setToast({ msg: 'Profile photo updated', type: 'success' })
      } else {
        setToast({ msg: 'Failed to save profile photo', type: 'error' })
      }
    } catch {
      setToast({ msg: 'Failed to update profile photo', type: 'error' })
    }
    setPhotoBusy(false)
  }

  const approveDriver = async () => {
    setActionLoading(true)
    const res = await fetch(`/api/drivers/${id}/approve`, { method: 'POST' })
    if (res.ok) {
      setDriver((d: any) => ({ ...d, status: 'approved' }))
      setToast({ msg: 'Driver approved!', type: 'success' })
    }
    setActionLoading(false)
  }

  const rejectDriver = async () => {
    setActionLoading(true)
    const res = await fetch(`/api/drivers/${id}/reject`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ reason: rejectReason || 'Rejected by admin' }),
    })
    if (res.ok) {
      setDriver((d: any) => ({ ...d, status: 'rejected', rejectionReason: rejectReason }))
      setRejectModal(false)
      setRejectReason('')
      setToast({ msg: 'Driver rejected', type: 'error' })
    }
    setActionLoading(false)
  }

  // Block, or unblock back to the status the driver had before the block (the
  // server re-checks approval before 'approved'; a refusal comes back as a
  // notice and the driver is left pending).
  const blockDriver = async (unblock: boolean) => {
    setActionLoading(true)
    try {
      const patchRes = await fetch(`/api/drivers/${id}`, {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(unblock ? { unblock: true } : { status: 'blocked' }),
      })
      const d = await patchRes.json().catch(() => ({}))
      if (patchRes.ok) {
        const status = d.status || (unblock ? 'pending' : 'blocked')
        setDriver((x: any) => ({ ...x, status, ...(unblock ? {} : { isOnline: false }) }))
        setToast({ msg: d.unblockNotice || (unblock ? `Driver unblocked (${status})` : 'Driver blocked'), type: unblock && !d.unblockNotice ? 'success' : 'error' })
      } else {
        setToast({ msg: d.error || (unblock ? 'Could not unblock the driver' : 'Could not block the driver'), type: 'error' })
      }
    } catch (e: any) {
      setToast({ msg: e?.message || 'Failed', type: 'error' })
    }
    setBlockConfirm(null)
    setActionLoading(false)
  }

  const deleteDriver = async () => {
    setActionLoading(true)
    const res = await fetch(`/api/drivers/${id}`, { method: 'DELETE' })
    if (res.ok) {
      setToast({ msg: 'Driver deleted', type: 'error' })
      setTimeout(() => window.location.href = '/drivers', 1200)
    } else {
      const d = await res.json().catch(() => ({}))
      setToast({ msg: d.error || 'Delete failed', type: 'error' })
    }
    setActionLoading(false)
    setDeleteModal(false)
  }

  // Step 1: check the amount and open the confirmation; step 2 (confirmed) applies it.
  const askAdjustWallet = () => {
    const amount = Number(wAmount)
    if (!amount || amount <= 0) {
      setToast({ msg: 'Enter a valid amount', type: 'error' })
      return
    }
    setWConfirm(true)
  }

  const adjustWallet = async () => {
    const amount = Number(wAmount)
    if (!amount || amount <= 0) return
    setWBusy(true)
    try {
      const res = await fetch(`/api/drivers/${id}/wallet`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ amount, type: wType, note: wNote, requestId: adjustIds.current.idFor(`${wType}|${amount}|${wNote}`) }),
      })
      const d = await res.json()
      if (res.ok && d.success) {
        adjustIds.current.done()
        setWAmount('')
        setWNote('')
        setWConfirm(false)
        fetchDriver()
        setLedgerKey(k => k + 1)
        setToast({ msg: d.duplicate ? 'This adjustment was already applied — nothing added again' : `Wallet ${wType === 'credit' ? 'credited' : 'debited'}`, type: 'success' })
      } else {
        setToast({ msg: d.error || 'Failed to adjust wallet', type: 'error' })
      }
    } catch (e: any) {
      // e.g. 'Not saved: password not entered'
      setToast({ msg: e?.message || 'Failed to adjust wallet', type: 'error' })
    }
    setWBusy(false)
  }

  const verifyDoc = async (docId: string) => {
    const res = await fetch(`/api/drivers/${id}/documents/${docId}`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ status: 'verified' }),
    })
    if (res.ok) {
      const d = await res.json()
      setDriver(d.driver)
      setToast({ msg: 'Document verified', type: 'success' })
    }
  }

  const rejectDoc = async (docId: string) => {
    const res = await fetch(`/api/drivers/${id}/documents/${docId}`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ status: 'rejected' }),
    })
    if (res.ok) {
      const d = await res.json()
      setDriver(d.driver)
      setToast({ msg: 'Document rejected', type: 'error' })
    }
  }

  if (loading) return (
    <div><Header title="Driver Profile" />
      <div className="p-6 flex items-center justify-center h-64">
        <div className="w-8 h-8 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" />
      </div>
    </div>
  )

  if (!driver) return (
    <div><Header title="Driver Not Found" />
      <div className="p-6"><p className="text-gray-500">Driver not found.</p></div>
    </div>
  )

  // Admin-defined required documents this driver has not uploaded.
  const uploadedTypes = new Set((driver.documents || []).map((d: any) => String(d.type || d.name || '').toLowerCase()))
  const vt = String(driver.selectedVehicleTypeName || driver.vehicleType || '').toLowerCase()
  const missingDocs = docTypes.filter((t: any) => t.required && t.isActive !== false
    && (!t.vehicleTypes?.length || !vt || t.vehicleTypes.map((v: string) => v.toLowerCase()).includes(vt))
    && !uploadedTypes.has(String(t.key).toLowerCase()) && !uploadedTypes.has(String(t.name).toLowerCase()))
  const deleteDoc = async (doc: any) => {
    if (!confirm(`Remove ${doc.name} from this driver?`)) return
    const res = await fetch(`/api/drivers/${id}/documents/${doc._id}`, { method: 'DELETE' })
    const d = await res.json().catch(() => ({}))
    if (res.ok) { setDriver(d.driver); setToast({ msg: 'Document removed', type: 'success' }) }
    else setToast({ msg: d.error || 'Could not remove', type: 'error' })
  }

  return (
    <div>
      <Header title="Driver Profile" />
      <div className="p-6 space-y-6">
        <div className="flex items-center gap-3">
          <Link href="/drivers" className="p-2 hover:bg-gray-100 rounded-lg text-gray-600">
            <ArrowLeft className="w-5 h-5" />
          </Link>
          <h1 className="text-xl font-bold text-gray-900">Driver Profile</h1>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-3 gap-6">
          {/* Profile Card */}
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-6">
            <div className="text-center mb-6">
              {driver.profilePicUrl ? (
                <img
                  src={driver.profilePicUrl}
                  alt={driver.name || 'Driver'}
                  className="w-20 h-20 rounded-full object-cover mx-auto mb-3"
                />
              ) : (
                <div className="w-20 h-20 rounded-full bg-green-100 flex items-center justify-center text-green-700 font-bold text-3xl mx-auto mb-3">
                  {driver.name?.charAt(0) || '?'}
                </div>
              )}
              <div className="mb-3">
                <input
                  id="driver-photo-input"
                  type="file"
                  accept="image/*"
                  onChange={uploadPhoto}
                  aria-label="Choose profile photo"
                  title="Choose profile photo"
                  className="hidden"
                />
                <label
                  htmlFor="driver-photo-input"
                  className={`inline-flex items-center gap-1 px-3 py-1.5 bg-gray-50 text-gray-700 rounded-lg text-xs font-medium border border-gray-200 hover:bg-gray-100 cursor-pointer ${photoBusy ? 'opacity-50 pointer-events-none' : ''}`}>
                  {photoBusy ? 'Uploading…' : 'Change Photo'}
                </label>
              </div>
              <h2 className="text-lg font-bold text-gray-900">{driver.name || 'Unnamed'}</h2>
              <div className="mt-2"><Badge status={driver.status} /></div>
              {driver.rejectionReason && (
                <p className="mt-2 text-xs text-red-500 bg-red-50 rounded px-2 py-1">
                  Reason: {driver.rejectionReason}
                </p>
              )}
            </div>
            <div className="space-y-3">
              <div className="flex items-center gap-3 text-sm">
                <Phone className="w-4 h-4 text-gray-400" />
                <span className="text-gray-700">{driver.phone}</span>
              </div>
              {driver.email && (
                <div className="flex items-center gap-3 text-sm">
                  <Mail className="w-4 h-4 text-gray-400" />
                  <span className="text-gray-700">{driver.email}</span>
                </div>
              )}
              {(driver.state || driver.zoneName) && (
                <div className="flex items-center gap-3 text-sm">
                  <MapPin className="w-4 h-4 text-gray-400" />
                  <span className="text-gray-700">{[driver.zoneName, driver.state].filter(Boolean).join(', ')}</span>
                </div>
              )}
              {/* Last zone (city) changes — drivers change city themselves in
                  the app (lib/zone-switch), so the admin sees them here. */}
              {Array.isArray(driver.zoneHistory) && driver.zoneHistory.length > 0 && (
                <div data-zone-history className="ml-7 text-xs text-gray-500 space-y-0.5">
                  {driver.zoneHistory.slice(-3).reverse().map((h: any, i: number) => (
                    <p key={i}>
                      {(h.fromName || 'No zone')} → {(h.toName || 'No zone')} · {
                        h.by === 'driver' ? 'changed by the driver'
                          : h.by === 'driver_popup' ? 'driver said Yes to "Switch?"'
                          : h.by === 'auto' ? 'automatic zone'
                          : String(h.by || '').startsWith('request') ? 'request approved'
                          : 'admin'
                      }{h.at ? ` · ${new Date(h.at).toLocaleDateString()}` : ''}
                    </p>
                  ))}
                </div>
              )}
              <div className="flex items-center gap-3 text-sm">
                <Car className="w-4 h-4 text-gray-400" />
                {driver.driverOnly ? (
                  <div data-driver-only>
                    <p className="text-gray-700 font-semibold">Hire a Driver only</p>
                    <p className="text-gray-500 text-xs">No vehicle of their own: drives the customer&apos;s car</p>
                  </div>
                ) : (
                <div>
                  <p className="text-gray-700 font-mono">{driver.vehicleRegistrationNumber || driver.vehicleNumber || '—'}</p>
                  <p className="text-gray-500 text-xs">{driver.selectedVehicleTypeName || driver.vehicleType || '—'} • {driver.vehicleModel || '—'} • {driver.vehicleYear ? `${driver.vehicleYear} model` : 'year —'}</p>
                </div>
                )}
              </div>
              <div className="flex items-center gap-3 text-sm">
                <Star className="w-4 h-4 text-yellow-400 fill-yellow-400" />
                <span className="text-gray-700">{driver.rating > 0 ? driver.rating : 'No ratings yet'}</span>
              </div>
            </div>

            {/* Action buttons */}
            <div className="mt-5 space-y-2">
              <EditAccountButton
                title="Edit driver"
                url={`/api/drivers/${id}`}
                value={driver}
                onSaved={(d: any) => { setDriver((old: any) => ({ ...old, ...d })); fetchDriver() /* re-run the vehicle check */ }}
                onToast={setToast}
                fields={[
                  { key: '_personal', label: 'Personal', type: 'section' },
                  { key: 'name', label: 'Full name' },
                  { key: 'phone', label: 'Phone (10 digits)', type: 'tel', half: true },
                  { key: 'email', label: 'Email', type: 'email', half: true },
                  { key: 'gender', label: 'Gender', type: 'select', half: true, options: [{ value: 'male', label: 'Male' }, { value: 'female', label: 'Female' }, { value: 'other', label: 'Other' }] },
                  { key: 'state', label: 'State', half: true },
                  { key: '_account', label: 'Account', type: 'section' },
                  { key: 'status', label: 'Status', type: 'select', half: true, options: [{ value: 'pending', label: 'Pending' }, { value: 'approved', label: 'Approved' }, { value: 'blocked', label: 'Blocked' }, { value: 'rejected', label: 'Rejected' }] },
                  { key: 'registrationStep', label: 'Registration step', type: 'select', half: true, options: [
                    { value: 'personal', label: 'Personal details' }, { value: 'face', label: 'Face scan' }, { value: 'vehicle', label: 'Vehicle' },
                    { value: 'documents', label: 'Documents' }, { value: 'bank', label: 'Bank details' }, { value: 'submitted', label: 'Submitted' }] },
                  { key: 'rejectionReason', label: 'Rejection reason (shown to the driver)', type: 'textarea' },
                  { key: '_vehicle', label: 'Vehicle', type: 'section' },
                  { key: 'selectedVehicleTypeName', label: 'Vehicle type', type: 'select', half: true, options: vehicleTypeOptions },
                  { key: 'vehicleModel', label: 'Vehicle model', half: true },
                  { key: 'vehicleYear', label: 'Model year (e.g. 2021)', half: true },
                  { key: 'vehicleNumber', label: 'Vehicle number', half: true },
                  { key: '_bank', label: 'Bank details', type: 'section' },
                  { key: 'bankDetails.accountHolderName', label: 'Account holder name' },
                  { key: 'bankDetails.bankName', label: 'Bank name', half: true },
                  { key: 'bankDetails.branch', label: 'Branch', half: true },
                  { key: 'bankDetails.accountNumber', label: 'Account number', half: true },
                  { key: 'bankDetails.ifscCode', label: 'IFSC', half: true },
                  { key: 'bankDetails.accountType', label: 'Account type', type: 'select', half: true, options: [{ value: 'savings', label: 'Savings' }, { value: 'current', label: 'Current' }] },
                ]}
              />
              {driver.status === 'pending' && (
                <div className="flex gap-2">
                  <button type="button" onClick={approveDriver} disabled={actionLoading}
                    className="flex-1 flex items-center justify-center gap-1 py-2 bg-green-50 text-green-700 rounded-lg text-sm font-medium hover:bg-green-100 border border-green-200 disabled:opacity-50">
                    <CheckCircle className="w-4 h-4" /> Approve
                  </button>
                  <button type="button" onClick={() => setRejectModal(true)} disabled={actionLoading}
                    className="flex-1 flex items-center justify-center gap-1 py-2 bg-red-50 text-red-600 rounded-lg text-sm font-medium hover:bg-red-100 border border-red-200 disabled:opacity-50">
                    <XCircle className="w-4 h-4" /> Reject
                  </button>
                </div>
              )}
              {driver.status === 'approved' && (
                <button type="button" onClick={() => setBlockConfirm('block')} disabled={actionLoading} data-block-driver
                  className="w-full flex items-center justify-center gap-1 py-2 bg-orange-50 text-orange-600 rounded-lg text-sm font-medium hover:bg-orange-100 border border-orange-200 disabled:opacity-50">
                  <Ban className="w-4 h-4" /> Block Driver
                </button>
              )}
              {driver.status === 'blocked' && (
                <button type="button" onClick={() => setBlockConfirm('unblock')} disabled={actionLoading} data-unblock-driver
                  className="w-full flex items-center justify-center gap-1 py-2 bg-green-50 text-green-700 rounded-lg text-sm font-medium hover:bg-green-100 border border-green-200 disabled:opacity-50">
                  <Ban className="w-4 h-4" /> Unblock Driver
                </button>
              )}
              <button type="button" onClick={() => setDeleteModal(true)} disabled={actionLoading}
                className="w-full flex items-center justify-center gap-1 py-2 bg-red-50 text-red-600 rounded-lg text-sm font-medium hover:bg-red-100 border border-red-200 disabled:opacity-50">
                <Trash2 className="w-4 h-4" /> Delete Driver
              </button>
            </div>
          </div>

          {/* Right column */}
          <div className="lg:col-span-2 space-y-4">
            {/* Hold + zone */}
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
              <HoldCard doc={driver} url={`/api/drivers/${id}/hold`} isDriver onToast={setToast}
                walletNote={(driver.walletBalance || 0) < 0 ? `Wallet ₹${Math.round(driver.walletBalance)} — cash rides are paused for this driver until it is back to ₹0 or more.` : undefined}
                onChanged={(h: any) => setDriver((d: any) => ({ ...d, accountHold: h, ...(h && !h.active ? { faceVerificationRequired: false } : {}) }))} />
              <ZoneCard driver={driver} onToast={setToast} onSaved={(d: any) => setDriver((old: any) => ({ ...old, ...d }))} />
            </div>
            {driver.driverOnly && vehicles.length === 0 ? (
              // A Hire-a-Driver account has no vehicle to check or list.
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4" data-driver-only-card>
                <p className="text-sm font-semibold text-gray-800 flex items-center gap-2 mb-1"><Car className="w-4 h-4" /> Hire a Driver account</p>
                <p className="text-sm text-gray-500">No vehicle of their own: they drive the customer&apos;s car. They get Hire a Driver requests only, for any car type, and are not asked for vehicle documents.</p>
              </div>
            ) : (
              <>
                <VehicleCheckCard driver={driver} check={vehicleCheck} types={vehicleTypes} onToast={setToast}
                  onSaved={(d: any) => setDriver((old: any) => ({ ...old, ...d }))} />
                <VehiclesCard driverId={String(id)} vehicles={vehicles} onToast={setToast}
                  onChanged={(r) => { setVehicles(r.vehicles); fetchDriver() /* the active vehicle may have changed */ }} />
              </>
            )}
            {/* Batch D14: the ride preferences the driver offers (pet
                friendly, extra luggage …) — the admin can change them too. */}
            {Object.keys(prefNames).length > 0 && (
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4" data-ride-prefs>
                <p className="text-sm font-semibold text-gray-800">Ride preferences offered</p>
                <p className="text-xs text-gray-400 mb-2">Click to switch one on or off. Riders who ask for one are matched to drivers who offer it first.</p>
                <div className="flex flex-wrap gap-2">
                  {Object.entries(prefNames).map(([k, name]) => {
                    const on = (driver.ridePreferences || []).includes(k)
                    return (
                      <button key={k} type="button" disabled={prefsBusy} aria-pressed={on} title={on ? `Offers ${name}` : `Does not offer ${name}`}
                        onClick={async () => {
                          const next = on ? (driver.ridePreferences || []).filter((x: string) => x !== k) : [...(driver.ridePreferences || []), k]
                          setPrefsBusy(true)
                          try {
                            const res = await fetch(`/api/drivers/${driver._id}`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ridePreferences: next }) })
                            const d = await res.json().catch(() => ({}))
                            if (!res.ok) setToast({ msg: d.error || 'Could not save', type: 'error' })
                            else { setDriver((old: any) => ({ ...old, ridePreferences: d.ridePreferences ?? next })); setToast({ msg: 'Ride preferences saved', type: 'success' }) }
                          } catch { setToast({ msg: 'Could not save', type: 'error' }) }
                          setPrefsBusy(false)
                        }}
                        className={`text-xs px-2.5 py-1 rounded-full font-medium border disabled:opacity-50 ${on ? 'bg-primary/10 text-primary border-primary/30' : 'bg-gray-50 text-gray-400 border-gray-200'}`}>
                        {on ? '✓ ' : ''}{name}
                      </button>
                    )
                  })}
                </div>
              </div>
            )}
            {/* Stats */}
            <div className="grid grid-cols-2 sm:grid-cols-4 gap-4">
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4 text-center">
                <Star className="w-6 h-6 text-yellow-400 fill-yellow-400 mx-auto mb-1" />
                <p className="text-xl font-bold text-gray-900">{driver.rating || '—'}</p>
                <p className="text-xs text-gray-500 mt-1">Rating</p>
              </div>
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4 text-center">
                <Car className="w-6 h-6 text-blue-600 mx-auto mb-1" />
                <p className="text-xl font-bold text-gray-900">{driver.totalRides || 0}</p>
                <p className="text-xs text-gray-500 mt-1">Total Rides</p>
              </div>
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4 text-center">
                <TrendingUp className="w-6 h-6 text-green-600 mx-auto mb-1" />
                <p className="text-xl font-bold text-gray-900">₹{(driver.totalEarnings || 0).toLocaleString()}</p>
                <p className="text-xs text-gray-500 mt-1">Total Earnings</p>
              </div>
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-4 text-center">
                <DollarSign className="w-6 h-6 text-purple-600 mx-auto mb-1" />
                <p className="text-xl font-bold text-gray-900">₹{(driver.walletBalance || 0).toLocaleString()}</p>
                <p className="text-xs text-gray-500 mt-1">Wallet</p>
              </div>
            </div>

            {/* Adjust Wallet */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4 flex items-center gap-2">
                <DollarSign className="w-4 h-4" /> Adjust Wallet
              </h3>
              <div className="flex flex-col sm:flex-row sm:items-center gap-2">
                <div className="flex rounded-lg border border-gray-200 overflow-hidden">
                  <button
                    type="button"
                    onClick={() => setWType('credit')}
                    aria-label="Add money (credit)"
                    title="Add money (credit)"
                    className={`px-3 py-2 text-sm font-medium ${wType === 'credit' ? 'bg-green-50 text-green-700' : 'bg-white text-gray-500 hover:bg-gray-50'}`}>
                    Add
                  </button>
                  <button
                    type="button"
                    onClick={() => setWType('debit')}
                    aria-label="Deduct money (debit)"
                    title="Deduct money (debit)"
                    className={`px-3 py-2 text-sm font-medium border-l border-gray-200 ${wType === 'debit' ? 'bg-red-50 text-red-600' : 'bg-white text-gray-500 hover:bg-gray-50'}`}>
                    Deduct
                  </button>
                </div>
                <input
                  type="number"
                  min="0"
                  value={wAmount}
                  onChange={e => setWAmount(e.target.value)}
                  placeholder="Amount ₹"
                  aria-label="Wallet adjustment amount"
                  title="Wallet adjustment amount"
                  className="w-32 border border-gray-300 rounded-lg px-3 py-2 text-sm text-gray-700 focus:outline-none focus:ring-2 focus:ring-purple-300"
                />
                <input
                  type="text"
                  value={wNote}
                  onChange={e => setWNote(e.target.value)}
                  placeholder="Note (optional)"
                  aria-label="Wallet adjustment note"
                  title="Wallet adjustment note"
                  className="flex-1 border border-gray-300 rounded-lg px-3 py-2 text-sm text-gray-700 focus:outline-none focus:ring-2 focus:ring-purple-300"
                />
                <button
                  type="button"
                  onClick={askAdjustWallet}
                  disabled={wBusy}
                  aria-label="Apply wallet adjustment"
                  title="Apply wallet adjustment"
                  className="px-4 py-2 bg-purple-600 text-white rounded-lg text-sm font-medium hover:bg-purple-700 disabled:opacity-50">
                  {wBusy ? 'Applying…' : 'Apply'}
                </button>
              </div>
            </div>

            <DispatchCard driver={driver} />
            <LedgerCard id={String(id)} refreshKey={ledgerKey} />

            {/* Service Preferences */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4 flex items-center gap-2">
                <SlidersHorizontal className="w-4 h-4" /> Service Preferences
              </h3>

              {/* Currently accepting */}
              <div className="mb-4">
                <p className="text-xs text-gray-500 mb-2">Currently accepting:</p>
                <div className="flex flex-wrap gap-2">
                  {/* Batch D14: what the driver really takes — one service at a
                      time when they picked one (app 1.5.3+), else taxi (unless
                      switched off) plus every opted-in service. */}
                  {[
                    { key: 'taxi', label: 'Taxi', on: driver.acceptsTaxi !== false },
                    { key: 'rental', label: 'Rental', on: !!driver.acceptsRental },
                    { key: 'outstation', label: 'Outstation', on: !!driver.acceptsOutstation },
                    { key: 'hire_driver', label: 'Hire Driver', on: !!driver.acceptsHireDriver },
                    { key: 'delivery', label: 'Delivery', on: !!driver.acceptsDelivery },
                  ].map(x => ({ label: x.label, accepted: driver.activeService ? driver.activeService === x.key : x.on })).map(s => (
                    <span
                      key={s.label}
                      className={`inline-block px-2.5 py-1 rounded-full text-xs font-medium ${
                        s.accepted ? 'bg-green-100 text-green-700' : 'bg-gray-100 text-gray-400'
                      }`}>
                      {s.label}
                    </span>
                  ))}
                </div>
              </div>

              {/* Allowed services */}
              <div className="border-t border-gray-100 pt-4">
                <p className="text-sm font-medium text-gray-700 mb-1">Allowed services</p>
                <p className="text-xs text-gray-500 mb-3">Unchecked services are hidden in the driver app and cannot be enabled.</p>
                <div className="grid grid-cols-2 sm:grid-cols-3 gap-2">
                  {[
                    { label: 'Taxi', value: allowTaxi, set: setAllowTaxi },
                    { label: 'Rental', value: allowRental, set: setAllowRental },
                    { label: 'Outstation', value: allowOutstation, set: setAllowOutstation },
                    { label: 'Hire Driver', value: allowHireDriver, set: setAllowHireDriver },
                    { label: 'Delivery', value: allowDelivery, set: setAllowDelivery },
                  ].map(s => (
                    <label key={s.label} className="flex items-center gap-2 text-sm text-gray-700 cursor-pointer">
                      <input
                        type="checkbox"
                        checked={s.value}
                        onChange={e => s.set(e.target.checked)}
                        aria-label={`Allow ${s.label}`}
                        title={`Allow ${s.label}`}
                        className="w-4 h-4 rounded border-gray-300 text-green-600 focus:ring-green-300"
                      />
                      {s.label}
                    </label>
                  ))}
                </div>
                <div className="mt-4">
                  <button
                    type="button"
                    onClick={saveServicePreferences}
                    disabled={prefsBusy}
                    aria-label="Save service preferences"
                    title="Save service preferences"
                    className="px-4 py-2 bg-green-600 text-white rounded-lg text-sm font-medium hover:bg-green-700 disabled:opacity-50">
                    {prefsBusy ? 'Saving…' : 'Save'}
                  </button>
                </div>
              </div>
            </div>

            {/* Bank Details */}
            {driver.bankDetails?.accountNumber && (
              <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
                <h3 className="font-semibold text-gray-800 mb-4 flex items-center gap-2">
                  <CreditCard className="w-4 h-4" /> Bank Details
                </h3>
                <div className="grid grid-cols-2 sm:grid-cols-3 gap-3 text-sm">
                  <div><p className="text-xs text-gray-500">Account Holder</p><p className="font-medium">{driver.bankDetails.accountHolderName}</p></div>
                  <div><p className="text-xs text-gray-500">Bank Name</p><p className="font-medium">{driver.bankDetails.bankName}</p></div>
                  <div><p className="text-xs text-gray-500">Branch</p><p className="font-medium">{driver.bankDetails.branch || '—'}</p></div>
                  <div><p className="text-xs text-gray-500">Account Number</p><p className="font-mono font-medium">{'••••' + driver.bankDetails.accountNumber.slice(-4)}</p></div>
                  <div><p className="text-xs text-gray-500">IFSC Code</p><p className="font-mono font-medium">{driver.bankDetails.ifscCode}</p></div>
                  <div><p className="text-xs text-gray-500">Account Type</p><p className="font-medium capitalize">{driver.bankDetails.accountType || 'savings'}</p></div>
                </div>
              </div>
            )}

            <DriverFleetSelect driverId={String(driver._id)} value={driver.fleetOwnerId} onSaved={v => setDriver((d: any) => ({ ...d, fleetOwnerId: v }))} />

            {/* Captain Pass (driver subscription) */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4 flex items-center gap-2">
                <CalendarClock className="w-4 h-4" /> Captain Pass
              </h3>

              {/* Current status */}
              {driver.subscriptionActive ? (
                <div className="rounded-lg border border-green-200 bg-green-50 p-4 mb-4">
                  <p className="text-sm font-semibold text-green-800">Active: {driver.subscriptionPlanName || '—'}</p>
                  <p className="text-xs text-green-700 mt-1">
                    Expires: {driver.subscriptionExpiresAt ? new Date(driver.subscriptionExpiresAt).toLocaleDateString() : '—'}
                  </p>
                  <p className="text-xs text-green-700 mt-1">
                    Commission while active: {driver.subscriptionCommissionPercent ?? 0}%
                  </p>
                  <p className="text-xs text-green-700 mt-1">
                    Applies to: {(driver.subscriptionServices || []).length
                      ? (driver.subscriptionServices as string[]).map(s => s.replace('_', ' ')).join(', ')
                      : 'all services'}
                  </p>
                </div>
              ) : (
                <div className="rounded-lg border border-gray-200 bg-gray-50 p-4 mb-4">
                  <p className="text-sm text-gray-600">No active Captain Pass — pays normal commission</p>
                </div>
              )}

              {/* Recent plans */}
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="border-b border-gray-100">
                      {['Plan', 'Price', 'Duration', 'Started', 'Expires', 'Status'].map(h => (
                        <th key={h} className="text-left text-xs text-gray-500 font-semibold pb-3">{h}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-50">
                    {subs.map((s: any, i: number) => (
                      <tr key={i} className="hover:bg-gray-50">
                        <td className="py-2.5 text-gray-700">{s.planName || '—'}</td>
                        <td className="py-2.5 font-medium">₹{(s.price || 0).toLocaleString()}</td>
                        <td className="py-2.5 text-gray-500 text-xs">{s.durationDays ?? '—'} days</td>
                        <td className="py-2.5 text-gray-500 text-xs">{s.startedAt ? new Date(s.startedAt).toLocaleDateString() : '—'}</td>
                        <td className="py-2.5 text-gray-500 text-xs">{s.expiresAt ? new Date(s.expiresAt).toLocaleDateString() : '—'}</td>
                        <td className="py-2.5">
                          <span className={`inline-block px-2 py-0.5 rounded-full text-xs font-medium ${
                            s.status === 'active' ? 'bg-green-100 text-green-700'
                              : s.status === 'cancelled' ? 'bg-red-100 text-red-600'
                              : 'bg-gray-100 text-gray-600'
                          }`}>
                            {s.status === 'cancelled' && s.endReason === 'city_change' ? 'ended: city change' : (s.status || 'expired')}
                          </span>
                          {s.endedAt && <span className="block text-[11px] text-gray-400 mt-0.5">{new Date(s.endedAt).toLocaleDateString()}</span>}
                        </td>
                      </tr>
                    ))}
                    {subs.length === 0 && (
                      <tr><td colSpan={6} className="text-center text-gray-400 py-8">No Captain Pass history</td></tr>
                    )}
                  </tbody>
                </table>
              </div>
            </div>

            {/* Withdrawal History */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4 flex items-center gap-2">
                <ArrowDownToLine className="w-4 h-4" /> Withdrawal History
              </h3>
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="border-b border-gray-100">
                      {['Date', 'Amount', 'Bank', 'Status', 'Note/Reason'].map(h => (
                        <th key={h} className="text-left text-xs text-gray-500 font-semibold pb-3">{h}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-50">
                    {withdrawals.map((w: any, i: number) => (
                      <tr key={w._id || i} className="hover:bg-gray-50">
                        <td className="py-2.5 text-gray-500 text-xs">{w.createdAt ? new Date(w.createdAt).toLocaleDateString() : '—'}</td>
                        <td className="py-2.5 font-medium">₹{(w.amount || 0).toLocaleString()}</td>
                        <td className="py-2.5 text-gray-700">
                          {w.bankName || '—'}
                          {w.accountNumber && (
                            <span className="text-gray-400 font-mono text-xs ml-1">•••• {String(w.accountNumber).slice(-4)}</span>
                          )}
                        </td>
                        <td className="py-2.5">
                          <span className={`inline-block px-2 py-0.5 rounded-full text-xs font-medium ${
                            w.status === 'approved' ? 'bg-green-100 text-green-700'
                              : w.status === 'rejected' ? 'bg-red-100 text-red-600'
                              : 'bg-yellow-100 text-yellow-700'
                          }`}>
                            {w.status || 'pending'}
                          </span>
                        </td>
                        <td className="py-2.5 text-gray-500 text-xs">{w.note || '—'}</td>
                      </tr>
                    ))}
                    {withdrawals.length === 0 && (
                      <tr><td colSpan={5} className="text-center text-gray-400 py-8">No withdrawals yet</td></tr>
                    )}
                  </tbody>
                </table>
              </div>
            </div>

            {/* R2: renewed documents waiting for a decision */}
            <DocRenewalsCard driver={driver} onChanged={fetchDriver} onToast={(msg, type) => setToast({ msg, type })} />

            {/* Documents */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <div className="flex items-center justify-between mb-4">
                <h3 className="font-semibold text-gray-800 flex items-center gap-2">
                  <FileText className="w-4 h-4" /> Documents
                </h3>
                <button type="button" onClick={() => setDocEdit({ add: true })}
                  className="inline-flex items-center gap-1 px-3 py-1.5 rounded-lg text-xs font-semibold bg-primary text-white">
                  <Plus className="w-3.5 h-3.5" /> Add document
                </button>
              </div>
              <div className="grid grid-cols-2 sm:grid-cols-3 gap-4">
                {(driver.documents || []).map((doc: any) => (
                  <div key={doc._id} className="border border-gray-200 rounded-lg overflow-hidden">
                    <div className={doc.backUrl ? 'grid grid-cols-2 gap-px bg-gray-100' : ''}>
                      {[{ label: 'Front', url: doc.frontUrl || doc.fileUrl }, ...(doc.backUrl ? [{ label: 'Back', url: doc.backUrl }] : [])].map((img: any, i: number) => (
                        img.url ? (
                          <a key={i} href={img.url} target="_blank" rel="noopener noreferrer" className="block relative">
                            <img
                              src={img.url}
                              alt={`${doc.name} ${img.label}`}
                              className="w-full h-24 object-cover"
                              onError={(e) => {
                                const el = e.target as HTMLImageElement
                                el.parentElement!.innerHTML = '<div class="w-full h-24 bg-gray-100 flex items-center justify-center text-gray-300 text-xs">No preview</div>'
                              }}
                            />
                            <span className="absolute bottom-0 left-0 bg-black/50 text-white text-[9px] px-1 rounded-tr">{img.label}</span>
                          </a>
                        ) : (
                          <div key={i} className="w-full h-24 bg-gray-100 flex items-center justify-center">
                            <FileText className="w-8 h-8 text-gray-300" />
                          </div>
                        )
                      ))}
                    </div>
                    <div className="p-2">
                      <p className="text-xs font-medium text-gray-800 mb-0.5">{doc.name}</p>
                      {doc.number && (
                        <p className="text-[11px] text-gray-500 mb-0.5">No: <span className="font-medium text-gray-700">{doc.number}</span></p>
                      )}
                      {doc.expiryDate && (
                        <p className="text-[11px] text-gray-500 mb-1">Expiry: <span className="font-medium text-gray-700">{doc.expiryDate}</span></p>
                      )}
                      <div className="flex items-center justify-between">
                        <Badge status={doc.status} />
                        <div className="flex gap-1">
                          <button type="button" onClick={() => setDocEdit(doc)} title="Edit" aria-label={`Edit ${doc.name}`}
                            className="p-1 bg-gray-50 text-gray-600 rounded hover:bg-gray-100 border border-gray-200">
                            <Pencil className="w-3 h-3" />
                          </button>
                          <button type="button" onClick={() => deleteDoc(doc)} title="Remove" aria-label={`Remove ${doc.name}`}
                            className="p-1 bg-gray-50 text-gray-500 rounded hover:bg-red-50 hover:text-red-600 border border-gray-200">
                            <Trash2 className="w-3 h-3" />
                          </button>
                          {doc.status !== 'verified' && (
                            <button type="button" onClick={() => verifyDoc(doc._id)}
                              title="Verify"
                              className="p-1 bg-green-50 text-green-700 rounded hover:bg-green-100 border border-green-200">
                              <CheckCircle className="w-3 h-3" />
                            </button>
                          )}
                          {doc.status !== 'rejected' && (
                            <button type="button" onClick={() => rejectDoc(doc._id)}
                              title="Reject"
                              className="p-1 bg-red-50 text-red-600 rounded hover:bg-red-100 border border-red-200">
                              <XCircle className="w-3 h-3" />
                            </button>
                          )}
                        </div>
                      </div>
                    </div>
                  </div>
                ))}
                {(!driver.documents || driver.documents.length === 0) && (
                  <p className="text-sm text-gray-400 col-span-3">No documents uploaded</p>
                )}
              </div>
              {missingDocs.length > 0 && (
                <div className="mt-4 p-3 rounded-lg bg-amber-50 border border-amber-100 text-sm">
                  <p className="font-medium text-amber-800">Required documents not uploaded yet</p>
                  <div className="flex flex-wrap gap-2 mt-2">
                    {missingDocs.map((d: any) => (
                      <button type="button" key={d.key} onClick={() => setDocEdit({ add: true, type: d.key })} title={`Add ${d.name}`}
                        className="text-xs bg-white border border-amber-200 text-amber-700 px-2 py-0.5 rounded hover:bg-amber-100">+ {d.name}</button>
                    ))}
                  </div>
                </div>
              )}
            </div>

            {/* Face Verification */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4 flex items-center gap-2">
                {driver.faceVerificationRequired
                  ? <ShieldAlert className="w-4 h-4 text-red-600" />
                  : <ShieldCheck className="w-4 h-4" />} Face Verification
              </h3>

              {driver.faceVerificationRequired && (
                <div className="mb-4 p-3 rounded-lg bg-red-50 border border-red-200 flex items-center justify-between gap-3">
                  <p className="text-sm text-red-700">
                    Locked — a mid-ride check came back <strong>{driver.faceVerificationReason === 'no_response' ? 'unanswered' : 'mismatched'}</strong>. This driver cannot go online until cleared.
                  </p>
                  <button type="button" onClick={clearFaceLock} disabled={clearingLock}
                    className="shrink-0 px-3 py-1.5 text-sm font-medium bg-white border border-red-300 text-red-700 rounded-lg hover:bg-red-100 disabled:opacity-50">
                    {clearingLock ? 'Clearing…' : 'Clear lock'}
                  </button>
                </div>
              )}

              {!driver.faceReferencePhotoUrl ? (
                <p className="text-sm text-gray-400">No face signature on file yet — this driver registered before the feature was added, or hasn't completed registration.</p>
              ) : (
                <>
                  <p className="text-xs text-gray-500 mb-2">Registration reference</p>
                  <img src={driver.faceReferencePhotoUrl} alt="Registration reference" className="w-24 h-24 object-cover rounded-lg border border-gray-200 mb-4" />

                  {faceVerifications.length > 0 && (
                    <>
                      <p className="text-xs text-gray-500 mb-2">Check history (most recent first)</p>
                      <div className="space-y-3">
                        {faceVerifications.map((v: any) => (
                          <div key={v._id} className="flex items-center gap-3 border border-gray-200 rounded-lg p-3">
                            {v.photoUrl ? (
                              <img src={v.photoUrl} alt="Verification attempt" className="w-16 h-16 object-cover rounded-md border border-gray-200 shrink-0" />
                            ) : (
                              <div className="w-16 h-16 rounded-md bg-gray-100 flex items-center justify-center text-gray-300 text-[10px] shrink-0 text-center">No photo (no response)</div>
                            )}
                            <div className="flex-1 min-w-0">
                              <div className="flex items-center gap-2 mb-1">
                                <Badge status={v.status === 'matched' ? 'verified' : v.status === 'pending' ? 'pending' : 'rejected'} />
                                {typeof v.matchScore === 'number' && (
                                  <span className="text-xs text-gray-500">score {v.matchScore.toFixed(2)}</span>
                                )}
                              </div>
                              <p className="text-xs text-gray-500">{new Date(v.triggeredAt || v.createdAt).toLocaleString()}</p>
                              {v.rideId && (
                                <p className="text-xs text-gray-400 truncate">{v.rideId.pickupAddress} → {v.rideId.dropAddress}</p>
                              )}
                            </div>
                          </div>
                        ))}
                      </div>
                    </>
                  )}
                </>
              )}
            </div>

            {/* Recent trips */}
            <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <h3 className="font-semibold text-gray-800 mb-4">Recent Trips</h3>
              <div className="overflow-x-auto">
                <table className="w-full text-sm">
                  <thead>
                    <tr className="border-b border-gray-100">
                      {['Rider', 'Route', 'Fare', 'Status', 'Date'].map(h => (
                        <th key={h} className="text-left text-xs text-gray-500 font-semibold pb-3">{h}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-50">
                    {recentRides.map((r: any) => (
                      <tr key={r._id} className="hover:bg-gray-50">
                        <td className="py-2.5 text-gray-700">{r.riderName}</td>
                        <td className="py-2.5 text-gray-500 text-xs">{r.pickupAddress} → {r.dropAddress}</td>
                        <td className="py-2.5 font-medium">₹{r.fare}</td>
                        <td className="py-2.5"><Badge status={r.status} /></td>
                        <td className="py-2.5 text-gray-500 text-xs">{r.createdAt ? new Date(r.createdAt).toLocaleDateString() : '—'}</td>
                      </tr>
                    ))}
                    {recentRides.length === 0 && (
                      <tr><td colSpan={5} className="text-center text-gray-400 py-8">No trips yet</td></tr>
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* Reject modal */}
      {rejectModal && (
        <Modal title="Reject Driver" onClose={() => { setRejectModal(false); setRejectReason('') }} size="sm">
          <div>
            <div className="text-center mb-4">
              <XCircle className="w-12 h-12 text-red-500 mx-auto mb-2" />
              <p className="text-gray-700">Reject driver <strong>{driver.name}</strong>?</p>
            </div>
            <div className="mb-4">
              <label className="block text-sm font-medium text-gray-700 mb-1">Rejection Reason</label>
              <textarea
                value={rejectReason}
                onChange={e => setRejectReason(e.target.value)}
                placeholder="Enter reason for rejection"
                rows={3}
                className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm text-gray-700 focus:outline-none focus:ring-2 focus:ring-red-300 resize-none"
              />
            </div>
            <div className="flex gap-3">
              <button type="button" onClick={() => { setRejectModal(false); setRejectReason('') }}
                className="flex-1 border border-gray-300 text-gray-700 rounded-lg py-2 text-sm font-medium hover:bg-gray-50">Cancel</button>
              <button type="button" onClick={rejectDriver} disabled={actionLoading}
                className="flex-1 bg-red-600 text-white rounded-lg py-2 text-sm font-medium hover:bg-red-700 disabled:opacity-50">Reject</button>
            </div>
          </div>
        </Modal>
      )}

      {/* Delete confirmation modal */}
      {deleteModal && (
        <Modal title="Delete Driver" onClose={() => setDeleteModal(false)} size="sm">
          <div className="text-center">
            <Trash2 className="w-12 h-12 text-red-500 mx-auto mb-3" />
            <p className="text-gray-700 font-semibold">Delete driver <strong>{driver.name}</strong>?</p>
            <p className="text-gray-500 text-sm mt-1">This action cannot be undone.</p>
            <div className="flex gap-3 mt-5">
              <button type="button" onClick={() => setDeleteModal(false)}
                className="flex-1 border border-gray-300 text-gray-700 rounded-lg py-2 text-sm font-medium hover:bg-gray-50">Cancel</button>
              <button type="button" onClick={deleteDriver} disabled={actionLoading}
                className="flex-1 bg-red-600 text-white rounded-lg py-2 text-sm font-medium hover:bg-red-700 disabled:opacity-50">Delete</button>
            </div>
          </div>
        </Modal>
      )}

      {docEdit && (
        <DriverDocModal driverId={String(id)} doc={docEdit.add ? undefined : docEdit} presetType={docEdit.type}
          docTypes={docTypes} onClose={() => setDocEdit(null)} onSaved={(d: any) => setDriver(d)} onToast={setToast} />
      )}
      {blockConfirm && (
        <ConfirmDialog
          title={blockConfirm === 'block' ? 'Block driver' : 'Unblock driver'}
          confirmLabel={blockConfirm === 'block' ? 'Block' : 'Unblock'}
          tone={blockConfirm === 'block' ? 'danger' : 'primary'}
          message={blockConfirm === 'block'
            ? <>Block <strong>{driver?.name || driver?.phone}</strong>? They go offline and can&apos;t take rides. A driver on a live ride can&apos;t be blocked until it ends.</>
            : <>Unblock <strong>{driver?.name || driver?.phone}</strong>? They go back to the status they had before the block; approval is checked again.</>}
          onConfirm={() => blockDriver(blockConfirm === 'unblock')} onClose={() => setBlockConfirm(null)} />
      )}
      {wConfirm && (
        <ConfirmDialog
          title={wType === 'credit' ? 'Add money to wallet' : 'Deduct money from wallet'}
          confirmLabel={wType === 'credit' ? `Add ₹${Math.round(Number(wAmount) || 0)}` : `Deduct ₹${Math.round(Number(wAmount) || 0)}`}
          tone={wType === 'credit' ? 'primary' : 'danger'}
          message={<>
            {wType === 'credit' ? 'Credit' : 'Debit'} <strong>₹{Math.round(Number(wAmount) || 0).toLocaleString('en-IN')}</strong> {wType === 'credit' ? 'to' : 'from'} <strong>{driver?.name || driver?.phone}</strong>&apos;s wallet?
            <span className="block mt-1 text-gray-500">
              Balance now ₹{Math.round(driver?.walletBalance || 0).toLocaleString('en-IN')} → ₹{Math.round((driver?.walletBalance || 0) + (wType === 'credit' ? 1 : -1) * Math.round(Number(wAmount) || 0)).toLocaleString('en-IN')}
              {wNote.trim() ? ` · Note: ${wNote.trim()}` : ''}
            </span>
          </>}
          onConfirm={adjustWallet} onClose={() => setWConfirm(false)} />
      )}

      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
