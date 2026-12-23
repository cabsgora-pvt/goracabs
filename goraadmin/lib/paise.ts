// Wallet amounts in whole paise (B23).
//
// Money in this app is rupees with at most two decimals, stored as doubles.
// Adding two-decimal doubles is not exact in IEEE floating point: a wallet at
// 134 that pays 103.95 ends at 30.049999999999997, and a ride's figures summed
// from 2-decimal parts can be 30.050000000000011. MongoDB's $inc keeps that
// drift forever. The shared wallet helpers therefore round what they add to
// whole paise (paiseInc) and, after the $inc, snap a balance that still came
// out off whole paise back onto it (snapPaise). Both move a value by far less
// than one paisa: no amount anyone sees or is charged changes.

/** ₹ rounded to whole paise (0 for anything that is not a finite number). */
export function paise(v: unknown): number {
  const n = Number(v)
  return Number.isFinite(n) ? Math.round(n * 100) / 100 : 0
}

/** Every amount of a $inc rounded to whole paise. */
export function paiseInc<T extends Record<string, number>>(inc: T): T {
  const out: Record<string, number> = {}
  for (const [k, v] of Object.entries(inc)) out[k] = paise(v)
  return out as T
}

/**
 * After a $inc on a money field: when the value read back is off whole paise,
 * set it to the rounded value — only while it is still exactly that value, so
 * a concurrent move is never overwritten (that one snaps it instead). Returns
 * the value to report (the rounded one when it was snapped or already
 * whole, else the one read back).
 */
export async function snapPaise(Model: any, id: any, field: string, value: unknown): Promise<number | undefined> {
  if (typeof value !== 'number' || !Number.isFinite(value)) return value as any
  const r = paise(value)
  if (r === value || id == null) return value
  try {
    const res = await Model.updateOne({ _id: id, [field]: value }, { $set: { [field]: r } })
    return res?.modifiedCount ? r : value
  } catch {
    return value
  }
}
