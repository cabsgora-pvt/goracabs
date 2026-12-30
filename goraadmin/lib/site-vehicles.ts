// Vehicle pictures for the public website. The photos are the admin's own
// vehicle-type images (Admin → Vehicles → Types, the ones the rider app shows),
// trimmed and converted to webp in public/site/vehicles. Client-safe: no
// server imports, so the fare check (a client component) can use it too.

export type VehicleKind = 'bike' | 'auto' | 'cab' | 'sedan' | 'suv' | 'truck'

/** Width × height of each file in public/site/vehicles (for width/height attributes). */
export const VEHICLE_SIZE: Record<VehicleKind, [number, number]> = {
  bike: [900, 639],
  auto: [900, 763],
  cab: [900, 559],
  sedan: [900, 450],
  suv: [900, 455],
  truck: [510, 358],
}

export function vehicleImage(kind: VehicleKind): string {
  return `/site/vehicles/${kind}.webp`
}

/** Which picture fits an admin vehicle type, from its name and category. */
export function vehicleKind(name: string, category = ''): VehicleKind {
  const s = `${category} ${name}`.toLowerCase()
  if (/bike|scooty|scooter|moto/.test(s)) return 'bike'
  if (/auto|rickshaw|e-?rick/.test(s)) return 'auto'
  if (/truck|tempo|loader|pickup/.test(s)) return 'truck'
  if (/suv|xl|innova|ertiga/.test(s)) return 'suv'
  if (/sedan|prime|dzire/.test(s)) return 'sedan'
  return 'cab'
}
