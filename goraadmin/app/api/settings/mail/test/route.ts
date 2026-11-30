export const dynamic = 'force-dynamic'
import { NextRequest, NextResponse } from 'next/server'
import nodemailer from 'nodemailer'
import { guardAdmin } from '@/lib/admin-guard'
import { getSettingsAsync } from '@/lib/settings'

// POST { to } → connects to the SAVED SMTP server and sends one test email.
// Answers with what the mail server said (never the password). Replaces a
// button that always reported success without sending anything.
export async function POST(req: NextRequest) {
  const denied = await guardAdmin(req); if (denied) return denied
  const b = await req.json().catch(() => ({}))
  const to = String(b?.to || '').trim()
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(to)) return NextResponse.json({ error: 'Enter the email address to send the test to' }, { status: 400 })

  const s: any = await getSettingsAsync().catch(() => ({}))
  const m = s?.mail || {}
  const host = String(m.host || '').trim()
  const port = Number(m.port) || 587
  if (!host) return NextResponse.json({ error: 'Save the SMTP host first' }, { status: 400 })
  const from = String(m.fromEmail || m.username || '').trim()
  if (!from) return NextResponse.json({ error: 'Save the From email first' }, { status: 400 })

  try {
    const transport = nodemailer.createTransport({
      host, port, secure: port === 465,
      auth: m.username ? { user: String(m.username), pass: String(m.password || '') } : undefined,
      connectionTimeout: 10_000, greetingTimeout: 10_000, socketTimeout: 15_000,
    })
    await transport.verify()
    const info = await transport.sendMail({
      from: m.fromName ? `"${String(m.fromName).replace(/"/g, '')}" <${from}>` : from,
      to,
      subject: 'Gora Cabs: test email',
      text: 'This is a test email from the Gora Cabs admin panel. Your mail settings work.',
    })
    return NextResponse.json({ ok: true, message: `Sent to ${to}`, id: info.messageId })
  } catch (e: any) {
    // e.g. "Invalid login: 535 Authentication failed" — the server's words.
    return NextResponse.json({ ok: false, error: String(e?.message || 'Could not send').slice(0, 300) }, { status: 502 })
  }
}
