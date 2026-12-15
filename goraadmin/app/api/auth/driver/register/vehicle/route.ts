export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import VehicleType from '@/models/VehicleType'
import { requireDriverAuth } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import mongoose from 'mongoose'
import { registrationLocked, LOCKED_CODE } from '@/lib/driver-registration'
import { eligibilityProblems } from '@/lib/vehicle-tiers'
import { findPlateOwner, normalisePlate, notifyClaimAttempt, syncActiveFromFlat } from '@/lib/driver-vehicles'

export async function OPTIONS() {
  return corsOptions()
}

export async function POST(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    const body = await req.json().catch(() => ({}))
    const { selectedVehicleTypeId, vehicleRegistrationNumber, vehicleModel, vehicleYear } = body || {}

    // { driverOnly: true } — a "Hire a Driver" account: no vehicle of their
    // own (they drive the rider's car), hire_driver rides only, no vehicle
    // documents (lib/doc-types isVehicleDoc).
    if (body?.driverOnly === true) {
      await connectDB()
      const cur: any = await Driver.findById(payload.id).select('status registrationStep driverOnly').lean()
      if (!cur) return withCors({ error: 'Driver not found' }, 404)
      if (registrationLocked(cur)) {
        if (cur.driverOnly) return withCors({ success: true, driver: cur, unchanged: true })
        return withCors({ error: 'Your registration is already submitted. Contact support to change your vehicle.', code: LOCKED_CODE }, 409)
      }
      const driver = await Driver.findByIdAndUpdate(payload.id, {
        $set: { driverOnly: true, acceptsHireDriver: true, activeService: 'hire_driver', registrationStep: 'documents', vehicles: [] },
        $unset: {
          selectedVehicleTypeId: 1, selectedVehicleTypeName: 1, vehicleRegistrationNumber: 1, vehicleNumber: 1,
          vehicleType: 1, vehicleModel: 1, vehicleYear: 1, activeVehicleId: 1,
        },
      }, { returnDocument: 'after' }).select('-faceSignature -walletRechargeRefs').lean()
      return withCors({ success: true, driver })
    }

    if (!selectedVehicleTypeId || !vehicleRegistrationNumber) {
      return withCors({ error: 'Vehicle type and registration number are required' }, 400)
    }
    const plate = String(vehicleRegistrationNumber).trim().toUpperCase().slice(0, 20)
    if (!/^[A-Z0-9 -]{4,20}$/.test(plate)) return withCors({ error: 'Enter a valid registration number' }, 400)

    await connectDB()
    // The vehicle type, and its NAME (which decides the rides the driver is
    // offered), come from the VehicleType document — never from the app.
    const vt: any = mongoose.isValidObjectId(String(selectedVehicleTypeId))
      ? await VehicleType.findById(selectedVehicleTypeId).select('name services category rank requirements isActive').lean()
      : null
    if (!vt?.name) return withCors({ error: 'Choose a valid vehicle type' }, 400)

    const current: any = await Driver.findById(payload.id).select('status registrationStep selectedVehicleTypeId selectedVehicleTypeName vehicleRegistrationNumber vehicleModel vehicleYear rating driverOnly').lean()
    if (!current) return withCors({ error: 'Driver not found' }, 404)

    // Locked once under review / approved (lib/driver-registration.ts).
    if (registrationLocked(current)) {
      const same = String(current.selectedVehicleTypeId || '') === String(vt._id)
        && String(current.vehicleRegistrationNumber || '').trim().toUpperCase() === plate
      if (!same) {
        return withCors({ error: 'Your registration is already submitted. Contact support to change your vehicle.', code: LOCKED_CODE }, 409)
      }
      return withCors({ success: true, driver: current, unchanged: true })
    }

    // The tier's rules (model year, allowed models, driver rating) — set by the
    // admin per vehicle type. A Prime SUV needs a vehicle that qualifies.
    const year = vehicleYear === undefined || vehicleYear === null || vehicleYear === '' ? undefined : Number(vehicleYear)
    const thisYear = new Date().getFullYear()
    if (year !== undefined && (!Number.isInteger(year) || year < 1990 || year > thisYear + 1)) {
      return withCors({ error: `Enter a model year between 1990 and ${thisYear + 1}`, code: 'BAD_YEAR' }, 400)
    }
    const model = typeof vehicleModel === 'string' && vehicleModel.trim() ? vehicleModel : current.vehicleModel
    const problems = eligibilityProblems(vt, { vehicleModel: model, vehicleYear: year ?? current.vehicleYear, rating: current.rating })
    if (problems.length) {
      return withCors({ error: problems[0], code: 'VEHICLE_NOT_ELIGIBLE', problems }, 400)
    }

    // One registration number, one account (lib/driver-vehicles): a plate on
    // another live account is refused, and that account's driver is told.
    const plateKey = normalisePlate(plate)
    const owner: any = await findPlateOwner(plateKey, current._id)
    if (owner) {
      await notifyClaimAttempt(owner._id, plateKey)
      return withCors({
        error: 'This vehicle is already registered on another account. We have told that account. Once it is removed there, you can add it here.',
        code: 'VEHICLE_ON_OTHER_ACCOUNT',
      }, 409)
    }

    // A delivery-only vehicle (Mini Truck) never gets taxi rides, and parcel
    // requests are opt-in — without this it would receive nothing at all.
    const services: string[] = vt?.services || []
    const deliveryOnly = services.includes('delivery') && !services.includes('taxi')

    const driver = await Driver.findByIdAndUpdate(
      payload.id,
      {
        ...(deliveryOnly ? { acceptsDelivery: true } : {}),
        // Chose a vehicle after "no vehicle": a normal account again.
        ...(current.driverOnly ? { driverOnly: false, acceptsHireDriver: false, $unset: { activeService: 1 } } : {}),
        selectedVehicleTypeId: String(vt._id),
        selectedVehicleTypeName: vt.name,
        vehicleRegistrationNumber: plate,
        vehicleModel: typeof vehicleModel === 'string' ? vehicleModel.trim().slice(0, 60) : undefined,
        ...(year !== undefined ? { vehicleYear: year } : {}),
        vehicleNumber: plate,
        vehicleType: vt.name,
        registrationStep: 'documents',
      },
      { returnDocument: 'after' }
    ).select('-faceSignature -walletRechargeRefs').lean()

    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    // Re-done after a rejection: the active vehicle of the list follows.
    await syncActiveFromFlat(driver)
    return withCors({ success: true, driver })
  } catch (error: any) {
    console.error('[api/auth/driver/register/vehicle]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
