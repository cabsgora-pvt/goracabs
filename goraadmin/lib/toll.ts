// ─────────────────────────────────────────────────────────────────────────────
// Toll per km (Zones → Pricing, per service and vehicle; 0 = none).
//
// The admin sets ₹/km for a taxi, parcel or outstation row. The estimate adds
// round(km × rate) to the price the rider sees (the same km the fare uses;
// outstation: the whole trip, ×2 for a round trip), signs it in the quote,
// and the booking keeps it apart from the fare as `ride.autoToll`:
//   • no commission and no coupon on it — the driver gets all of it;
//   • it is on the rider's bill as "Toll charges" and in what they pay
//     (lib/settlement figuresFor adds it to amountDue and driverEarning);
//   • no GST on it (outstation GST is on the fare only).
// Rental and hire-a-driver never get one. Tolls the driver enters during an
// outstation trip (/rides/{id}/toll, `tollCharge`) are separate and unchanged.
// ─────────────────────────────────────────────────────────────────────────────

export const TOLL_SERVICES = ['taxi', 'delivery', 'outstation'] as const
export const MAX_TOLL_PER_KM = 20

/** The row's toll rate, ₹ per km (0 when unset, invalid or not a toll service). */
export function tollRateOf(row: any, service: string): number {
  if (!(TOLL_SERVICES as readonly string[]).includes(service)) return 0
  const r = Number(row?.tollPerKm)
  return Number.isFinite(r) && r > 0 ? Math.min(r, MAX_TOLL_PER_KM) : 0
}

/** ₹ toll for `km` at the row's rate, whole rupees. */
export function tollFor(row: any, service: string, km: number): number {
  const rate = tollRateOf(row, service)
  if (!rate || !Number.isFinite(km) || km <= 0) return 0
  return Math.round(km * rate)
}
