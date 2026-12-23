export const dynamic = 'force-dynamic'
import { NextRequest } from 'next/server'
import { connectDB } from '@/lib/mongodb'
import SOSContact from '@/models/SOSContact'
import { requireDriverSession } from '@/lib/auth'
import { withCors, corsOptions } from '@/lib/cors'

export async function OPTIONS() { return corsOptions() }

// DELETE → remove one of the driver's OWN contacts.
// Scoped by ownerId so a driver cannot delete another driver's contact, and
// admin/control-room numbers cannot be removed from the app at all.
export async function DELETE(req: NextRequest, { params }: { params: { id: string } }) {
  try {
    // A live session (B5): 401 SESSION_REVOKED for a logged-out token.
    const s = await requireDriverSession(req)
    if (!s.ok) return withCors({ error: s.error, code: s.code }, s.status)
    const driverId = s.id

    await connectDB()
    const res = await SOSContact.findOneAndUpdate(
      { _id: params.id, addedBy: 'driver', ownerId: driverId },
      { $set: { isActive: false } },
      { returnDocument: 'after' },
    ).lean()

    if (!res) return withCors({ error: 'Contact not found' }, 404)
    return withCors({ success: true })
  } catch (e: any) {
    console.error('[api/auth/driver/sos-contacts/[id]]', e)
    return withCors({ error: e.message || 'Server error' }, 500)
  }
}
