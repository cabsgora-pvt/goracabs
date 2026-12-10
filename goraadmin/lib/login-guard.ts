import { NextRequest } from 'next/server'
import { clientIp } from '@/lib/rate-limit'

// Shared by the admin and zone-admin sign-ins.
//
// A bcrypt hash (cost 10, like every real password here) of a random string
// nobody knows. An unknown email is compared against it, so a wrong email
// takes as long as a wrong password and the timing does not reveal which
// addresses have an account. It can never match a typed password.
export const DUMMY_PASSWORD_HASH = '$2b$10$f79hsNjFEPqfk02i4Nx.v.iVhINg0ciSLmCQsIvdJvZ.j6CRIJdtC'

/** Lockout counter for wrong passwords: per email AND caller IP, so someone
 *  guessing from elsewhere cannot lock the real owner out of their account
 *  (each IP is also held to the per-minute limit). */
export function loginFailKey(prefix: string, email: string, req: NextRequest): string {
  return `${prefix}:${email}:${clientIp(req)}`
}
