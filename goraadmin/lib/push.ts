// ─────────────────────────────────────────────────────────────────────────────
// Push notifications (FCM HTTP v1).
//
// Both apps store an fcmToken (Driver.fcmToken, User.fcmToken) and there was no
// code anywhere that ever sent one — so every screen polls instead: the driver
// feed every 4 s, the rider's ride status every 3 s. That is the structural
// reason dispatch has to be a shared pull-pool rather than Rapido's "instantly
// notifies nearby captains" offer.
//
// Credentials come from either source, env winning:
//   1. env — FCM_PROJECT_ID, FCM_CLIENT_EMAIL, FCM_PRIVATE_KEY
//   2. Settings.firebase in Mongo, editable at /settings/firebase in the admin
//
// Source 2 exists so going live does not require SSH + an .env edit + a PM2
// restart: paste the three service-account fields into the dashboard and the
// next push picks them up within CREDS_CACHE_TTL_MS.
//
// With neither set every call is a silent no-op, so dev and CI behave exactly
// as before.
// ─────────────────────────────────────────────────────────────────────────────
import crypto from 'crypto'
import { connectDB } from './mongodb'
import Settings from '@/models/Settings'
import { renderDriverText, type DriverPushText } from './driver-i18n'
import { renderRiderText, type RiderPushText } from './rider-i18n'

type PushMessage = {
  title: string
  body: string
  /** Delivered to the app as a data payload — keep values as strings. */
  data?: Record<string, string>
  /** Android channel; the driver app uses a high-priority ride channel. */
  channelId?: string
  /** Big picture shown in the notification (absolute https URL). */
  imageUrl?: string
  /**
   * No notification of its own: only the data reaches the app (high priority).
   * For a ride offer to a driver — the driver app's online service already
   * rings for every request it polls, and a second, system-shown notification
   * for the same offer would ring twice.
   */
  dataOnly?: boolean
  /**
   * Captain texts (lib/driver-i18n): pushToDriver sends title / body in the
   * driver's app language instead of the English `title` / `body` above.
   */
  i18n?: { title: DriverPushText; body: DriverPushText }
  /**
   * Rider texts (lib/rider-i18n, B25): pushToUser sends title / body in the
   * rider's app language (User.appLanguage) instead of the English ones.
   */
  riderI18n?: { title: RiderPushText; body: RiderPushText }
}

type Creds = { projectId: string; clientEmail: string; privateKey: string }

// Env vars carry "\n" escapes rather than real newlines; so does a private key
// pasted into a browser textarea, so both sources need the same normalisation.
function normaliseKey(k: string): string {
  return (k || '').replace(/\\n/g, '\n').trim()
}

function envCreds(): Creds | null {
  const projectId = process.env.FCM_PROJECT_ID || ''
  const clientEmail = process.env.FCM_CLIENT_EMAIL || ''
  const privateKey = normaliseKey(process.env.FCM_PRIVATE_KEY || '')
  if (!projectId || !clientEmail || !privateKey) return null
  return { projectId, clientEmail, privateKey }
}

// Settings are read per-push, so cache them. Short TTL: the admin expects a
// credential paste to take effect without a restart.
const CREDS_CACHE_TTL_MS = 60_000
let cachedCreds: { value: Creds | null; expiresAt: number } | null = null

async function credentials(): Promise<Creds | null> {
  const fromEnv = envCreds()
  if (fromEnv) return fromEnv

  const now = Date.now()
  if (cachedCreds && cachedCreds.expiresAt > now) return cachedCreds.value

  const fromBlock = (f: any): Creds | null => {
    const projectId = (f?.projectId || '').trim()
    const clientEmail = (f?.clientEmail || '').trim()
    const privateKey = normaliseKey(f?.privateKey || '')
    return projectId && clientEmail && privateKey ? { projectId, clientEmail, privateKey } : null
  }

  let value: Creds | null = null
  try {
    await connectDB()
    const s: any = await Settings.findOne({ key: 'global' }).select('firebase').lean()
    value = fromBlock(s?.firebase)
  } catch (e) {
    console.error('[push] could not read firebase settings from db', e)
    // Do not cache a lookup failure, so a transient DB blip cannot pin push off
    // for a minute.
    return null
  }

  // This project keeps settings in two places: /api/settings writes Mongo, while
  // lib/settings.ts reads data/settings.json (which is what the Maps key is
  // actually read from). Check the file too, so credentials work whichever store
  // they were saved into rather than silently doing nothing.
  if (!value) {
    try {
      const { getSettingsAsync } = await import('./settings')
      value = fromBlock((await getSettingsAsync() as any)?.firebase)
    } catch {
      // No settings file, or unreadable — the Mongo result stands.
    }
  }

  cachedCreds = { value, expiresAt: now + CREDS_CACHE_TTL_MS }
  return value
}

/** True when a usable service account is configured from either source. */
export async function isPushConfigured(): Promise<boolean> {
  return (await credentials()) !== null
}

// ── OAuth token, cached until shortly before expiry ──
let cachedToken: { value: string; expiresAt: number } | null = null

