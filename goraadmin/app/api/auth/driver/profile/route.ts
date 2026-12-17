export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import Driver from '@/models/Driver'
import { requireDriverAuth, refreshAfterOf } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'
import { holdOf, holdMessage } from '@/lib/account-hold'
import { warmVehicleTiers, lowerTiersOf, acceptedLowerTiers } from '@/lib/vehicle-tiers'
import { planRules, warmServiceWalletMins, driverTakes } from '@/lib/driver-gates'
import { DRIVER_PRIVATE_SELECT, publicDriver } from '@/lib/driver-public'

export async function OPTIONS() {
  return corsOptions()
}

export async function GET(req: NextRequest) {
  try {
    const payload = requireDriverAuth(req)
    if (!payload) return withCors({ error: 'Unauthorized' }, 401)

    await connectDB()
    let driver: any = await Driver.findById(payload.id).select(DRIVER_PRIVATE_SELECT).lean()
    if (!driver) return withCors({ error: 'Driver not found' }, 404)
    if (driver.status === 'deleted') return withCors({ error: 'Driver not found', accountDeleted: true, code: 'ACCOUNT_DELETED' }, 401)
    // A revoked session (blocked / logged out everywhere) signs in again.
    if ((payload.tv ?? 0) !== Number(driver.tokenVersion || 0)) return withCors({ error: 'Your session has ended. Please sign in again.', code: 'SESSION_REVOKED' }, 401)
    driver = publicDriver(driver)

    // The profile photo is the face captured at registration, and drivers
    // cannot replace it. One set before this rule (a gallery photo picked
    // after the scan) is put back to the scan here, so riders see the same face.
    if (driver.faceReferencePhotoUrl && driver.profilePicUrl !== driver.faceReferencePhotoUrl) {
      await Driver.updateOne({ _id: driver._id }, { $set: { profilePicUrl: driver.faceReferencePhotoUrl } })
      driver.profilePicUrl = driver.faceReferencePhotoUrl
    }

    const hold = holdOf(driver)
    driver.hold = hold.held ? { kind: hold.kind, reason: hold.reason, message: holdMessage(hold) } : null
    // The lower tiers this driver could also take (Prime SUV → Cab, Prime
    // Sedan); the app shows the "also take …" switch only when there are some.
    await warmVehicleTiers()
    driver.lowerTiers = lowerTiersOf(driver.selectedVehicleTypeName)
    // Batch D13: the ones this driver takes (all of them for a driver who
    // switched lower tiers on before the per-tier choice).
    driver.lowerTiersAccepted = acceptedLowerTiers(driver)
    // The admin's Captain Pass / commission modes and the services' minimum
    // wallets (lib/driver-gates), for the app's notices.
    const planRulesNow = await planRules()
    const minWallet = await warmServiceWalletMins()
    // Ride preferences: every service this driver takes (several, at least one).
    driver.activeServices = driverTakes(driver)
    driver.planRules = planRulesNow
    driver.minWallet = minWallet
    // refreshAfter: when the app should call POST /api/auth/refresh.
    return withCors({ driver, planRules: planRulesNow, minWallet, refreshAfter: refreshAfterOf(payload) })
  } catch (error: any) {
    console.error('[api/auth/driver/profile]', error)
    return withCors({ error: error.message || 'Server error' }, 500)
  }
}
