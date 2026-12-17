// The Gora Captain ID on the driver's ID card: "GC-" and the driver's
// serial number (Driver.serialNo, given once, never reused) in six digits —
// GC-000123. Longer serials keep all their digits (GC-1234567).
export function captainIdOf(serialNo: any): string {
  const n = Math.max(0, Math.floor(Number(serialNo) || 0))
  return `GC-${String(n).padStart(6, '0')}`
}