function b64url(input: Buffer | string): string {
  return Buffer.from(input).toString('base64url')
}

// One token exchange at a time: a broadcast (or a burst of ride pushes)
// arriving with no cached token used to make one OAuth call per message.
let tokenInFlight: Promise<string | null> | null = null

async function accessToken(creds: Creds, force = false): Promise<string | null> {
  const now = Date.now()
  if (!force && cachedToken && cachedToken.expiresAt > now + 60_000) return cachedToken.value
  if (tokenInFlight) return tokenInFlight
  tokenInFlight = fetchAccessToken(creds).finally(() => { tokenInFlight = null })
  return tokenInFlight
}

async function fetchAccessToken(creds: Creds): Promise<string | null> {
  const now = Date.now()
  try {
    const iat = Math.floor(now / 1000)
    const claim = {
      iss: creds.clientEmail,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: 'https://oauth2.googleapis.com/token',
      iat,
      exp: iat + 3600,
    }
    const unsigned = `${b64url(JSON.stringify({ alg: 'RS256', typ: 'JWT' }))}.${b64url(JSON.stringify(claim))}`
    const signature = crypto.createSign('RSA-SHA256').update(unsigned).sign(creds.privateKey)
    const assertion = `${unsigned}.${signature.toString('base64url')}`

    const res = await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
        assertion,
      }),
    })
    const data = await res.json()
    if (!data.access_token) {
      console.error('[push] token exchange failed', data.error_description || data.error)
      return null
    }
    cachedToken = { value: data.access_token, expiresAt: now + (data.expires_in || 3600) * 1000 }
    return cachedToken.value
  } catch (e) {
    console.error('[push] token error', e)
    return null
  }
}

/** The FCM HTTP v1 `message` for one device. */
export function fcmMessage(token: string, msg: PushMessage): Record<string, any> {
  if (msg.dataOnly) {
    return {
      token,
      // The title / body ride along as data, for an app that wants to show them.
      data: { ...(msg.data || {}), title: msg.title, body: msg.body },
      android: { priority: 'HIGH' },
      apns: {
        headers: { 'apns-priority': '5', 'apns-push-type': 'background' },
        payload: { aps: { 'content-available': 1 } },
      },
    }
  }
  return {
    token,
    notification: { title: msg.title, body: msg.body, ...(msg.imageUrl ? { image: msg.imageUrl } : {}) },
    data: msg.data || {},
    android: {
      priority: 'HIGH',
      notification: {
        channel_id: msg.channelId || 'ride_requests',
        sound: 'default',
      },
    },
    apns: {
      headers: { 'apns-priority': '10' },
      payload: { aps: { sound: 'default', 'content-available': 1 } },
    },
  }
}

/**
 * Sends to one device token. Resolves false on any failure — a push must never
 * break the request that triggered it.
 *
 * Returns 'stale' only when FCM reports the token itself is dead
 * (UNREGISTERED), so the caller can clear it off the Driver/User document. An
 * INVALID_ARGUMENT is NOT stale: it is as often our message (a bad image URL,
 * a too-long field) as the token, and dropping a live token on it cut that
 * phone off from every later push.
 */
