// ─────────────────────────────────────────────────────────────────────────────
// "Continue with Google" for the rider and driver apps.
//
// The app signs in with Google (google_sign_in, serverClientId = the project's
// Web OAuth client) and sends us the ID token. We check it ourselves against
// Google's published keys, with no SDK:
//   • RS256 signature by a key from GOOGLE_CERTS_URL (cached per Cache-Control)
//   • iss accounts.google.com, aud = our Web client id, not expired
//
// Google does not give us a phone number, and every Gora account is keyed by
// phone (rides, wallet, KYC, the one-device rule). So Google is a second way
// back into an account the person already proved a phone for:
//   1. Google sub already linked to an account → signed in.
//   2. Not linked → the app gets a short-lived link ticket, does the normal
//      phone OTP, and verify-otp links the Google account to that phone's
//      account. Next time step 1 applies.
// ─────────────────────────────────────────────────────────────────────────────
import crypto from 'crypto'
import jwt from 'jsonwebtoken'

/** The Web OAuth client of Firebase project gora-496107 (auto-created when the
 *  Google provider was enabled). The apps pass it as serverClientId, so it is
 *  the `aud` of every ID token they get. Env wins, for tests / a new project. */
export const GOOGLE_WEB_CLIENT_ID =
  process.env.GOOGLE_WEB_CLIENT_ID || '5281785999-ruop6m0aiq1olp99r043mfokqdobgf1v.apps.googleusercontent.com'

const CERTS_URL = () => process.env.GOOGLE_CERTS_URL || 'https://www.googleapis.com/oauth2/v3/certs'
const ISSUERS = new Set(['accounts.google.com', 'https://accounts.google.com'])
/** Clock skew allowed on exp / iat. */
const SKEW_SEC = 60

export type GoogleIdentity = {
  sub: string
  /** Only when Google says the address is verified. */
  email?: string
  name?: string
}

// ── Google's signing keys ───────────────────────────────────────────────────
let keyCache: { keys: Map<string, crypto.KeyObject>; expiresAt: number; fetchedAt: number } | null = null
let keysInFlight: Promise<void> | null = null

async function fetchKeys(): Promise<void> {
  const res = await fetch(CERTS_URL(), { cache: 'no-store' } as any)
  if (!res.ok) throw new Error(`google certs ${res.status}`)
  const body: any = await res.json()
  const keys = new Map<string, crypto.KeyObject>()
  for (const k of Array.isArray(body?.keys) ? body.keys : []) {
    if (k?.kty !== 'RSA' || !k.kid || !k.n || !k.e) continue
    try { keys.set(String(k.kid), crypto.createPublicKey({ key: { kty: 'RSA', n: k.n, e: k.e }, format: 'jwk' })) } catch {}
  }
  const maxAge = Number(/max-age=(\d+)/i.exec(res.headers.get('cache-control') || '')?.[1] || 0)
  const now = Date.now()
  // At least 5 min, at most 24 h, whatever the header says.
  const ttl = Math.min(Math.max(maxAge, 300), 86_400) * 1000
  keyCache = { keys, expiresAt: now + ttl, fetchedAt: now }
}

async function signingKey(kid: string): Promise<crypto.KeyObject | null> {
  const now = Date.now()
  const stale = !keyCache || keyCache.expiresAt <= now
  // An unknown kid right after Google rotates: refetch, but not more than once a minute.
  const unknown = !!keyCache && !keyCache.keys.has(kid) && now - keyCache.fetchedAt > 60_000
  if (stale || unknown) {
    if (!keysInFlight) keysInFlight = fetchKeys().finally(() => { keysInFlight = null })
    try { await keysInFlight } catch (e) {
      console.error('[google-signin] could not load Google keys', (e as any)?.message)
      if (!keyCache) return null
    }
  }
  return keyCache?.keys.get(kid) || null
}

/** For tests: forget the cached keys. */
export function resetGoogleKeyCache() { keyCache = null }

function b64json(part: string): any {
  try { return JSON.parse(Buffer.from(part, 'base64url').toString('utf8')) } catch { return null }
}

/**
 * The identity in a Google ID token, or null when the token is not one Google
 * issued for our Web client, has expired, or cannot be checked right now.
 */
