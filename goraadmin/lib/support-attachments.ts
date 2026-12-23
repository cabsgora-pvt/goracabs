import Upload from '@/models/Upload'
import { PRIVATE_PREFIX } from '@/lib/private-files'
import { uploadPath } from '@/lib/ride-view'

export const MAX_TICKET_ATTACHMENTS = 3
const NAME_RE = /^[0-9]{10,16}-[0-9a-f]{12}\.(png|jpe?g|webp|gif)$/i

/**
 * Screenshots on a new support ticket: at most 3 links to images this same
 * requester uploaded (POST /api/upload — private /api/files/<name> or public
 * /uploads/<name>). Anything else — a stranger's file, a PDF, an outside
 * link — is refused, so a ticket can never point the admin at someone
 * else's private file.
 */
export async function cleanTicketAttachments(raw: any, owner: { type: 'rider' | 'driver'; id: string }): Promise<{ urls: string[] } | { error: string }> {
  if (raw == null) return { urls: [] }
  if (!Array.isArray(raw)) return { error: 'Attachments must be a list' }
  if (raw.length > MAX_TICKET_ATTACHMENTS) return { error: `At most ${MAX_TICKET_ATTACHMENTS} screenshots` }
  const urls: string[] = []
  for (const v of raw) {
    // A full url (https://<host>/api/files/<name>, as the apps build it) is
    // read as its path (lib/ride-view uploadPath); only the path is checked
    // and kept (2026-12-23: only the relative form was accepted).
    const url = uploadPath(String(v ?? '').trim()) || ''
    const name = url.startsWith(PRIVATE_PREFIX) ? url.slice(PRIVATE_PREFIX.length)
      : url.startsWith('/uploads/') ? url.slice('/uploads/'.length) : ''
    if (!NAME_RE.test(name)) return { error: 'Attach screenshots uploaded from the app' }
    const up: any = await Upload.findOne({ name }).select('ownerType ownerId mime').lean()
    if (!up || up.ownerType !== owner.type || String(up.ownerId) !== String(owner.id) || !String(up.mime || '').startsWith('image/')) {
      return { error: 'Attach screenshots uploaded from the app' }
    }
    if (!urls.includes(url)) urls.push(url)
  }
  return { urls }
}
