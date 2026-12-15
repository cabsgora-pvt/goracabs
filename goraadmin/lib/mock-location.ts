// ─────────────────────────────────────────────────────────────────────────────
// Fake GPS (fix round s2, C7).
//
// The driver app sends `mocked: true` with a fix the phone marked as coming
// from a mock-location app. Every such fix is counted on the driver
// (mockLocationAt, mockLocationCount — shown on the admin driver page); while
// settings.drivers.blockMockLocation is on (default) the request is refused
// with 403 { code: 'MOCK_LOCATION' } and the fix is not stored. A request
// without `mocked` (old apps) is never refused here.
// ─────────────────────────────────────────────────────────────────────────────
import Driver from '@/models/Driver'
import { safetySettings } from './safety-settings'

export const MOCK_LOCATION = 'MOCK_LOCATION'
export const MOCK_LOCATION_ERROR = 'Fake GPS detected. Turn off any mock location app and try again.'

/**
 * Null when the request may go on; otherwise the 403 body to return.
 * `body` is the parsed request body (anything else is treated as no flag).
 */
export async function mockLocationRefusal(driverId: any, body: any): Promise<{ error: string; code: string } | null> {
  if (!body || typeof body !== 'object' || body.mocked !== true) return null
  try {
    if (driverId) {
      await Driver.updateOne({ _id: driverId }, { $set: { mockLocationAt: new Date() }, $inc: { mockLocationCount: 1 } })
    }
  } catch { /* counting is best effort */ }
  if (!(await safetySettings()).drivers.blockMockLocation) return null
  return { error: MOCK_LOCATION_ERROR, code: MOCK_LOCATION }
}
