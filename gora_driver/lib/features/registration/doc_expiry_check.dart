import '../../core/widgets/date_field.dart' show parseDate;
import '../../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 21 (review 2026-12-22): registration took documents that had already
// expired (an insurance whose expiry date was today or in the past). The
// captain was approved and then blocked at once (C8, DOCS_EXPIRED). Now the
// form refuses such a date before anything is sent, and the server's own
// refusal (400 {code: 'DOC_EXPIRED_DATE', docs: [{type, name, expiryDate}]},
// goraadmin register/documents) is told in the captain's language.
// Document types without an expiry are not affected.
// ─────────────────────────────────────────────────────────────────────────────

/// The server's refusal code for an expiry date that is today or past.
const docExpiredDateCode = 'DOC_EXPIRED_DATE';

/// On the document form (English; `.tr`).
const expiryTooEarlyText = 'The expiry date must be after today. If this document has expired, upload the renewed one.';

/// Today in India — the day the server checks against (IST, lib/doc-expiry).
DateTime istToday([DateTime? now]) {
  final t = (now ?? DateTime.now()).toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateTime(t.year, t.month, t.day);
}

/// The first expiry date taken: tomorrow (IST).
DateTime firstValidExpiry([DateTime? now]) {
  final t = istToday(now);
  return DateTime(t.year, t.month, t.day + 1);
}

/// Bug 9: how far ahead an expiry date may be — the server's
/// MAX_EXPIRY_YEARS (goraadmin lib/doc-renewal checkRenewalBody: after
/// today, at most today + 30 years, same month and day, IST). The picker
/// stopped at 15 years, so a licence valid for 20 could not be entered at
/// its real expiry date.
const maxExpiryYears = 30;

/// The last expiry date taken: today (IST) plus [maxExpiryYears]. From 29
/// February, the 28th: the server compares 'yyyy-MM-dd', so the 1 March a
/// plain DateTime rolls over to would be refused.
DateTime lastValidExpiry([DateTime? now]) {
  final t = istToday(now);
  final y = t.year + maxExpiryYears;
  final d = DateTime(y, t.month, t.day);
  return d.month == t.month ? d : DateTime(y, t.month + 1, 0);
}

/// True when [day] is today or earlier (IST): such a document is refused.
bool expiryTooEarly(DateTime? day, {DateTime? now}) =>
    day != null && !DateTime(day.year, day.month, day.day).isAfter(istToday(now));

/// [expiry] as stored on the form (dd-MM-yyyy, or ISO) is today or earlier.
/// Empty or unreadable: false (the "missing" check says so).
bool storedExpiryTooEarly(String expiry, {DateTime? now}) => expiryTooEarly(parseDate(expiry), now: now);

/// The line for one or more documents whose expiry date has passed, by name.
String expiredDocsText(List<String> names) {
  final n = [for (final s in names) if (s.trim().isNotEmpty) s.trim().tr];
  if (n.length == 1) {
    return '{name}: the expiry date is today or already past. Upload the renewed document with its new expiry date.'
        .trf({'name': n.first});
  }
  if (n.isEmpty) return expiryTooEarlyText.tr;
  return 'These documents have already expired: {names}. Upload the renewed documents with their new expiry dates.'
      .trf({'names': n.join(', ')});
}

/// Whether [res] is the server refusing an expired date.
bool isDocExpiredDateRefusal(Map<String, dynamic>? res) => (res?['code'] ?? '').toString() == docExpiredDateCode;

/// The document types in a DOC_EXPIRED_DATE refusal (docs[].type, else missing[]).
List<String> docExpiredDateTypes(Map<String, dynamic> res) {
  final out = <String>[];
  final docs = res['docs'];
  if (docs is List) {
    for (final d in docs) {
      final t = d is Map ? (d['type'] ?? '').toString().trim() : '';
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }
  }
  final missing = res['missing'];
  if (out.isEmpty && missing is List) {
    for (final m in missing) {
      final t = (m ?? '').toString().trim();
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }
  }
  return out;
}

/// The captain's line for a DOC_EXPIRED_DATE refusal: the documents by name
/// ([nameOf] turns a type into the form's name when the reply has none).
String docExpiredDateText(Map<String, dynamic> res, {String Function(String type)? nameOf}) {
  final names = <String>[];
  final docs = res['docs'];
  if (docs is List) {
    for (final d in docs) {
      if (d is! Map) continue;
      final name = (d['name'] ?? '').toString().trim();
      final type = (d['type'] ?? '').toString().trim();
      final shown = name.isNotEmpty ? name : (nameOf != null && type.isNotEmpty ? nameOf(type) : type);
      if (shown.isNotEmpty && !names.contains(shown)) names.add(shown);
    }
  }
  if (names.isEmpty) {
    for (final t in docExpiredDateTypes(res)) {
      final shown = nameOf != null ? nameOf(t) : t;
      if (shown.isNotEmpty && !names.contains(shown)) names.add(shown);
    }
  }
  return expiredDocsText(names);
}
