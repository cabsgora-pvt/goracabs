// Idempotency for an admin's manual wallet credit/debit (rider: /api/wallet/admin,
// driver: /api/drivers/[id]/wallet).
//
// The admin page sends `requestId`, made once per intended adjustment (amount +
// type + reason) and re-sent when the admin retries after an error. The route
// claims `adminadj:<requestId>` in walletRechargeRefs inside the same atomic
// update as the $inc — the guard every other money credit uses — so a retry of
// a request that already went through moves no money and answers duplicate.
// Without requestId (an older admin page) the adjust works as before.

const KEY_RE = /^[A-Za-z0-9_-]{8,64}$/

/** undefined/null/'' → null (no key); a valid key → its token; anything else → false. */
export function adminAdjustToken(raw: unknown): string | null | false {
  if (raw === undefined || raw === null || raw === '') return null
  if (typeof raw !== 'string' || !KEY_RE.test(raw)) return false
  return `adminadj:${raw}`
}
