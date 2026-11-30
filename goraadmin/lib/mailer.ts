// Email through the SMTP server saved in Admin → Settings → Mail. One cached
// transport per settings version; never throws to the caller of trySendMail.
import nodemailer from 'nodemailer'
import { getSettingsAsync } from './settings'

let cached: { key: string; t: nodemailer.Transporter } | null = null

export async function mailSettings(): Promise<any> {
  try { return (await getSettingsAsync())?.mail || {} } catch { return {} }
}

/** Ready to send: a host and a From address are saved. */
export function mailReady(m: any): boolean {
  return !!String(m?.host || '').trim() && !!String(m?.fromEmail || m?.username || '').trim()
}

function transportFor(m: any): nodemailer.Transporter {
  const port = Number(m.port) || 587
  const key = [m.host, port, m.username, m.password].join('|')
  if (cached?.key === key) return cached.t
  const t = nodemailer.createTransport({
    host: String(m.host), port, secure: port === 465,
    auth: m.username ? { user: String(m.username), pass: String(m.password || '') } : undefined,
    connectionTimeout: 10_000, greetingTimeout: 10_000, socketTimeout: 20_000,
  })
  cached = { key, t }
  return t
}

/** Sends one email; false (logged) when mail is not set up or the server refused. */
export async function trySendMail(msg: { to: string; subject: string; text: string; html?: string }): Promise<boolean> {
  const m = await mailSettings()
  if (!mailReady(m)) return false
  const from = String(m.fromEmail || m.username).trim()
  try {
    await transportFor(m).sendMail({
      from: m.fromName ? `"${String(m.fromName).replace(/"/g, '')}" <${from}>` : from,
      to: msg.to, subject: msg.subject, text: msg.text, html: msg.html,
    })
    return true
  } catch (e) {
    console.error('[mail] send failed', (e as any)?.message || e)
    return false
  }
}
