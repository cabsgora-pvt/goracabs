import { NextRequest, NextResponse } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import Ride from '@/models/Ride'
import DriverSubscription from '@/models/DriverSubscription'
import Withdrawal from '@/models/Withdrawal'
import { guardAdmin } from '@/lib/admin-guard'
import { softDeleteAccount } from '@/lib/account-delete'
import { pick, DRIVER_EDITABLE, validateAccountEdit } from '@/lib/admin-account'
import { requireAdmin, bumpTokenVersion } from '@/lib/auth'
import { requireAdminPassword } from '@/lib/admin-password'
import { auditAdmin } from '@/lib/admin-audit'
import { approvalBlocker } from '@/lib/driver-approval'
import { onLiveRide, liveRideRefusal, unblockTarget } from '@/lib/driver-block'
import Zone from '@/models/Zone'
import mongoose from 'mongoose'
import { loadVehicleTypeLookup, vehicleCheckOf } from '@/lib/vehicle-check'
import { warmVehicleTiers, lowerTiersOf, cleanLowerTiers } from '@/lib/vehicle-tiers'
import RidePreference from '@/models/RidePreference'
import FleetOwner from '@/models/FleetOwner'
import { ensureVehicles, vehiclesView, syncActiveFromFlat } from '@/lib/driver-vehicles'
import { driverTakes } from '@/lib/driver-gates'

export async function GET(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const driver = await Driver.findById(params.id).lean()
    if (!driver) return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    const recentRides = await Ride.find({ driverId: params.id }).sort({ createdAt: -1 }).limit(10).lean()
    const subscriptions = await DriverSubscription.find({ driverId: params.id }).sort({ createdAt: -1 }).limit(10).lean()
    const withdrawals = await Withdrawal.find({ driverId: params.id }).sort({ createdAt: -1 }).limit(10).lean()
    // Does the vehicle meet its type's rules (model year, models, rating)? Advisory.
    const vehicleCheck = vehicleCheckOf(await loadVehicleTypeLookup(), driver)
    // The driver's vehicles (My vehicles) with their documents and review
    // (lib/vehicle-review); an older single vehicle is moved into the list here.
    const { vehicles } = await vehiclesView(await ensureVehicles(driver), { admin: true })
    // Fix s2 (C5): rides this driver dropped before the trip that went back to
    // dispatch (they no longer show in this driver's ride list).
    const reassignedCancels = await Ride.countDocuments({ driverCancels: { $elemMatch: { driverId: String(params.id), by: 'driver' } } }).catch(() => 0)
    return NextResponse.json({ driver: { ...(driver as any), reassignedCancels }, recentRides, subscriptions, withdrawals, vehicleCheck, vehicles })
  } catch (error: any) {
    console.error('[api/drivers/[id]]', error)
    return NextResponse.json({ error: error.message }, { status: 500 })
  }
}

