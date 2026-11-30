'use client'
import { ServiceFeePage } from '@/components/service-fee-page'

export default function Page() {
  return <ServiceFeePage service="taxi" label="Taxi" faresNote="Base fare, per-km and per-minute rates, minimum fare and commission are set for each zone and vehicle in Zones → Pricing. Surge is on the Surge Pricing page." />
}