export async function verifyGoogleIdToken(idToken: unknown): Promise<GoogleIdentity | null> {
  if (typeof idToken !== 'string' || idToken.length > 8192) return null
  const parts = idToken.split('.')
  if (parts.length !== 3) return null
  const header = b64json(parts[0])
  const claims = b64json(parts[1])
  if (!header || !claims || header.alg !== 'RS256' || typeof header.kid !== 'string') return null

  const key = await signingKey(header.kid)
  if (!key) return null
  let ok = false
  try {
    ok = crypto.verify('RSA-SHA256', Buffer.from(`${parts[0]}.${parts[1]}`), key, Buffer.from(parts[2], 'base64url'))
  } catch { ok = false }
  if (!ok) return null

  const now = Math.floor(Date.now() / 1000)
  if (!ISSUERS.has(String(claims.iss))) return null
  const aud = Array.isArray(claims.aud) ? claims.aud : [claims.aud]
  if (!aud.includes(GOOGLE_WEB_CLIENT_ID)) return null
  if (typeof claims.exp !== 'number' || claims.exp + SKEW_SEC < now) return null
  if (typeof claims.iat === 'number' && claims.iat - SKEW_SEC > now) return null
  if (typeof claims.sub !== 'string' || !claims.sub || claims.sub.length > 255) return null

  const verified = claims.email_verified === true || claims.email_verified === 'true'
  const email = verified && typeof claims.email === 'string' ? claims.email.trim().toLowerCase().slice(0, 254) : undefined
  const name = typeof claims.name === 'string' ? claims.name.trim().slice(0, 80) || undefined : undefined
  return { sub: claims.sub, ...(email ? { email } : {}), ...(name ? { name } : {}) }
}

// ── Link ticket: "this app holds Google account X", carried through the OTP ──
const TICKET_PURPOSE = 'google_link'
export const GOOGLE_TICKET_TTL_SECONDS = 15 * 60

export function signGoogleLinkTicket(kind: 'user' | 'driver', g: GoogleIdentity): string {
  return jwt.sign(
    { purpose: TICKET_PURPOSE, kind, sub: g.sub, email: g.email, name: g.name },
    process.env.JWT_SECRET!,
    { expiresIn: GOOGLE_TICKET_TTL_SECONDS },
  )
}

/** The Google identity in a link ticket for this app kind, or null. */
export function readGoogleLinkTicket(ticket: unknown, kind: 'user' | 'driver'): GoogleIdentity | null {
  if (typeof ticket !== 'string' || !ticket || ticket.length > 4096) return null
  try {
    const p: any = jwt.verify(ticket, process.env.JWT_SECRET!)
    if (p?.purpose !== TICKET_PURPOSE || p.kind !== kind || typeof p.sub !== 'string' || !p.sub) return null
    return { sub: p.sub, ...(p.email ? { email: String(p.email) } : {}), ...(p.name ? { name: String(p.name) } : {}) }
  } catch {
    return null
  }
}

/**
 * After a successful phone OTP that carried a link ticket: attach the Google
 * account to this phone's account. Never fails the sign-in. A Google account
 * already linked to a different Gora account is left there (one Google account,
 * one Gora account); relinking this account to a new Google account is allowed,
 * since the OTP just proved the phone.
 */
export async function linkGoogleAfterOtp(
  Model: any,
  id: any,
  ticket: unknown,
  kind: 'user' | 'driver',
): Promise<'linked' | 'taken' | 'none'> {
  const g = readGoogleLinkTicket(ticket, kind)
  if (!g) return 'none'
  try {
    const other = await Model.findOne({ googleSub: g.sub, _id: { $ne: id } }).select('_id').lean()
    if (other) return 'taken'
    const doc: any = await Model.findById(id).select('email').lean()
    const set: Record<string, any> = { googleSub: g.sub, googleLinkedAt: new Date() }
    if (g.email) set.googleEmail = g.email
    // A verified Google address fills an empty email; it never replaces one.
    if (g.email && !String(doc?.email || '').trim()) set.email = g.email
    await Model.updateOne({ _id: id }, { $set: set })
    return 'linked'
  } catch (e: any) {
    // E11000: the same Google account was linked elsewhere a moment ago.
    if (e?.code === 11000) return 'taken'
    console.error('[google-signin] link failed', e?.message)
    return 'none'
  }
}
