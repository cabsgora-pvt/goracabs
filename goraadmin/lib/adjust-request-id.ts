// Admin pages (client): one requestId per intended wallet adjustment, for the
// server's idempotency guard (lib/admin-adjust-key). The same amount + type +
// reason keeps its id until it succeeds, so a retry after an error (the first
// call may have gone through) cannot add the money twice; after a success the
// next adjustment gets a fresh id, so a deliberate repeat still works.

function freshId(): string {
  const c: any = (globalThis as any).crypto
  if (c?.randomUUID) return c.randomUUID()
  const b = new Uint8Array(16)
  c.getRandomValues(b)
  return Array.from(b, x => x.toString(16).padStart(2, '0')).join('')
}

export function makeAdjustRequestIds() {
  let cur: { sig: string; id: string } | null = null
  return {
    /** The id for this adjustment (reused while it has not succeeded). */
    idFor(sig: string): string {
      if (!cur || cur.sig !== sig) cur = { sig, id: freshId() }
      return cur.id
    },
    /** Call after a success: the next adjustment gets a new id. */
    done(): void { cur = null },
  }
}
