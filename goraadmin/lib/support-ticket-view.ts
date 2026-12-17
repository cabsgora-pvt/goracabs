// Rider-facing support ticket shape (app/api/user/support/tickets/**).
export const TICKET_LIMITS = { SUBJECT: 140, MESSAGE: 2000, PER_10_MIN: 5 }
export const TICKET_CATEGORIES = new Set(['ride', 'payment', 'driver', 'app', 'safety', 'account', 'general'])

export function ticketView(t: any) {
  return {
    id: String(t._id),
    subject: t.subject || '',
    category: t.category || 'general',
    status: t.status || 'open',
    rideId: t.rideId ? String(t.rideId) : null,
    createdAt: t.createdAt,
    updatedAt: t.updatedAt,
    messages: (t.messages || []).map((m: any) => ({ sender: m.sender, message: m.message, sentAt: m.sentAt })),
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
