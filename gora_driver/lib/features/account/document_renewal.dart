import '../../core/widgets/date_field.dart' show fmtDate, parseDate;
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart' show sessionEndReason;
import '../../utils/server_text.dart';
import '../registration/document_detail_page.dart' show DocSpec;

// ─────────────────────────────────────────────────────────────────────────────
// R2: renewing an expired / expiring document.
//
// An approved captain whose Driving Licence, insurance … (a document type with
// an expiry) has expired is refused GO (409 DOCS_EXPIRED) — and had no way to
// send the renewed copy: Account → Documents only showed what was uploaded at
// registration. Now GET /auth/driver/documents/renewals lists the documents
// that expired or expire within 30 days; the captain sends a new photo and
// the new expiry date (POST, the registration KYC upload), and Gora checks it
// before it counts (goraadmin lib/doc-renewal.ts). The expired document stays
// as it is — and going online stays blocked — until Gora approves.
// ─────────────────────────────────────────────────────────────────────────────

/// A renewal the captain sent, as the server holds it.
class DocRenewal {
  /// 'pending' (Gora is checking it) or 'rejected' (send another).
  final String status;
  final DateTime? expiryDate;
  final DateTime? uploadedAt;
  /// Why Gora did not accept it ('' when pending, or none given).
  final String reason;
  const DocRenewal({required this.status, this.expiryDate, this.uploadedAt, this.reason = ''});

  static DocRenewal? fromJson(dynamic v) {
    if (v is! Map) return null;
    final s = (v['status'] ?? '').toString();
    if (s != 'pending' && s != 'rejected') return null;
    return DocRenewal(
      status: s,
      expiryDate: parseDate((v['expiryDate'] ?? '').toString()),
      uploadedAt: DateTime.tryParse((v['uploadedAt'] ?? '').toString())?.toLocal(),
      reason: (v['reason'] ?? '').toString().trim(),
    );
  }
}

/// One document to renew (a row of GET /auth/driver/documents/renewals).
class RenewalDoc {
  final String type;
  final String name;
  /// The current expiry day; null when the server knows none.
  final DateTime? expiry;
  /// 'expired' (the day is over) or 'expiring' (≤ 30 days left).
  final String state;
  /// Days from today to the expiry day: 0 today, negative once expired.
  /// Null when the server knows no expiry.
  final int? daysLeft;
  final bool needsBack;
  final bool needsNumber;
  final DocRenewal? renewal;
  const RenewalDoc({
    required this.type,
    required this.name,
    this.expiry,
    this.state = 'expiring',
    this.daysLeft,
    this.needsBack = false,
    this.needsNumber = true,
    this.renewal,
  });

  /// Sent, and Gora is checking it: nothing to do but wait (no Renew).
  bool get pending => renewal?.status == 'pending';
  bool get rejected => renewal?.status == 'rejected';
  bool get expired => state == 'expired' || (daysLeft != null && daysLeft! < 0);

  /// Null when the row has no type or name.
  static RenewalDoc? fromJson(dynamic v) {
    if (v is! Map) return null;
    final type = (v['type'] ?? '').toString().trim();
    final name = (v['name'] ?? '').toString().trim();
    if (type.isEmpty || name.isEmpty) return null;
    final days = v['daysLeft'];
    return RenewalDoc(
      type: type,
      name: name,
      expiry: parseDate((v['expiry'] ?? '').toString()),
      state: v['state'] == 'expired' ? 'expired' : 'expiring',
      daysLeft: days is num ? days.round() : null,
      needsBack: v['needsBack'] == true,
      needsNumber: v['needsNumber'] != false,
      renewal: DocRenewal.fromJson(v['renewal']),
    );
  }

  /// The documents in a GET reply ([] when it has none, or failed).
  static List<RenewalDoc> listOf(Map<String, dynamic> res) {
    final docs = res['docs'];
    if (docs is! List) return const [];
    return docs.map(RenewalDoc.fromJson).whereType<RenewalDoc>().toList();
  }

  /// The earliest new expiry the server takes: after today, and after the
  /// current expiry when that is later (a document renewed before it ends).
  DateTime minNewExpiry([DateTime? now]) {
    final n = now ?? DateTime.now();
    final tomorrow = DateTime(n.year, n.month, n.day + 1);
    final e = expiry;
    if (e == null) return tomorrow;
    final after = DateTime(e.year, e.month, e.day + 1);
    return after.isAfter(tomorrow) ? after : tomorrow;
  }

  /// The upload form's fields: photo and number labels, and the admin's
  /// instructions, from the document type ([type], GET /document-types)
  /// when known; the front / back / number rule always from this row (the
  /// server checks the same).
  DocSpec spec([DocSpec? type]) => DocSpec(
        key: this.type,
        name: name,
        numberLabel: type?.numberLabel ?? 'Document Number',
        needsBack: needsBack,
        needsExpiry: true,
        needsNumber: needsNumber,
        category: type?.category ?? 'other',
        description: type?.description ?? '',
        frontLabel: type?.frontLabel ?? 'Front side',
        backLabel: type?.backLabel ?? 'Back side',
      );
}

/// The chip on a document to renew, in the app's language.
String renewalChipText(RenewalDoc d) {
  if (d.pending) return 'Renewal under review'.tr;
  if (d.rejected) {
    return d.renewal!.reason.isEmpty
        ? 'Renewal not accepted'.tr
        : 'Renewal not accepted: {reason}'.trf({'reason': d.renewal!.reason});
  }
  if (d.expired) return 'Expired'.tr;
  final days = d.daysLeft;
  if (days == null) return 'Renew soon'.tr;
  if (days <= 0) return 'Expires today'.tr;
  if (days == 1) return 'Expires tomorrow'.tr;
  return 'Expires in {n} days'.trf({'n': days});
}

/// The line under a document to renew: when it expired / expires.
String renewalExpiryLine(RenewalDoc d) {
  final e = d.expiry;
  if (e == null) return '';
  return d.expired ? 'Expired on {date}'.trf({'date': fmtDate(e)}) : 'Expires on {date}'.trf({'date': fmtDate(e)});
}

/// yyyy-MM-dd, as the renewal is sent.
String isoDay(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// A refused / failed renewal, in the captain's words.
String renewalError(Map<String, dynamic> res) {
  final status = res['_status'] is int ? res['_status'] as int : 0;
  final ended = sessionEndReason(status, res);
  if (ended != null) return ended.tr;
  switch ((res['code'] ?? '').toString()) {
    case 'RENEWAL_NOT_ALLOWED':
      return 'This document does not need renewing now.'.tr;
    case 'BAD_EXPIRY':
      return 'Check the new expiry date: it must be after today and after the current expiry.'.tr;
    case 'BACK_REQUIRED':
      return 'Please add a photo of the back side too.'.tr;
    case 'FRONT_REQUIRED':
      return 'Please add a photo of the renewed document.'.tr;
    case 'NOT_OWN_UPLOAD':
    case 'PRIVATE_UPLOAD_REQUIRED':
      return 'These photos could not be used. Please take them again and send.'.tr;
    case 'RATE_LIMITED':
      return 'Too many tries. Please wait a while and try again.'.tr;
  }
  if (status == 403) return 'These photos could not be used. Please take them again and send.'.tr;
  if (status == 429) return 'Too many tries. Please wait a while and try again.'.tr;
  final e = (res['error'] ?? '').toString();
  return e.isEmpty ? 'Could not send the renewal. Please try again.'.tr : serverText(e);
}
