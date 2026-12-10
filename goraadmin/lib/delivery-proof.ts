import path from 'path'
import { mkdir, rename, copyFile, unlink, access } from 'fs/promises'
import { connectDB } from '@/lib/mongodb'
import Upload from '@/models/Upload'
import { FILE_NAME_RE, PRIVATE_DIR, PRIVATE_PREFIX, PUBLIC_DIR } from '@/lib/private-files'

// Delivery proof photos (and the receiver's signature) show a stranger's door,
// face or handwriting, so they are kept PRIVATE whatever the driver app did:
// the apps upload them as public files (/uploads/<name>, readable by anyone
// with the link). When the driver marks the parcel delivered / failed, the
// server moves that file into private storage and stores /api/files/<name>,
// which only admins, the ride's rider and driver (and the driver's zone
// admin) can open (app/api/files/[name]).
//
// Only a file THIS driver uploaded is moved; anything else (already private,
// someone else's, not one of ours) is returned unchanged.
export async function privatizeDriverUpload(ref: string, driverId: string): Promise<string> {
  const m = String(ref || '').trim().match(/^(?:https?:\/\/[^/]+)?\/uploads\/([^/?#]+)$/)
  if (!m || !FILE_NAME_RE.test(m[1])) return ref
  const name = m[1]
  await connectDB()
  const up: any = await Upload.findOne({ name, ownerType: 'driver', ownerId: String(driverId) }).lean()
  if (!up) return ref
  const privPath = path.join(PRIVATE_DIR(), name)
  if (up.private) {
    // Moved by an earlier attempt whose ride update did not go through.
    try { await access(privPath); return PRIVATE_PREFIX + name } catch { return ref }
  }
  const pubPath = path.join(PUBLIC_DIR(), name)
  try {
    await mkdir(PRIVATE_DIR(), { recursive: true })
    try {
      await rename(pubPath, privPath)
    } catch (e: any) {
      // data/ may be on another disk (a symlink in production): copy + delete.
      if (e?.code !== 'EXDEV') throw e
      await copyFile(pubPath, privPath)
      await unlink(pubPath).catch(() => {})
    }
  } catch (e) {
    console.error('[delivery-proof] could not move', name, e)
    return ref   // keep the delivery going with the public link
  }
  await Upload.updateOne({ _id: up._id }, { $set: { private: true, purpose: up.purpose || 'delivery_proof' } })
  return PRIVATE_PREFIX + name
}
