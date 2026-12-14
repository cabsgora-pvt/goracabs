import mongoose from 'mongoose'
import VehicleType from '@/models/VehicleType'
import Zone from '@/models/Zone'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import ParkingSpot from '@/models/ParkingSpot'
import DocumentType from '@/models/DocumentType'
import SubscriptionPlan from '@/models/SubscriptionPlan'
import IncentiveRule from '@/models/IncentiveRule'

// ─────────────────────────────────────────────────────────────────────────────
// Vehicle type names are stored as copies in many places, and dispatch matches
// drivers to rides BY NAME (lib/vehicle-tiers takersFilter on
// Driver.selectedVehicleTypeName = Ride.vehicleType). Renaming a type used to
// change only the VehicleType row, so every driver of that type stopped
// getting its rides and the zone fares stopped being found.
//
// On a rename the new name is copied to (matched by the type's id where the
// copy has one, else by the old name):
//   • zones.pricing[] / zones.rentalPackages[].vehicleTypeName
//   • drivers.selectedVehicleTypeName, drivers.vehicleType (legacy copy),
//     drivers.vehicles[].vehicleTypeName
//   • rides still waiting for a driver (status 'pending') — so they can still
//     be dispatched. Every other ride keeps the name it was booked with.
//   • incentive rules (vehicleTypeName)
//   • parking spots / document types / subscription plans: the new name is
//     ADDED to their vehicleTypes list (the old one stays, harmless).
// Withdrawal.vehicleType is a historical snapshot and is not touched.
// ─────────────────────────────────────────────────────────────────────────────

export const VEHICLE_TYPE_NAME_MAX = 40

const esc = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

/** Trimmed name, or an error; refuses a name another type already has (any case). */
export async function checkVehicleTypeName(raw: unknown, exceptId?: string): Promise<{ name: string } | { error: string; status: number }> {
  const name = typeof raw === 'string' ? raw.trim().replace(/\s+/g, ' ') : ''
  if (!name) return { error: 'Vehicle type name is required', status: 400 }
  if (name.length > VEHICLE_TYPE_NAME_MAX) return { error: `Vehicle type name is too long (${VEHICLE_TYPE_NAME_MAX} characters max)`, status: 400 }
  const dupe = await VehicleType.findOne({
    name: new RegExp(`^\\s*${esc(name)}\\s*$`, 'i'),
    ...(exceptId ? { _id: { $ne: exceptId } } : {}),
  }).select('_id').lean()
  if (dupe) return { error: `A vehicle type named "${name}" already exists`, status: 409 }
  return { name }
}

export type RenameCounts = Record<string, number>

export async function cascadeVehicleTypeRename(id: string, oldName: string, newName: string): Promise<RenameCounts> {
  if (!oldName || !newName || oldName === newName) return {}
  const oid = new mongoose.Types.ObjectId(id)
  const sid = String(id)
  const n = (r: any) => Number(r?.modifiedCount || 0)
  const noId = { $in: [null, ''] }
  const out: RenameCounts = {}

  // Zones: by id, then rows with no id by the old name.
  for (const arr of ['pricing', 'rentalPackages']) {
    const a = await Zone.updateMany({ [`${arr}.vehicleTypeId`]: oid },
      { $set: { [`${arr}.$[p].vehicleTypeName`]: newName } }, { arrayFilters: [{ 'p.vehicleTypeId': oid }] })
    const b = await Zone.updateMany({ [arr]: { $elemMatch: { vehicleTypeName: oldName, vehicleTypeId: null } } },
      { $set: { [`${arr}.$[p].vehicleTypeName`]: newName } }, { arrayFilters: [{ 'p.vehicleTypeName': oldName, 'p.vehicleTypeId': null }] })
    out[`zones.${arr}`] = n(a) + n(b)
  }

  // Drivers.
  out['drivers.selectedVehicleTypeName'] = n(await Driver.updateMany(
    { $or: [{ selectedVehicleTypeId: sid }, { selectedVehicleTypeId: noId, selectedVehicleTypeName: oldName }, { selectedVehicleTypeId: { $exists: false }, selectedVehicleTypeName: oldName }] },
    { $set: { selectedVehicleTypeName: newName } },
  ))
  out['drivers.vehicleType'] = n(await Driver.updateMany({ vehicleType: oldName }, { $set: { vehicleType: newName } }))
  const v1 = await Driver.updateMany({ 'vehicles.vehicleTypeId': sid },
    { $set: { 'vehicles.$[v].vehicleTypeName': newName } }, { arrayFilters: [{ 'v.vehicleTypeId': sid }] })
  const v2 = await Driver.updateMany({ vehicles: { $elemMatch: { vehicleTypeName: oldName, vehicleTypeId: noId } } },
    { $set: { 'vehicles.$[v].vehicleTypeName': newName } }, { arrayFilters: [{ 'v.vehicleTypeName': oldName, 'v.vehicleTypeId': noId }] })
  const v3 = await Driver.updateMany({ vehicles: { $elemMatch: { vehicleTypeName: oldName, vehicleTypeId: { $exists: false } } } },
    { $set: { 'vehicles.$[v].vehicleTypeName': newName } }, { arrayFilters: [{ 'v.vehicleTypeName': oldName, 'v.vehicleTypeId': { $exists: false } }] })
  out['drivers.vehicles'] = n(v1) + n(v2) + n(v3)

  // Rides still looking for a driver only (history keeps its name).
  out['rides.pending'] = n(await Ride.updateMany({ status: 'pending', vehicleType: oldName }, { $set: { vehicleType: newName } }))

  out['incentiveRules'] = n(await IncentiveRule.updateMany({ vehicleTypeName: oldName }, { $set: { vehicleTypeName: newName } }))
  out['parkingSpots'] = n(await ParkingSpot.updateMany({ vehicleTypes: oldName }, { $addToSet: { vehicleTypes: newName } }))
  out['documentTypes'] = n(await DocumentType.updateMany({ vehicleTypes: oldName }, { $addToSet: { vehicleTypes: newName } }))
  out['subscriptionPlans'] = n(await SubscriptionPlan.updateMany({ vehicleTypes: oldName }, { $addToSet: { vehicleTypes: newName } }))
  return out
}
