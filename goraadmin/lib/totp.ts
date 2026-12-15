import crypto from 'crypto'

// ─────────────────────────────────────────────────────────────────────────────
// Admin two-step login: time-based one-time codes (RFC 6238 — HMAC-SHA1, 30 s
// steps, 6 digits), the codes Google Authenticator / Authy / Microsoft
// Authenticator show. No package: node crypto only.
//
// The secret is stored ENCRYPTED (AES-256-GCM) so a leaked database backup
// does not hand out second factors. Key: sha256 of ADMIN_TOTP_KEY, or of
// JWT_SECRET when that is not set. Changing that key makes stored secrets
// unreadable — the admin then cannot finish a login until 2FA is reset with
// `node scripts/admin-2fa-reset.js <email>` on the server.
// Recovery codes are stored as sha256 hashes and work once each.
// ─────────────────────────────────────────────────────────────────────────────

export const TOTP_STEP_S = 30
export const TOTP_DIGITS = 6
/** Steps either side of now that still count (phone clock drift). */
export const TOTP_WINDOW = 1
export const RECOVERY_CODES = 10

const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'

export function base32Encode(buf: Buffer): string {
  let bits = 0, value = 0, out = ''
  for (const byte of buf) {
    value = (value << 8) | byte; bits += 8
    while (bits >= 5) { out += B32[(value >>> (bits - 5)) & 31]; bits -= 5 }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31]
  return out
}

export function base32Decode(s: string): Buffer {
  const clean = s.toUpperCase().replace(/[\s=-]/g, '')
  let bits = 0, value = 0
  const out: number[] = []
  for (const ch of clean) {
    const i = B32.indexOf(ch)
    if (i < 0) throw new Error('bad base32')
    value = (value << 5) | i; bits += 5
    if (bits >= 8) { out.push((value >>> (bits - 8)) & 255); bits -= 8 }
  }
  return Buffer.from(out)
}

/** A new random secret (160 bits), base32. */
export function newTotpSecret(): string { return base32Encode(crypto.randomBytes(20)) }

export function totpStep(atMs = Date.now()): number { return Math.floor(atMs / 1000 / TOTP_STEP_S) }

/** The code for one 30-second step. */
export function totpCode(secretB32: string, step: number): string {
  const msg = Buffer.alloc(8)
  msg.writeUInt32BE(Math.floor(step / 2 ** 32), 0)
  msg.writeUInt32BE(step >>> 0, 4)
  const h = crypto.createHmac('sha1', base32Decode(secretB32)).update(msg).digest()
  const off = h[h.length - 1] & 15
  const n = ((h[off] & 127) << 24) | (h[off + 1] << 16) | (h[off + 2] << 8) | h[off + 3]
  return String(n % 10 ** TOTP_DIGITS).padStart(TOTP_DIGITS, '0')
}

/** The step `code` belongs to (within ±TOTP_WINDOW of now), or null. */
export function matchTotp(secretB32: string, code: string, atMs = Date.now()): number | null {
  const c = String(code || '').replace(/\s/g, '')
  if (!/^\d{6}$/.test(c)) return null
  const now = totpStep(atMs)
  for (let d = -TOTP_WINDOW; d <= TOTP_WINDOW; d++) {
    const expect = totpCode(secretB32, now + d)
    if (crypto.timingSafeEqual(Buffer.from(expect), Buffer.from(c))) return now + d
  }
  return null
}

/** otpauth:// link an authenticator app understands (manual key also works). */
export function otpauthUri(secretB32: string, account: string, issuer = 'Gora Admin'): string {
  const label = encodeURIComponent(`${issuer}:${account}`)
  return `otpauth://totp/${label}?secret=${secretB32}&issuer=${encodeURIComponent(issuer)}&algorithm=SHA1&digits=${TOTP_DIGITS}&period=${TOTP_STEP_S}`
}

function key(): Buffer {
  const k = process.env.ADMIN_TOTP_KEY || process.env.JWT_SECRET
  if (!k) throw new Error('No key for the 2FA secret (ADMIN_TOTP_KEY / JWT_SECRET)')
  return crypto.createHash('sha256').update('gora-admin-totp-v1:' + k).digest()
}

/** Encrypts a base32 secret for storage: v1.<iv>.<tag>.<data> (base64url). */
export function sealSecret(secretB32: string): string {
  const iv = crypto.randomBytes(12)
  const c = crypto.createCipheriv('aes-256-gcm', key(), iv)
  const data = Buffer.concat([c.update(secretB32, 'utf8'), c.final()])
  return ['v1', iv.toString('base64url'), c.getAuthTag().toString('base64url'), data.toString('base64url')].join('.')
}

/** The base32 secret, or null when it cannot be read (key changed / damaged). */
export function openSecret(sealed: string | undefined | null): string | null {
  try {
    const [v, iv, tag, data] = String(sealed || '').split('.')
    if (v !== 'v1' || !iv || !tag || !data) return null
    const d = crypto.createDecipheriv('aes-256-gcm', key(), Buffer.from(iv, 'base64url'))
    d.setAuthTag(Buffer.from(tag, 'base64url'))
    return Buffer.concat([d.update(Buffer.from(data, 'base64url')), d.final()]).toString('utf8')
  } catch { return null }
}

/** Ten one-time recovery codes like "k7q2-m9xd" and their stored hashes. */
export function newRecoveryCodes(): { codes: string[]; hashes: string[] } {
  const alpha = 'abcdefghjkmnpqrstuvwxyz23456789'
  const codes = Array.from({ length: RECOVERY_CODES }, () => {
    const b = crypto.randomBytes(8)
    const s = Array.from(b, x => alpha[x % alpha.length]).join('')
    return `${s.slice(0, 4)}-${s.slice(4)}`
  })
  return { codes, hashes: codes.map(hashRecovery) }
}

export function hashRecovery(code: string): string {
  return crypto.createHash('sha256').update('gora-recovery:' + String(code).toLowerCase().replace(/[\s-]/g, '')).digest('hex')
}

/** Does it look like a recovery code (xxxx-xxxx) rather than a 6-digit code? */
export function looksLikeRecovery(code: string): boolean {
  return /^[a-z0-9]{4}-?[a-z0-9]{4}$/i.test(String(code || '').trim())
}
