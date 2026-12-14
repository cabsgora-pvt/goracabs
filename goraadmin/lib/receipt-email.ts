// ─────────────────────────────────────────────────────────────────────────────
// Ride receipts by email (Admin → Settings → Mail → "Email ride receipts",
// OFF by default). After a ride completes, a rider with an email address gets
// one receipt: the fare with its GST split (same rule as the app's tax
// invoice — GST inside the ride fare only; tip and tolls outside it), any
// discount, the tip, tolls and the total. Sent once per ride
// (ride.receiptEmailedAt, claimed atomically).
// ─────────────────────────────────────────────────────────────────────────────
import Ride from '@/models/Ride'
import User from '@/models/User'
import { getSettingsAsync } from './settings'
import { rideInvoiceCompany } from './ride-invoice'
import { mailReady, trySendMail } from './mailer'

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
const SERVICE: Record<string, string> = { taxi: 'Ride', rental: 'Rental', outstation: 'Outstation ride', delivery: 'Parcel delivery', hire_driver: 'Hire a Driver' }
const inr = (n: number) => `₹${(Math.round(n * 100) / 100).toLocaleString('en-IN', { minimumFractionDigits: 0, maximumFractionDigits: 2 })}`
const esc = (s: any) => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c] as string))

/** The receipt lines for a completed ride (exported for tests). */
export function receiptLines(ride: any, gstPercent: number) {
  const tip = Math.max(0, Number(ride.tip) || 0)
  // Toll per km (lib/toll): inside totalFare, outside the fare (no GST on it).
  const autoToll = Math.max(0, Number(ride.autoToll) || 0)
  // Airport / station parking (lib/parking): the same — outside the fare, no GST.
  const parking = Math.max(0, Number(ride.parkingCharge) || 0)
  const total = Math.max(0, Number(ride.totalFare) || 0)            // fare incl. waiting/extras + tip + toll + parking
  const fare = Math.max(0, total - tip - autoToll - parking)
  const discount = ride.service === 'rental' ? 0 : Math.max(0, Number(ride.couponDiscount) || 0)
  const tolls = (Array.isArray(ride.tolls) ? ride.tolls : []).reduce((s: number, t: any) => s + (Number(t?.amount) || 0), 0)
  const r = Math.max(0, gstPercent) / 100
  const taxable = r > 0 ? Math.round((fare / (1 + r)) * 100) / 100 : fare
  const gst = Math.round((fare - taxable) * 100) / 100
  return { fare, taxable, cgst: Math.round((gst / 2) * 100) / 100, sgst: Math.round((gst - gst / 2) * 100) / 100, tip, discount, tolls, autoToll, parking, paid: Math.max(0, fare - discount) + tip + tolls + autoToll + parking }
}

