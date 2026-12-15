import type { NextRequest } from 'next/server'
import Upload from '@/models/Upload'
import { uploadPath, uploadRef } from '@/lib/ride-view'

// Pictures an account points at (rider profile photo, driver profile photo,
// driver payment QR) must be images that account uploaded itself through
// /api/upload — never someone else's file or an outside link that riders'
// and drivers' apps would then load. A value equal to what is already stored
// is always accepted (old accounts have files from before Upload rows existed,
// and apps re-send the stored photo, sometimes as a full URL, on every save).

/** Is `sent` the picture already stored (same string, or the same upload path)? */
export function sameUploadRef(sent: any, stored: any): boolean {
  if (typeof sent !== 'string' || typeof stored !== 'string' || !sent.trim()) return false
  if (sent.trim() === stored.trim()) return true
  const a = uploadPath(sent), b = uploadPath(stored)
  return !!a && a === b
}

/** The value to store when `u` is an image this account uploaded, else null. */
export async function ownImageRef(u: any, req: NextRequest, ownerType: 'rider' | 'driver', ownerId: string): Promise<string | null> {
  const ref = uploadRef(u, req)
  const path = ref ? uploadPath(ref) : null
  // Only a file straight under /uploads/ or /api/files/ (uploads are never in sub-folders).
  const m = path ? /^\/(?:uploads|api\/files)\/([^/]+)$/.exec(path) : null
  if (!ref || !m) return null
  const up: any = await Upload.findOne({ name: m[1], ownerType, ownerId: String(ownerId) }).select('mime').lean()
  return up && /^image\//.test(String(up.mime || '')) ? ref : null
}
