'use client'
// Admin approval of vehicles captains add in the app (lib/vehicle-review):
// the status badge, the vehicle's documents (thumbnails of the private files —
// they open with the admin's own cookie, like every other document view) and
// the Approve / Reject buttons. Used on the driver page, the Vehicles to review
// page and the zone panel (which passes its own fetch).
import { useState } from 'react'
import { CheckCircle, XCircle, FileText } from 'lucide-react'
import { Modal } from '@/components/ui/modal'
import { ConfirmDialog } from '@/components/ui/confirm-dialog'

export const REVIEW_NOTE_MIN = 3
export const REVIEW_NOTE_MAX = 300

const fmtDay = (d?: string | null) => d ? new Date(d).toLocaleDateString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium' }) : '—'
export const fmtWhen = (d?: string | null) => d ? new Date(d).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' }) : '—'

/** Pending review / Approved / Not approved. */
export function ReviewBadge({ status }: { status?: string | null }) {
  const s = status === 'pending' || status === 'rejected' ? status : 'approved'
  const cls = s === 'pending' ? 'bg-amber-100 text-amber-800' : s === 'rejected' ? 'bg-red-100 text-red-700' : 'bg-green-100 text-green-700'
  const label = s === 'pending' ? 'Waiting for review' : s === 'rejected' ? 'Not approved' : 'Approved'
  return <span data-review-badge={s} className={`text-[11px] font-semibold px-2 py-0.5 rounded-full ${cls}`}>{label}</span>
}

const isPdf = (u: string) => /\.pdf($|\?)/i.test(u || '')

/** The vehicle's documents: a thumbnail per side (PDF: a link), number and expiry. */
export function VehicleDocs({ documents, size = 'md' }: { documents: any[]; size?: 'sm' | 'md' }) {
  const list = Array.isArray(documents) ? documents : []
  if (!list.length) return <p className="text-xs text-gray-400" data-vehicle-docs-none>No vehicle documents (this type asks for none).</p>
  const h = size === 'sm' ? 'h-16' : 'h-24'
  return (
    <div className={`grid gap-2 ${size === 'sm' ? 'grid-cols-2 sm:grid-cols-4' : 'grid-cols-1 sm:grid-cols-2 lg:grid-cols-3'}`} data-vehicle-docs>
      {list.map((doc: any, i: number) => {
        const sides = [{ label: 'Front', url: doc.frontUrl }, ...(doc.backUrl ? [{ label: 'Back', url: doc.backUrl }] : [])].filter(x => x.url)
        return (
          <div key={`${doc.type}-${i}`} className="border border-gray-200 rounded-lg overflow-hidden bg-white">
            <div className={sides.length > 1 ? 'grid grid-cols-2 gap-px bg-gray-100' : ''}>
              {sides.map(img => (
                <a key={img.label} href={img.url} target="_blank" rel="noopener noreferrer" className="block relative" title={`Open ${doc.name || doc.type} (${img.label.toLowerCase()})`}>
                  {isPdf(img.url) ? (
                    <span className={`w-full ${h} flex flex-col items-center justify-center bg-gray-50 text-[#405189] text-xs`}><FileText className="w-5 h-5 mb-1" />PDF</span>
                  ) : (
                    // eslint-disable-next-line @next/next/no-img-element
                    <img src={img.url} alt={`${doc.name || doc.type} ${img.label}`} className={`w-full ${h} object-cover bg-gray-100`} />
                  )}
                  <span className="absolute bottom-0 left-0 bg-black/50 text-white text-[9px] px-1 rounded-tr">{img.label}</span>
                </a>
              ))}
            </div>
            <div className="px-2 py-1.5 text-[11px] leading-4">
              <p className="font-semibold text-gray-800 truncate">{doc.name || doc.type}</p>
              {doc.number && <p className="text-gray-500">No. <span className="font-mono text-gray-700">{doc.number}</span></p>}
              {doc.expiry && <p className="text-gray-500">Valid till <span className="text-gray-700">{fmtDay(doc.expiry)}</span></p>}
            </div>
          </div>
        )
      })}
    </div>
  )
}

/**
 * Approve / Reject for a pending vehicle. `url` is the review endpoint
 * (POST { action, note }); a reject asks for the reason the captain will see.
 */