/** After completion: email the receipt if switched on and the rider has an email. */
export async function emailRideReceipt(rideId: any): Promise<boolean> {
  const s: any = await getSettingsAsync().catch(() => ({}))
  if (s?.mail?.sendRideReceipts !== true || !mailReady(s.mail)) return false
  const ride: any = await Ride.findById(rideId).lean()
  if (!ride || ride.status !== 'completed' || ride.receiptEmailedAt) return false
  const user: any = ride.riderId ? await User.findById(ride.riderId).select('name email').lean() : null
  const to = String(user?.email || '').trim()
  if (!EMAIL_RE.test(to)) return false
  // Claim first, so two completions racing send one email.
  const claim = await Ride.updateOne({ _id: ride._id, receiptEmailedAt: null }, { $set: { receiptEmailedAt: new Date() } })
  if (!claim.modifiedCount) return false

  const company = rideInvoiceCompany(s.general)
  const l = receiptLines(ride, company.gstPercent)
  const when = new Date(ride.completedAt || ride.updatedAt || Date.now()).toLocaleString('en-IN', { timeZone: 'Asia/Kolkata', dateStyle: 'medium', timeStyle: 'short' })
  const what = SERVICE[ride.service] || 'Ride'
  const ref = String(ride._id).slice(-8).toUpperCase()
  const rows: [string, string][] = [
    [company.taxInvoice && company.gstPercent > 0 ? `${what} fare (incl. ${company.gstPercent}% GST)` : `${what} fare`, inr(l.fare)],
    ...(company.taxInvoice && l.fare > 0 && company.gstPercent > 0 ? [[`  Taxable value`, inr(l.taxable)], [`  CGST ${company.gstPercent / 2}%`, inr(l.cgst)], [`  SGST ${company.gstPercent / 2}%`, inr(l.sgst)]] as [string, string][] : []),
    ...(l.discount > 0 ? [[`Discount${ride.couponCode ? ` (${ride.couponCode})` : ''}`, `− ${inr(l.discount)}`]] as [string, string][] : []),
    ...(l.tip > 0 ? [[company.taxInvoice ? 'Tip (not subject to GST)' : 'Tip', inr(l.tip)]] as [string, string][] : []),
    ...(l.autoToll > 0 ? [[company.taxInvoice ? 'Toll charges (not subject to GST)' : 'Toll charges', inr(l.autoToll)]] as [string, string][] : []),
    ...(l.parking > 0 ? [[company.taxInvoice ? 'Parking charges (not subject to GST)' : 'Parking charges', inr(l.parking)]] as [string, string][] : []),
    ...(l.tolls > 0 ? [['Tolls (paid to the driver)', inr(l.tolls)]] as [string, string][] : []),
  ]
  const text = [
    `Hi ${user?.name || 'there'},`, '', `Thanks for riding with Gora Cabs. Here is your receipt for ${what.toLowerCase()} ${ref} on ${when}.`, '',
    `From: ${ride.pickupAddress || '—'}`, ...(ride.dropAddress ? [`To: ${ride.dropAddress}`] : []), '',
    ...rows.map(([a, b]) => `${a}: ${b}`), `Total: ${inr(l.paid)} (${ride.paymentMode || 'cash'})`, '',
    company.name ? `${company.name}${company.gstin ? ` · GSTIN ${company.gstin}` : ''}${company.address ? ` · ${company.address}` : ''}` : 'Gora Cabs',
    company.taxInvoice ? `SAC ${company.sac}. The full tax invoice is in the app under your ride.` : 'The full receipt is in the app under your ride.',
  ].join('\n')
  const html = `<div style="font-family:Arial,sans-serif;max-width:520px;color:#111">
<h2 style="color:#1C2656;margin:0 0 4px">Your Gora Cabs receipt</h2>
<p style="color:#555;margin:0 0 16px">${esc(what)} ${esc(ref)} · ${esc(when)}</p>
<p style="margin:0">From: ${esc(ride.pickupAddress || '—')}</p>${ride.dropAddress ? `<p style="margin:0">To: ${esc(ride.dropAddress)}</p>` : ''}
<table style="width:100%;border-collapse:collapse;margin:16px 0">${rows.map(([a, b]) => `<tr><td style="padding:4px 0;color:#333">${esc(a)}</td><td style="padding:4px 0;text-align:right">${esc(b)}</td></tr>`).join('')}
<tr><td style="padding:8px 0;border-top:1px solid #ddd;font-weight:bold">Total (${esc(ride.paymentMode || 'cash')})</td><td style="padding:8px 0;border-top:1px solid #ddd;text-align:right;font-weight:bold">${esc(inr(l.paid))}</td></tr></table>
<p style="color:#666;font-size:12px">${esc(company.name || 'Gora Cabs')}${company.gstin ? ` · GSTIN ${esc(company.gstin)}` : ''}${company.address ? ` · ${esc(company.address)}` : ''}${company.taxInvoice ? ` · SAC ${esc(company.sac)}<br>The full tax invoice is in the app under your ride.` : '<br>The full receipt is in the app under your ride.'}</p></div>`
  const sent = await trySendMail({ to, subject: `Your Gora Cabs receipt — ${what} ${ref}`, text, html })
  // Not sent (server refused / unreachable): drop the claim so the ride does
  // not claim a receipt that never went out. Nothing retries automatically.
  if (!sent) await Ride.updateOne({ _id: ride._id }, { $set: { receiptEmailedAt: null } })
  return sent
}