export async function sendPush(
  token: string | null | undefined,
  msg: PushMessage,
): Promise<'sent' | 'stale' | 'skipped'> {
  if (!token) return 'skipped'
  const creds = await credentials()
  if (!creds) return 'skipped'
  const auth = await accessToken(creds)
  if (!auth) return 'skipped'

  try {
    const res = await fetch(
      `https://fcm.googleapis.com/v1/projects/${creds.projectId}/messages:send`,
      {
        method: 'POST',
        headers: { Authorization: `Bearer ${auth}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ message: fcmMessage(token, msg) }),
      },
    )
    if (res.ok) return 'sent'
    const err = await res.json().catch(() => ({}))
    const status = err?.error?.details?.[0]?.errorCode || err?.error?.status
    // Not a bare 404 / NOT_FOUND: a wrong project id answers that for every
    // token, and would wipe them all.
    if (status === 'UNREGISTERED') return 'stale'
    console.error('[push] send failed', res.status, status)
    return 'skipped'
  } catch (e) {
    console.error('[push] send error', e)
    return 'skipped'
  }
}

/** Parallel sends at most for one broadcast (lib/notifications). */
export const BROADCAST_CONCURRENCY = 10

/**
 * Sends `msg` to many devices, BROADCAST_CONCURRENCY at a time (a broadcast
 * used to open one request per phone all at once). `onStale` is called for a
 * token FCM reports dead. Resolves when all are done; never throws.
 */
export async function sendPushMany(
  targets: { token: string; onStale?: () => Promise<unknown> }[],
  msg: PushMessage,
  concurrency = BROADCAST_CONCURRENCY,
): Promise<{ sent: number; stale: number }> {
  let next = 0, sent = 0, stale = 0
  const worker = async () => {
    while (next < targets.length) {
      const t = targets[next++]
      const r = await sendPush(t.token, msg).catch(() => 'skipped' as const)
      if (r === 'sent') sent++
      else if (r === 'stale') { stale++; await t.onStale?.().catch(() => {}) }
    }
  }
  await Promise.all(Array.from({ length: Math.max(1, Math.min(concurrency, targets.length)) }, worker))
  return { sent, stale }
}

/** Fire-and-forget helper for request paths that must not wait on delivery. */
export function sendPushAsync(token: string | null | undefined, msg: PushMessage): void {
  void sendPush(token, msg).catch(() => {})
}

// ── Addressed helpers ────────────────────────────────────────────────────────
// Every caller previously had to load the document, dig out .fcmToken and pass
// it in, and nothing ever acted on the 'stale' result — so a token from a
// reinstalled app stayed on the record forever and every later push to that
// person silently failed. These wrap both halves.

async function pushToDoc(
  Model: any,
  id: any,
  msg: PushMessage,
): Promise<'sent' | 'stale' | 'skipped'> {
  if (!id) return 'skipped'
  try {
    await connectDB()
    const doc: any = await Model.findById(id).select(msg.i18n || msg.riderI18n ? 'fcmToken appLanguage' : 'fcmToken').lean()
    const token = doc?.fcmToken
    if (!token) return 'skipped'
    const result = await sendPush(token, localised(msg, doc?.appLanguage))
    // FCM says this device is gone — drop it so we stop paying for the call and
    // so a future token for the same person is not shadowed by a dead one.
    if (result === 'stale') {
      await Model.updateOne({ _id: id }, { $unset: { fcmToken: 1 } }).catch(() => {})
    }
    return result
  } catch (e) {
    console.error('[push] addressed send failed', e)
    return 'skipped'
  }
}

/** `msg` with its captain (i18n) or rider (riderI18n) texts rendered in
 *  `lang` (English when unset). */
export function localised(msg: PushMessage, lang: string | null | undefined): PushMessage {
  if (msg.riderI18n) {
    const { riderI18n, ...plain } = msg
    return { ...plain, title: renderRiderText(lang, riderI18n.title), body: renderRiderText(lang, riderI18n.body) }
  }
  if (!msg.i18n) return msg
  const { i18n, ...rest } = msg
  return { ...rest, title: renderDriverText(lang, i18n.title), body: renderDriverText(lang, i18n.body) }
}

/** Push to a driver by id, clearing the token if FCM reports it dead. */
export async function pushToDriver(driverId: any, msg: PushMessage) {
  const { default: Driver } = await import('@/models/Driver')
  return pushToDoc(Driver, driverId, msg)
}

/** Push to a rider by id, clearing the token if FCM reports it dead. */
export async function pushToUser(userId: any, msg: PushMessage) {
  const { default: User } = await import('@/models/User')
  return pushToDoc(User, userId, msg)
}

// ── Verification ─────────────────────────────────────────────────────────────
/**
 * Proves the configured service account actually works, by doing a real OAuth
 * exchange against Google rather than just checking the fields are non-empty.
 *
 * Exists because the admin's "Test Notification" button used to be a 1.5 s
 * setTimeout that always reported success — the one control an operator would
 * use to confirm push was live told them it was, whether or not it was.
 *
 * Pass a device token to also send a real notification to it.
 */
export async function verifyPushCredentials(token?: string): Promise<{
  ok: boolean
  source: 'env' | 'settings' | 'none'
  message: string
  delivered?: 'sent' | 'stale' | 'skipped'
}> {
  const source: 'env' | 'settings' | 'none' = envCreds() ? 'env' : 'settings'
  const creds = await credentials()
  if (!creds) {
    return {
      ok: false,
      source: 'none',
      message: 'No Firebase service account configured. Fill in Project ID, Client Email and Private Key (or set the FCM_* environment variables).',
    }
  }

  // force=true so a freshly pasted key is actually exercised rather than the
  // previous key's still-valid cached token being reported as success.
  const auth = await accessToken(creds, true)
  if (!auth) {
    return {
      ok: false,
      source,
      message: 'Google rejected these credentials. Check that the private key was pasted whole and matches this client email.',
    }
  }

  if (!token) {
    return {
      ok: true,
      source,
      message: `Credentials valid for project "${creds.projectId}" (from ${source === 'env' ? 'environment' : 'admin settings'}). Push is live.`,
    }
  }

  const delivered = await sendPush(token, {
    title: 'Gora test notification',
    body: 'Push notifications are working.',
    channelId: 'ride_updates',
    data: { type: 'test' },
  })
  return {
    ok: delivered === 'sent',
    source,
    delivered,
    message: delivered === 'sent'
      ? 'Test notification delivered to that device.'
      : delivered === 'stale'
      ? 'Credentials are valid, but that device token is no longer registered.'
      : 'Credentials are valid, but the send was rejected.',
  }
}

/** Fire-and-forget variants for request paths that must not wait on delivery. */
export function pushToDriverAsync(driverId: any, msg: PushMessage): void {
  void pushToDriver(driverId, msg).catch(() => {})
}
export function pushToUserAsync(userId: any, msg: PushMessage): void {
  void pushToUser(userId, msg).catch(() => {})
}
