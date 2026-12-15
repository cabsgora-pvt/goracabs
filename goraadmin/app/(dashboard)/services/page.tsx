'use client'
import { useState, useEffect } from 'react'
import { Header } from '@/components/header'
import { PageHeader } from '@/components/ui/page-header'
import { Toast } from '@/components/ui/toast'
import { Car, Clock, Map, Package, UserCheck, ArrowRight } from 'lucide-react'
import { FaresSwitch } from '@/components/fares-switch'
import { FreeCancelWindow } from '@/components/free-cancel-window'
import { StopWaitCap } from '@/components/stop-wait-cap'
import { CancelFeesTable } from '@/components/service-fee-page'
import Link from 'next/link'

const servicesList = [
  { id: 'taxi',        label: 'Taxi',          icon: Car,       description: 'Point-to-point city rides',      href: '/services/taxi',        color: 'bg-blue-50 text-blue-600' },
  { id: 'rental',      label: 'Rental',        icon: Clock,     description: 'Hourly car rental packages',     href: '/services/rental',      color: 'bg-green-50 text-green-600' },
  { id: 'outstation',  label: 'Outstation',    icon: Map,       description: 'One-way and round trips',        href: '/services/outstation',  color: 'bg-purple-50 text-purple-600' },
  { id: 'delivery',    label: 'Delivery',      icon: Package,   description: 'Package and goods delivery',     href: '/services/delivery',    color: 'bg-orange-50 text-orange-600' },
  { id: 'hire_driver', label: 'Hire a Driver', icon: UserCheck, description: 'Book a driver for your own car', href: '/services/hire-driver', color: 'bg-pink-50 text-pink-600' },
]

export default function ServicesPage() {
  const [toggles, setToggles] = useState<Record<string, boolean>>({
    taxi: true, rental: true, outstation: true, delivery: true, hire_driver: true,
  })
  const [toast, setToast] = useState<{ msg: string; type: 'success' | 'error' } | null>(null)

  useEffect(() => {
    fetch('/api/services')
      .then(r => r.json())
      .then(d => {
        const map: Record<string, boolean> = { taxi: true, rental: true, outstation: true, delivery: true, hire_driver: true }
        ;(d.services || []).forEach((s: any) => { if (s.service in map) map[s.service] = s.isActive !== false })
        setToggles(map)
      })
      .catch(() => {})
  }, [])

  // OFF = riders can no longer get a fare or book this service (the app says
  // it is not available right now). Rides already booked carry on.
  const toggle = async (id: string, label: string) => {
    const turnOn = !toggles[id]
    if (!turnOn && !confirm(`Turn ${label} OFF? Riders will not be able to book ${label} until you turn it back on.`)) return
    const res = await fetch('/api/services', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ service: id, isActive: turnOn }),
    })
    const j = await res.json().catch(() => ({}))
    if (!res.ok) { setToast({ msg: j.error || 'Could not save', type: 'error' }); return }
    setToggles({ ...toggles, [id]: turnOn })
    setToast({ msg: `${label} is now ${turnOn ? 'ON' : 'OFF'}`, type: 'success' })
  }

  const activeCount = Object.values(toggles).filter(Boolean).length

  return (
    <div>
      <Header title="Services" />
      <div className="p-6 space-y-6">
        <PageHeader title="Services" subtitle="Turn services on or off, and set each one's cancellation fee. Fares are set per zone in Zones → Pricing." />

        <FaresSwitch
          field="cancellationFeeFromWallet"
          title="Cancellation fees from wallet"
          description="While OFF, a cancellation fee is only kept from an advance payment (outstation) and drivers get nothing. While ON, a rider who cancels after a driver accepted pays the cancellation fee (the vehicle's fee in that zone, else the service's) from their Gora wallet (only as much as the balance covers — never below ₹0), and the driver gets the fee minus commission. The rider sees the exact amount before confirming."
          confirmOn="Turn cancellation fees ON? Riders who cancel after a driver accepted will pay the service's fee from their wallet, and drivers will be paid their share."
        />

        <FreeCancelWindow />
        <StopWaitCap />

        <CancelFeesTable />

        <div className="bg-blue-50 border border-blue-200 rounded-xl px-5 py-3 flex items-center gap-2">
          <span className="text-blue-800 text-sm font-medium">{activeCount} of {servicesList.length} services are currently active</span>
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-4">
          {servicesList.map(s => (
            <div key={s.id} className="bg-white rounded-xl border border-gray-100 shadow-sm p-5">
              <div className="flex items-start justify-between mb-3">
                <div className={`w-12 h-12 rounded-xl ${s.color} flex items-center justify-center`}>
                  <s.icon className="w-6 h-6" />
                </div>
                <button type="button" title={`Toggle ${s.label}`}
                  onClick={() => toggle(s.id, s.label)}
                  className={`relative inline-flex h-6 w-11 items-center rounded-full transition-colors ${toggles[s.id] ? 'bg-primary' : 'bg-gray-200'}`}>
                  <span className={`inline-block h-4 w-4 transform rounded-full bg-white shadow-sm transition-transform ${toggles[s.id] ? 'translate-x-6' : 'translate-x-1'}`} />
                </button>
              </div>
              <h3 className="font-bold text-gray-900 text-base">{s.label}</h3>
              <p className="text-sm text-gray-500 mt-1 mb-4">{s.description}</p>
              <Link href={s.href}
                className="flex items-center gap-1 text-sm text-blue-600 font-medium hover:text-blue-800">
                {s.id === 'rental' ? 'Rental packages' : 'Cancellation fee'} <ArrowRight className="w-4 h-4" />
              </Link>
            </div>
          ))}
        </div>
      </div>
      {toast && <Toast message={toast.msg} type={toast.type} onClose={() => setToast(null)} />}
    </div>
  )
}
