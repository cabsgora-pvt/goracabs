import { connectDB } from '@/lib/mongodb'
import Settings from '@/models/Settings'
import SOSContact from '@/models/SOSContact'
import SOSAlert from '@/models/SOSAlert'
import Ride from '@/models/Ride'
import SosEscalation from '@/models/SosEscalation'
import { sendSms } from '@/lib/sms'
import { trySendMail } from '@/lib/mailer'

// ─────────────────────────────────────────────────────────────────────────────
// SOS escalation (contract C4). POST /api/support/sos-alert stores the alert,
// then awaits this (with a time cap) to learn whether anyone outside was told:
//   • SMS to settings.support.opsPhones and the person's own SOS contacts —
//     ONLY with the SOS DLT template (sms.<provider>.sosTemplateId + its text
//     sosTemplateText), never the OTP template. Twilio has no DLT templates.
//   • email to settings.support.opsEmails (comma list) when mail is set up.
// `escalated` is true only when at least one of those was handed over to the
// SMS provider / mail server. Storing the alert alone is NOT escalation.
// Every attempt (and every skip, with its reason) is logged to SosEscalation
// and the outcome copied onto the alert, so the SOS page shows failures.
//
// Not sent:
//   • reviewer demo accounts (skipped 'demo');
//   • outside production — logged as stubbed — so a local test can never text
//     or mail a real person. The one local exception is an SMS provider URL on
//     this machine (127.0.0.1 / localhost): a test sink, not a phone network.
// ─────────────────────────────────────────────────────────────────────────────

export type SosAlertLike = {
  _id?: any; rideId?: any; triggeredBy?: 'user' | 'driver' | string
  name?: string; phone?: string; lat?: number; lng?: number; address?: string
}

const MAX_RECIPIENTS = 10

/** Registered with DLT as the SOS template; {#var#} are filled in order. */
export const SOS_TEMPLATE_DEFAULT = 'GORA SOS: {#var#} {#var#} needs help. Ride {#var#}. Location {#var#} - Gora Cabs'

function phones(list: unknown): string[] {
  return String(list || '').split(/[,;\s]+/).map(p => p.replace(/\D/g, '').slice(-10)).filter(p => p.length === 10)
}
function emails(list: unknown): string[] {
  return String(list || '').split(/[,;\s]+/).map(e => e.trim()).filter(e => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e)).slice(0, 5)
}

function parts(a: SosAlertLike, ride: any) {
  const who = a.triggeredBy === 'driver' ? 'Driver' : 'Rider'
  const map = typeof a.lat === 'number' && typeof a.lng === 'number' ? `https://maps.google.com/?q=${a.lat},${a.lng}` : ''
  const rideNo = ride?.rideNumber || (ride?._id ? String(ride._id).slice(-6) : '')
  return { who, name: a.name || '', phone: a.phone || 'no phone', ride: rideNo || '-', address: String(a.address || '').slice(0, 80), map }
}

/** Free text (email body, and the SMS when the template text is empty). */
export function sosMessage(a: SosAlertLike, ride: any): string {
  const p = parts(a, ride)
  const rideTxt = p.ride !== '-' ? ` Ride ${p.ride}.` : ''
  return `GORA SOS: ${p.who} ${p.name} (${p.phone}) needs help.${rideTxt}${p.address ? ' ' + p.address : ''}${p.map ? ' ' + p.map : ''}`.slice(0, 300)
}

/** The SOS SMS text from the admin's DLT template text. {#var#} placeholders
 *  are filled in order: 1 who (Rider/Driver), 2 name (phone), 3 ride number,
 *  4 map link (address when there is no location). Named {who} {name} {phone}
 *  {ride} {address} {map} work too. */