export async function PUT(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    await connectDB()
    const raw = await req.json()
    const body = pick(raw, DRIVER_EDITABLE)
    if (body.status && !['pending', 'approved', 'blocked', 'rejected'].includes(body.status)) return NextResponse.json({ error: 'Invalid status' }, { status: 400 })
    const bad = validateAccountEdit(body)
    if (bad) return NextResponse.json({ error: bad }, { status: 400 })
    // Vehicle model year (tier rules): a whole year 1990..next year; empty clears it.
    if ('vehicleYear' in body) {
      const v = body.vehicleYear
      if (v === null || v === '') body.vehicleYear = null
      else {
        const maxYear = new Date().getFullYear() + 1
        const y = typeof v === 'number' ? v : typeof v === 'string' && /^\d{4}$/.test(v.trim()) ? Number(v) : NaN
        if (!Number.isInteger(y) || y < 1990 || y > maxYear) return NextResponse.json({ error: `Model year must be between 1990 and ${maxYear}` }, { status: 400 })
        body.vehicleYear = y
      }
    }
    // Fleet owner the driver drives for ('' / null = none). The owner's
    // commission is taken from this driver's rides (lib/fleet) → password.
    if ('fleetOwnerId' in body) {
      const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
      const f = body.fleetOwnerId
      if (f === null || f === '') body.fleetOwnerId = null
      else if (!mongoose.isValidObjectId(String(f)) || !(await FleetOwner.exists({ _id: String(f) }))) {
        return NextResponse.json({ error: 'Unknown fleet owner' }, { status: 400 })
      }
    }
    if ('acceptLowerTiers' in body && typeof body.acceptLowerTiers !== 'boolean') {
      return NextResponse.json({ error: 'acceptLowerTiers must be true or false' }, { status: 400 })
    }
    // Bank details are where payouts go: changing them needs the password.
    const bankKeys = Object.keys(body).filter(k => k.startsWith('bankDetails.'))
    if (bankKeys.length) { const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd }
    const prev: any = mongoose.isValidObjectId(params.id)
      ? await Driver.findById(params.id).select('status statusBeforeBlock registrationStep documents selectedVehicleTypeName vehicleType name acceptLowerTiers lowerTiersAccepted ridePreferences driverOnly').lean() : null
    if (!prev) return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    // A deleted account stays deleted: no status (e.g. 'approved') or other edit.
    if (prev.status === 'deleted') return NextResponse.json({ error: 'This driver account was deleted', code: 'DRIVER_DELETED' }, { status: 409 })
    // "Also takes lower-tier rides" only exists for a type that has lower tiers
    // in its category (Prime SUV → Cab, Prime Sedan); same rule as the driver app.
    if (body.acceptLowerTiers === true) {
      const typeName = typeof body.selectedVehicleTypeName === 'string' ? body.selectedVehicleTypeName : prev.selectedVehicleTypeName
      await warmVehicleTiers(true)   // fresh list: an admin action, not the dispatch hot path
      if (!lowerTiersOf(typeName).length) {
        return NextResponse.json({ error: `${typeName || 'This vehicle type'} has no lower tiers to take`, code: 'NO_LOWER_TIERS' }, { status: 400 })
      }
    }
    // Batch D13/D14: which lower tiers (names) the driver takes — the admin's
    // per-tier choice; none left = lower-tier rides off.
    if ('lowerTiersAccepted' in body) {
      if (!Array.isArray(body.lowerTiersAccepted)) return NextResponse.json({ error: 'lowerTiersAccepted must be a list of vehicle types' }, { status: 400 })
      const typeName = typeof body.selectedVehicleTypeName === 'string' ? body.selectedVehicleTypeName : prev.selectedVehicleTypeName
      await warmVehicleTiers(true)
      body.lowerTiersAccepted = cleanLowerTiers(typeName, body.lowerTiersAccepted) || []
      body.acceptLowerTiers = body.lowerTiersAccepted.length > 0
    }
    // Ride preferences the driver offers (pet friendly …): known keys only.
    if ('ridePreferences' in body) {
      if (!Array.isArray(body.ridePreferences)) return NextResponse.json({ error: 'ridePreferences must be a list' }, { status: 400 })
      const keys = body.ridePreferences.map((k: any) => String(k)).slice(0, 20)
      const ok: any[] = keys.length ? await RidePreference.find({ key: { $in: keys } }).select('key').lean() : []
      body.ridePreferences = keys.filter((k: string) => ok.some(r => r.key === k))
    }
    // { unblock: true } puts back the status the driver had before the block
    // (lib/driver-block): approved only if they still pass the approval checks.
    let unblockNotice = ''
    const unblocking = raw?.unblock === true
    if (unblocking) {
      if (prev.status !== 'blocked') return NextResponse.json({ error: 'Driver is not blocked', code: 'NOT_BLOCKED' }, { status: 400 })
      const t = await unblockTarget(prev)
      body.status = t.status
      unblockNotice = t.notice || ''
    }
    // Blocking: never during a live ride; the current status is kept for the unblock.
    if (body.status === 'blocked' && prev.status !== 'blocked') {
      if (await onLiveRide('driver', prev._id)) return NextResponse.json(liveRideRefusal('driver'), { status: 409 })
      body.statusBeforeBlock = prev.status
      body.isOnline = false
    }
    // Approving goes through the same checks as /approve — from pending /
    // rejected, and from blocked too (a plain "approved" is not an unblock:
    // that is { unblock: true } above, which restores the old status).
    if (body.status === 'approved' && prev.status !== 'approved' && !unblocking) {
      // judged on the state this edit leaves (it may also set the step / vehicle)
      const chk = await approvalBlocker({ ...prev, ...(prev.status === 'blocked' ? { status: 'pending' } : {}), ...pick(body, ['registrationStep', 'selectedVehicleTypeName', 'vehicleType']) })
      if (!chk.ok) return NextResponse.json({ error: chk.error, code: chk.code, missing: chk.missing }, { status: chk.status })
    }
    const leavingBlock = prev.status === 'blocked' && !!body.status && body.status !== 'blocked'
    // Gender cleared in the form: remove it rather than store an empty value.
    const unsetGender = 'gender' in body && body.gender === undefined
    if (unsetGender) delete body.gender
    if (typeof body.phone === 'string') {
      body.phone = body.phone.replace(/\D/g, '').slice(-10)
      if (body.phone.length !== 10) return NextResponse.json({ error: 'Phone must be 10 digits' }, { status: 400 })
      if (await Driver.exists({ phone: body.phone, _id: { $ne: params.id } })) return NextResponse.json({ error: 'Another driver already uses this phone' }, { status: 409 })
    }
    if (typeof body.vehicleNumber === 'string') body.vehicleRegistrationNumber = body.vehicleNumber
    // A photo the admin sets sticks: the driver's photo is otherwise put back
    // to their face-scan photo (see auth/driver/profile). The face embedding
    // used for verification is not touched.
    if (typeof body.profilePicUrl === 'string' && body.profilePicUrl) {
      const cur: any = await Driver.findById(params.id).select('faceReferencePhotoUrl').lean()
      if (cur?.faceReferencePhotoUrl) body.faceReferencePhotoUrl = body.profilePicUrl
    }
    if (typeof body.selectedVehicleTypeName === 'string') body.vehicleType = body.selectedVehicleTypeName
    const update: any = { $set: body }
    if (unsetGender || leavingBlock) update.$unset = { ...(unsetGender ? { gender: 1 } : {}), ...(leavingBlock ? { statusBeforeBlock: 1 } : {}) }
    // Zone moved by the admin (manual): logged in the driver's zone history.
    if (typeof raw?.zoneId === 'string' && raw.zoneId) {
      if (!mongoose.isValidObjectId(raw.zoneId)) return NextResponse.json({ error: 'Invalid zone' }, { status: 400 })
      const [z, cur]: any[] = await Promise.all([
        Zone.findById(raw.zoneId).select('name').lean(),
        Driver.findById(params.id).select('zoneId zoneName').lean(),
      ])
      if (!z) return NextResponse.json({ error: 'Zone not found' }, { status: 404 })
      if (cur && String(cur.zoneId || '') !== String(z._id)) {
        body.zoneId = String(z._id); body.zoneName = z.name
        const admin: any = (await requireAdmin(req))
        update.$push = { zoneHistory: { from: cur.zoneId || '', fromName: cur.zoneName || '', to: String(z._id), toName: z.name, by: `admin:${admin?.email || 'admin'}`, at: new Date() } }
      }
    }
    const driver = await Driver.findOneAndUpdate({ _id: params.id, status: { $ne: 'deleted' } }, update, { returnDocument: 'after', runValidators: true }).select('-faceSignature').lean()
    if (!driver) return NextResponse.json({ error: 'Driver not found' }, { status: 404 })
    // Vehicle fields edited here: the active vehicle in the driver's list follows.
    if (['selectedVehicleTypeName', 'vehicleModel', 'vehicleYear', 'vehicleNumber', 'selectedVehicleTypeId'].some(k => k in body)) {
      await syncActiveFromFlat(driver)
    }
    // The admin barred every service the driver had on (their one active
    // service, or all they picked with Taxi off): back to the default — Taxi
    // plus the opted-in ones the admin allows — so they are never left with none.
    const ALLOW: Record<string, string> = { taxi: 'allowTaxi', rental: 'allowRental', outstation: 'allowOutstation', hire_driver: 'allowHireDriver', delivery: 'allowDelivery' }
    const d: any = driver
    if (Object.values(ALLOW).some(k => k in body) && !d.driverOnly
        && (d.activeService || d.acceptsTaxi === false)
        && driverTakes(d).every(s => d[ALLOW[s]] === false)) {
      await Driver.updateOne({ _id: params.id }, { $unset: { activeService: 1, acceptsTaxi: 1 } })
      delete d.activeService; delete d.acceptsTaxi
    }
    // Blocking ends the driver's open sessions (tokenVersion).
    if (body.status === 'blocked' && prev.status !== 'blocked') await bumpTokenVersion('driver', params.id)
    // Lower-tier rides switched on/off changes which rides the driver is offered.
    const tiersChanged = ('acceptLowerTiers' in body && body.acceptLowerTiers !== (prev.acceptLowerTiers === true))
      || ('lowerTiersAccepted' in body && JSON.stringify(body.lowerTiersAccepted) !== JSON.stringify(prev.lowerTiersAccepted ?? null))
    const prefsChanged = 'ridePreferences' in body && JSON.stringify(body.ridePreferences) !== JSON.stringify(prev.ridePreferences || [])
    if (bankKeys.length || (body.status && body.status !== prev.status) || tiersChanged || prefsChanged) {
      await auditAdmin(req, (await requireAdmin(req)), bankKeys.length ? 'driver.bank.update' : body.status && body.status !== prev.status ? 'driver.status' : tiersChanged ? 'driver.lower_tiers' : 'driver.preferences', {
        target: `driver:${params.id}`,
        summary: [
          body.status && body.status !== prev.status ? `status ${prev.status} -> ${body.status}` : '',
          bankKeys.length ? `bank fields: ${bankKeys.map(k => k.slice(12)).join(', ')}` : '',
          tiersChanged ? `lower-tier rides ${body.acceptLowerTiers ? `on${Array.isArray(body.lowerTiersAccepted) ? ` (${body.lowerTiersAccepted.join(', ')})` : ''}` : 'off'}` : '',
          prefsChanged ? `ride preferences: ${(body.ridePreferences || []).join(', ') || 'none'}` : '',
          unblockNotice,
        ].filter(Boolean).join('; '),
      })
    }
    return NextResponse.json(unblockNotice ? { ...driver, unblockNotice } : driver)
  } catch (error: any) {
    return NextResponse.json({ error: error.message }, { status: 400 })
  }
}

export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    const denied = await guardAdmin(req); if (denied) return denied
    const noPwd = await requireAdminPassword(req); if (noPwd) return noPwd
    if (!mongoose.isValidObjectId(params.id)) return NextResponse.json({ error: 'Not found' }, { status: 404 })
    await connectDB()
    // Soft delete only (lib/account-delete): history stays, PII is blanked,
    // refused during a live ride or with money in the wallet.
    const del = await softDeleteAccount('driver', params.id, { requireZeroBalance: true })
    if (!del.ok) return NextResponse.json({ error: del.error }, { status: del.status })
    await auditAdmin(req, (await requireAdmin(req)), 'driver.delete', { target: `driver:${params.id}`, summary: 'Soft-deleted driver account' })
    return NextResponse.json({ success: true, softDeleted: true })
  } catch (err) {
    console.error('[api/drivers/[id]]', err)
    return NextResponse.json({ error: 'Delete failed' }, { status: 500 })
  }
}
