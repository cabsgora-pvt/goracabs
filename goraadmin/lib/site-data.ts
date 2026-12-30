// Data for the public website (app/(site)). Everything a page states about
// cities, vehicles, prices or contact details is read from what the admin set
// (zones, vehicle types, Captain Pass plans, FAQs, Settings → General) — the
// site never invents a city, a price or a phone number. Each loader swallows
// database errors and returns an empty value, so a page still renders (it
// just leaves that block out) when Mongo is unreachable.
import { connectDB } from '@/lib/mongodb'
import Zone from '@/models/Zone'
import VehicleType from '@/models/VehicleType'
import FAQ from '@/models/FAQ'
import SubscriptionPlan from '@/models/SubscriptionPlan'
import DocumentType from '@/models/DocumentType'
import { getSettingsAsync } from '@/lib/settings'
import { loadPublicInfo, type PublicInfo } from '@/lib/public-info'

export const SITE_URL = 'https://goracabs.com'

/** Store listings (the apps' fixed package names). */
export const STORE = {
  rider: 'https://play.google.com/store/apps/details?id=com.gora.gora_cabs',
  captain: 'https://play.google.com/store/apps/details?id=com.goracaptain.app',
} as const

/** Zones / vehicle types the live probes create for a few seconds. */
const TEST_NAME = /\b(probe|test|qa|demo|sea|dummy|sample)\b/i

export async function activeCities(): Promise<string[]> {
  try {
    await connectDB()
    const rows: any[] = await Zone.find({ isActive: true }).select('name city').lean()
    const names = rows
      .map(z => String(z.city || z.name || '').trim())
      .filter(n => n && !TEST_NAME.test(n))
    return Array.from(new Set(names)).sort((a, b) => a.localeCompare(b))
  } catch {
    return []
  }
}

export type SiteVehicle = { name: string; seats: number; services: string[]; tagline: string; image: string }

/** Picks the website's own vehicle art for an admin vehicle type. */
export function vehicleArt(name: string, category = ''): string {
  const s = `${category} ${name}`.toLowerCase()
  if (/bike|scooty|scooter|moto/.test(s)) return '/site/vehicle-bike.webp'
  if (/auto|rickshaw|e-?rick/.test(s)) return '/site/vehicle-auto.webp'
  if (/truck|tempo|loader|pickup/.test(s)) return '/site/vehicle-truck.webp'
  if (/suv|xl|innova|ertiga/.test(s)) return '/site/vehicle-suv.webp'
  if (/sedan|prime|dzire/.test(s)) return '/site/vehicle-sedan.webp'
  return '/site/vehicle-cab.webp'
}

export async function activeVehicles(): Promise<SiteVehicle[]> {
  try {
    await connectDB()
    const rows: any[] = await VehicleType.find({ isActive: true })
      .sort({ sortOrder: 1, capacity: 1, createdAt: 1 })
      .select('name capacity services tagline category').lean()
    return rows
      .filter(v => v.name && !TEST_NAME.test(v.name))
      .map(v => ({
        name: String(v.name).trim(),
        seats: Number(v.capacity) || 0,
        services: Array.isArray(v.services) ? v.services.map(String) : [],
        tagline: String(v.tagline || '').trim(),
        image: vehicleArt(String(v.name), String(v.category || '')),
      }))
  } catch {
    return []
  }
}

export type SiteFaq = { q: string; a: string }

/** Same audience split as GET /api/faqs (the apps' help screens). */
export async function siteFaqs(who: 'rider' | 'driver'): Promise<SiteFaq[]> {
  try {
    const cats = who === 'driver' ? ['driver', 'general'] : ['rider', 'payment', 'general']
    await connectDB()
    const rows: any[] = await FAQ.find({ isActive: true, category: { $in: cats } })
      .sort({ sortOrder: 1, createdAt: 1 }).limit(50).select('question answer').lean()
    return rows
      .map(f => ({ q: String(f.question || '').trim(), a: String(f.answer || '').trim() }))
      .filter(f => f.q && f.a)
  } catch {
    return []
  }
}

export type PassPlan = { days: number; label: string; price: number }

export async function captainPass(): Promise<{ plans: PassPlan[]; gstPercent: number }> {
  try {
    await connectDB()
    const [rows, settings]: [any[], any] = await Promise.all([
      SubscriptionPlan.find({ isActive: true }).sort({ price: 1, durationDays: 1 }).select('price durationDays').lean(),
      getSettingsAsync(),
    ])
    const gst = Number(settings?.captainPass?.gstPercent)
    const plans = rows
      .filter(p => Number(p.price) > 0 && Number(p.durationDays) > 0)
      .map(p => {
        const days = Number(p.durationDays)
        return { days, price: Number(p.price), label: days === 1 ? '1 day' : `${days} days` }
      })
    return { plans, gstPercent: Number.isFinite(gst) && gst > 0 && gst <= 28 ? gst : 0 }
  } catch {
    return { plans: [], gstPercent: 0 }
  }
}

/** Documents a captain must upload (Settings → Document types). */
export async function requiredDocuments(): Promise<string[]> {
  try {
    await connectDB()
    const rows: any[] = await DocumentType.find({ isActive: true, required: true }).sort({ createdAt: 1 }).select('name').lean()
    return rows.map(d => String(d.name || '').trim()).filter(Boolean)
  } catch {
    return []
  }
}

export async function siteContact(): Promise<PublicInfo['company'] | null> {
  try {
    return (await loadPublicInfo()).company
  } catch {
    return null
  }
}

/** '+91 98765 43210' → 'tel:+919876543210'. */
export function telHref(phone: string): string {
  return `tel:${phone.replace(/[^\d+]/g, '')}`
}

/** ₹1,234 (no decimals for whole rupees). */
export function rupees(n: number): string {
  return `₹${n.toLocaleString('en-IN', { maximumFractionDigits: 2 })}`
}