export function sosTemplateMessage(template: string, a: SosAlertLike, ride: any): string {
  const p = parts(a, ride)
  const seq = [p.who, `${p.name} (${p.phone})`.trim(), p.ride, p.map || p.address || '-']
  let i = 0
  return String(template || SOS_TEMPLATE_DEFAULT)
    .replace(/\{#var#\}/gi, () => seq[i++] ?? '')
    .replace(/\{(who|name|phone|ride|address|map)\}/g, (_m, k) => (p as any)[k] || '')
    .slice(0, 480)
}

/** The SOS SMS channel: provider + the SOS template, or why it cannot be used. */
export function sosSmsChannel(sms: any): { ok: true; templateId?: string; template: string; loopback: boolean } | { ok: false; reason: string } {
  const provider = String(sms?.provider || 'smsindori').toLowerCase()
  const c = sms?.[provider] || {}
  const template = String(c.sosTemplateText || '').trim() || SOS_TEMPLATE_DEFAULT
  let loopback = false
  try { loopback = provider === 'smsindori' && !!c.apiUrl && ['127.0.0.1', 'localhost'].includes(new URL(String(c.apiUrl)).hostname) } catch { /* bad URL */ }
  if (provider === 'twilio') return { ok: true, template, loopback: false }
  const templateId = String(c.sosTemplateId || '').trim()
  if (!templateId) return { ok: false, reason: 'no_sos_template' }
  // The OTP template id is never used for an SOS (DLT would reject it, or worse).
  if (templateId === String(c.templateId || '').trim()) return { ok: false, reason: 'no_sos_template' }
  return { ok: true, templateId, template, loopback }
}

export type SosEscalationResult = { escalated: boolean; sent: number; skipped?: string; recipients: any[]; stubbed: boolean }

export async function escalateSos(alert: SosAlertLike, opts: { personId?: string; isDemo?: boolean } = {}): Promise<SosEscalationResult> {
  await connectDB()
  const s: any = await Settings.findOne({ key: 'global' }).select('support sms').lean()
  const ride: any = alert.rideId ? await Ride.findById(alert.rideId).select('riderId driverId rideNumber isDemo').lean().catch(() => null) : null
  const finish = async (out: SosEscalationResult) => {
    await SosEscalation.create({
      alertId: alert._id, rideId: alert.rideId || undefined, recipients: out.recipients, stubbed: out.stubbed,
      skipped: out.skipped, escalated: out.escalated,
    }).catch(() => {})
    if (alert._id) {
      const channels = Array.from(new Set(out.recipients.filter(r => r.ok).map(r => (r.kind === 'ops_email' ? 'email' : 'sms'))))
      await SOSAlert.updateOne({ _id: alert._id }, { $set: { escalated: out.escalated, escalation: { channels, skipped: out.skipped || '' } } }).catch(() => {})
    }
    return out
  }

  // Reviewer demo accounts never text or mail anyone.
  if (opts.isDemo || ride?.isDemo === true) return finish({ escalated: false, sent: 0, skipped: 'demo', recipients: [], stubbed: false })

  const personId = opts.personId || (ride ? String(alert.triggeredBy === 'driver' ? ride.driverId || '' : ride.riderId || '') : '')
  const contacts: any[] = personId
    ? await SOSContact.find({ ownerId: personId, isActive: true }).select('phone').limit(MAX_RECIPIENTS).lean()
    : []
  const seen = new Set<string>()
  const to: { phone: string; kind: 'ops' | 'contact' }[] = []
  for (const p of phones(s?.support?.opsPhones)) if (!seen.has(p)) { seen.add(p); to.push({ phone: p, kind: 'ops' }) }
  for (const c of contacts) for (const p of phones(c.phone)) if (!seen.has(p)) { seen.add(p); to.push({ phone: p, kind: 'contact' }) }
  const smsTo = to.slice(0, MAX_RECIPIENTS)
  const mailTo = emails(s?.support?.opsEmails)
  if (!smsTo.length && !mailTo.length) return finish({ escalated: false, sent: 0, skipped: 'no_recipients', recipients: [], stubbed: false })

  const prod = process.env.NODE_ENV === 'production'
  const channel = sosSmsChannel(s?.sms)
  const results: any[] = []
  let stubbed = false
  let skipped: string | undefined

  if (smsTo.length) {
    if (!channel.ok) {
      skipped = channel.reason
      for (const r of smsTo) results.push({ ...r, ok: false, result: 'not sent: no SOS SMS template set (Settings → SMS)' })
    } else if (!prod && !channel.loopback) {
      stubbed = true
      for (const r of smsTo) results.push({ ...r, ok: false, result: 'stubbed (not production)' })
    } else {
      const msg = sosTemplateMessage(channel.template, alert, ride)
      const sent = await Promise.all(smsTo.map(r => sendSms(r.phone, msg, channel.templateId ? { templateId: channel.templateId } : {})
        .catch((e: any) => ({ success: false, message: e?.message || 'failed' }))))
      smsTo.forEach((r, i) => results.push({ ...r, ok: !!sent[i].success, result: String(sent[i].message || '').slice(0, 200) }))
    }
  }

  if (mailTo.length) {
    if (!prod) {
      stubbed = true
      for (const e of mailTo) results.push({ email: e, kind: 'ops_email', ok: false, result: 'stubbed (not production)' })
    } else {
      const text = sosMessage(alert, ride)
      for (const e of mailTo) {
        const ok = await trySendMail({ to: e, subject: 'GORA SOS alert', text: `${text}\n\nOpen the admin panel: SOS alerts.` }).catch(() => false)
        results.push({ email: e, kind: 'ops_email', ok, result: ok ? 'mail sent' : 'mail not sent (Settings → Mail)' })
      }
    }
  }

  const sentN = results.filter(r => r.ok).length
  if (!sentN && !skipped) skipped = stubbed ? 'not_production' : 'all_failed'
  return finish({ escalated: sentN > 0, sent: sentN, skipped: sentN ? undefined : skipped, recipients: results, stubbed })
}
