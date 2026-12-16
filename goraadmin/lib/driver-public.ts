// What a driver's own app may see of their account. The face template
// (faceSignature) and the internal claim keys never leave the server; the
// session counter (tokenVersion) is the server's business too.
// Used by GET /api/auth/driver/profile and POST /api/auth/driver/verify-otp.
export const DRIVER_PRIVATE_SELECT = '-faceSignature -walletRechargeRefs -settleRefs'

const PRIVATE_FIELDS = ['faceSignature', 'walletRechargeRefs', 'settleRefs', 'tokenVersion', 'googleSub'] as const

/** A copy of a (lean) driver doc without the private fields. */
export function publicDriver<T extends Record<string, any>>(driver: T): T {
  const out: any = { ...driver }
  for (const k of PRIVATE_FIELDS) delete out[k]
  return out
}
