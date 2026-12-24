'use client'
// Vehicles to review: vehicles captains added in the app that wait for an
// admin to check their documents (lib/vehicle-review), longest waiting first.
// Approve / Reject here or on the driver's page; the captain is told either
// way. Approving does not switch the vehicle on — the captain chooses.
import { useEffect, useState, useCallback } from 'react'
import Link from 'next/link'
import { Car, ExternalLink } from 'lucide-react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Pager } from '@/components/ui/pager'
import { Toast } from '@/components/ui/toast'
import { refreshAlerts } from '@/components/admin-alerts'
import { VehicleDocs, VehicleReviewActions, fmtWhen } from '@/components/vehicle-review'

const LIMIT = 25
const waited = (d?: string) => {
  if (!d) return ''
  const h = Math.floor((Date.now() - new Date(d).getTime()) / 3600000)
  return h < 1 ? 'just sent' : h < 24 ? `${h}h waiting` : `${Math.floor(h / 24)}d waiting`
}

export default function VehiclesToReviewPage() {
  const [rows, setRows] = useState<any[]>([])
  const [total, setTotal] = useState(0)
  const [page, setPage] = useState(1)
  const [loading, setLoading] = useState(true)
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  const load = useCallback(() => {
    setLoading(true)
    fetch(`/api/drivers/vehicles-review?page=${page}&limit=${LIMIT}`, { cache: 'no-store' })
      .then(r => r.json())
      .then(d => { setRows(d.rows || []); setTotal(d.total || 0); setLoading(false) })
      .catch(() => setLoading(false))
  }, [page])
  useEffect(() => { load() }, [load])

  return (
    <div>
      <Header title="Vehicles to review" />
      <div className="p-6 space-y-4">
        <PageHeader title={`Vehicles to review (${total})`} subtitle="Vehicles captains added in My vehicles. Check the documents match the vehicle, then approve or reject. A captain can use a vehicle only after it is approved." />
        {loading && rows.length === 0 ? (
          <div className="flex items-center justify-center py-12"><div className="w-6 h-6 border-4 border-blue-200 border-t-blue-600 rounded-full animate-spin" /></div>
        ) : rows.length === 0 ? (
          <div className="bg-white rounded-xl border border-gray-100 shadow-sm p-10 text-center text-gray-400" data-no-vehicles-to-review>
            <Car className="w-6 h-6 mx-auto mb-2" /> No vehicle is waiting for review.
          </div>
        ) : (
          <div className={`space-y-3 ${loading ? 'opacity-60' : ''}`}>
            {rows.map(r => (
              <div key={`${r.driverId}-${r.vehicleId}`} className="bg-white rounded-xl border border-amber-200 shadow-sm p-4" data-vehicle-review-row={r.vehicleId}>
                <div className="flex flex-wrap items-start justify-between gap-3 mb-3">
                  <div>
                    <p className="text-sm font-semibold text-gray-900 flex items-center gap-2 flex-wrap">
                      <span className="font-mono tracking-wide">{r.registrationNumber}</span>
                      <span className="text-gray-600 font-normal">{r.vehicleTypeName || '—'} · {r.model || 'model —'} · {r.year ? `${r.year} model` : 'year —'}</span>
                    </p>
                    <p className="text-xs text-gray-500 mt-0.5">
                      <Link href={`/drivers/${r.driverId}`} className="text-[#405189] font-medium hover:underline inline-flex items-center gap-1">{r.driverName || 'Captain'} <ExternalLink className="w-3 h-3" /></Link>
                      {' '}· {r.driverPhone}{r.zoneName ? ` · ${r.zoneName}` : ''}{r.currentVehicle ? ` · drives ${r.currentVehicle} now` : ''}
                    </p>
                  </div>
                  <p className="text-xs text-gray-500 text-right">Sent {fmtWhen(r.submittedAt)}<br /><span className="text-amber-700 font-medium">{waited(r.submittedAt)}</span></p>
                </div>
                <VehicleDocs documents={r.documents} />
                <div className="mt-3">
                  <VehicleReviewActions vehicle={{ ...r, id: r.vehicleId }} url={`/api/drivers/${r.driverId}/vehicles/${r.vehicleId}/review`}
                    onToast={(msg, type) => setToast({ msg, type })}
                    onDone={() => { load(); refreshAlerts() }} />
                </div>
              </div>
            ))}
          </div>
        )}
        {total > LIMIT && <Pager page={page} limit={LIMIT} total={total} onPage={setPage} noun={['vehicle', 'vehicles']} />}
      </div>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
