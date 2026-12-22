// Rider-facing support ticket shape (app/api/user/support/tickets/**).
export const TICKET_LIMITS = { SUBJECT: 140, MESSAGE: 2000, PER_10_MIN: 5 }
export const TICKET_CATEGORIES = new Set(['ride', 'payment', 'driver', 'app', 'safety', 'account', 'general'])

// R3 (red fix 2026-12-22): riders and drivers see only tickets they opened
// themselves (plus a rider's lost-item report) — never a ticket the system
// opened for staff (lib/dispatch openReviewTicket: RideCheck, chat reports,
// refund problems…), which names the rider in userId so the admin can link to
// them. New staff tickets carry staffOnly: true; older ones are recognised by
// their category. The admin's support pages list them as before.
export const STAFF_TICKET_CATEGORIES = ['ride_review']
/** Added to every rider / driver ticket query (list, detail, reply). */
export const NOT_STAFF_TICKET = { staffOnly: { $ne: true }, category: { $nin: STAFF_TICKET_CATEGORIES } }

export function isStaffTicket(t: any): boolean {
  return t?.staffOnly === true || STAFF_TICKET_CATEGORIES.includes(String(t?.category || ''))
}

/** The messages a rider / driver may read: never the system's own notes. */
export function visibleMessages(messages: any): any[] {
  return (Array.isArray(messages) ? messages : []).filter((m: any) => m && m.sender !== 'system')
}

/** The driver app's ticket shape (the stored ticket as before), without system notes. */
export function driverTicketView(t: any) {
  const { staffOnly, ...rest } = t || {}
  void staffOnly
  return { ...rest, messages: visibleMessages(rest.messages) }
}

export function ticketView(t: any) {
  return {
    id: String(t._id),
    subject: t.subject || '',
    category: t.category || 'general',
    status: t.status || 'open',
    rideId: t.rideId ? String(t.rideId) : null,
    createdAt: t.createdAt,
    updatedAt: t.updatedAt,
    messages: visibleMessages(t.messages).map((m: any) => ({ sender: m.sender, message: m.message, sentAt: m.sentAt })),
    attachments: Array.isArray(t.attachments) ? t.attachments.map(String) : [],
    // A lost-item report (lib/lost-item): what the captain answered so far.
    ...(t.category === 'lost_item' && t.lostItem ? {
      lostItem: {
        status: t.lostItem.answer === 'found' || t.lostItem.answer === 'not_found' ? t.lostItem.answer : 'reported',
        note: String(t.lostItem.note || ''),
        answeredAt: t.lostItem.answeredAt || null,
      },
    } : {}),
  }
}