export function VehicleReviewActions({ vehicle, url, onDone, onToast, fetcher = fetch, compact = false }: {
  vehicle: any
  url: string
  onDone: (result: any) => void
  onToast: (msg: string, type: 'success' | 'error') => void
  fetcher?: (url: string, init?: RequestInit) => Promise<Response>
  compact?: boolean
}) {
  const [approving, setApproving] = useState(false)
  const [rejecting, setRejecting] = useState(false)
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const plate = vehicle?.registrationNumber || 'this vehicle'
  const send = async (action: 'approve' | 'reject', why = '') => {
    setBusy(true)
    try {
      const res = await fetcher(url, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action, ...(why ? { note: why } : {}) }),
      })
      const d = await res.json().catch(() => ({}))
      if (!res.ok) { onToast(d.error || 'Could not save the review', 'error'); if (d.code === 'NOT_PENDING') onDone(d); return false }
      onToast(action === 'approve' ? `${plate} approved — the captain can use it now` : `${plate} not approved — the captain was told why`, action === 'approve' ? 'success' : 'error')
      onDone(d)
      return true
    } catch {
      onToast('Could not save the review', 'error'); return false
    } finally { setBusy(false) }
  }
  const len = note.trim().length
  return (
    <>
      <div className={`flex gap-2 ${compact ? '' : 'pt-1'}`}>
        <button type="button" disabled={busy} onClick={() => setApproving(true)} data-vehicle-approve={vehicle?.id}
          className="inline-flex items-center justify-center gap-1 px-3 py-1.5 rounded-lg text-xs font-semibold bg-green-600 text-white hover:bg-green-700 disabled:opacity-50">
          <CheckCircle className="w-3.5 h-3.5" /> Approve</button>
        <button type="button" disabled={busy} onClick={() => { setNote(''); setRejecting(true) }} data-vehicle-reject={vehicle?.id}
          className="inline-flex items-center justify-center gap-1 px-3 py-1.5 rounded-lg text-xs font-semibold bg-red-50 text-red-700 border border-red-200 hover:bg-red-100 disabled:opacity-50">
          <XCircle className="w-3.5 h-3.5" /> Reject</button>
      </div>
      {approving && (
        <ConfirmDialog title={`Approve ${plate}`} tone="primary" confirmLabel="Approve"
          message={<>Check the documents match <strong>{plate}</strong> ({vehicle?.vehicleTypeName || 'vehicle'}{vehicle?.model ? `, ${vehicle.model}` : ''}) first. The captain is told and can then choose it in My vehicles — it is not switched on for them.</>}
          onClose={() => setApproving(false)}
          onConfirm={async () => { if (await send('approve')) setApproving(false) }} />
      )}
      {rejecting && (
        <Modal title={`Reject ${plate}`} onClose={() => !busy && setRejecting(false)} size="sm">
          <div className="space-y-3">
            <p className="text-sm text-gray-600">The captain sees this reason and is asked to upload the documents again. They cannot use the vehicle until it is approved.</p>
            <textarea value={note} onChange={e => setNote(e.target.value)} rows={3} maxLength={REVIEW_NOTE_MAX} aria-label="Reason"
              placeholder="Reason, e.g. RC photo is blurred / insurance belongs to another vehicle"
              className="w-full border border-gray-300 rounded-lg px-3 py-2 text-sm" />
            <p className={`text-[11px] ${len && len < REVIEW_NOTE_MIN ? 'text-red-600' : 'text-gray-400'}`}>{len}/{REVIEW_NOTE_MAX} — at least {REVIEW_NOTE_MIN} characters</p>
            <div className="flex justify-end gap-2">
              <button type="button" onClick={() => setRejecting(false)} disabled={busy} className="px-4 py-2 border rounded-lg text-sm">Cancel</button>
              <button type="button" disabled={busy || len < REVIEW_NOTE_MIN} data-vehicle-reject-confirm
                onClick={async () => { if (await send('reject', note.trim())) setRejecting(false) }}
                className="px-4 py-2 bg-red-600 text-white rounded-lg text-sm font-semibold disabled:opacity-50">{busy ? 'Working…' : 'Reject'}</button>
            </div>
          </div>
        </Modal>
      )}
    </>
  )
}
