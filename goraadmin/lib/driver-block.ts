import Ride from '@/models/Ride'
import { approvalBlocker } from '@/lib/driver-approval'

// ─────────────────────────────────────────────────────────────────────────────
// Blocking and unblocking a driver (super admin: PUT /api/drivers/{id};
// zone admin: POST /api/zone-admin/drivers/{id} block / unblock) or a rider.
//
//   block    refused while the person is on a live ride (accepted / arrived /
//            ongoing) — the trip and its money would be stranded. The status
//            the driver had is kept in statusBeforeBlock.
//   unblock  puts back that status. Going back to 'approved' re-runs the same
//            approval checks as /approve (registration submitted, required
//            documents present); a driver who no longer passes them goes to
//            'pending' instead, so they can sign in and fix it, and nobody is
//            approved by a block → unblock round trip. Drivers blocked before
//            the status was recorded count as 'approved' (the old behaviour),
//            checked the same way.
// ─────────────────────────────────────────────────────────────────────────────

export const LIVE_RIDE_STATUSES = ['accepted', 'arrived', 'ongoing']
const RESTORABLE = ['pending', 'approved', 'rejected']

/** True when the driver / rider has a ride in progress. */
export async function onLiveRide(kind: 'driver' | 'rider', id: any): Promise<boolean> {
  const q: any = { status: { $in: LIVE_RIDE_STATUSES } }
  q[kind === 'driver' ? 'driverId' : 'riderId'] = id
  return !!(await Ride.exists(q))
}

export function liveRideRefusal(kind: 'driver' | 'rider') {
  return {
    error: `${kind === 'driver' ? 'Driver' : 'Rider'} is on a live ride — block after it ends`,
    code: 'ON_LIVE_RIDE',
  }
}

/** Fields an unblock needs from the driver document. */
export const UNBLOCK_FIELDS = 'status statusBeforeBlock registrationStep documents selectedVehicleTypeName vehicleType driverOnly'

/** Where an unblock puts this (blocked) driver, and why when it is not the old status. */
export async function unblockTarget(d: any): Promise<{ status: string; notice?: string; code?: string }> {
  const before = RESTORABLE.includes(d?.statusBeforeBlock) ? String(d.statusBeforeBlock) : 'approved'
  if (before !== 'approved') return { status: before }
  // approvalBlocker refuses a blocked driver outright: judge the documents and
  // registration as if they were waiting for approval.
  const chk = await approvalBlocker({ ...d, status: 'pending' })
  if (chk.ok) return { status: 'approved' }
  return { status: 'pending', code: chk.code, notice: `Unblocked as pending, not approved: ${chk.error}` }
}
