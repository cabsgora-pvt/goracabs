import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/widgets/date_field.dart' show parseDate;
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../registration/document_detail_page.dart';
import '../document_renewal.dart';

/// The line once a renewal is sent (an3-1223 item 11b). Only an expired
/// document keeps the captain offline until Gora approves the new one; one
/// that has not expired yet still counts meanwhile — "you can go online once
/// Gora approves it" told a captain who was online anyway that they were not.
String renewalSentText(RenewalDoc d) => d.expired
    ? 'Sent for review. You can go online once Gora approves it.'.tr
    : 'Sent for review. Your current document is valid until it expires, so you can keep taking rides meanwhile.'.tr;

/// R2: send a renewed copy of an expired / expiring document.
///
/// The registration KYC form ([DocumentDetailPage]: camera / gallery, private
/// upload, the date field), in renewal mode: front (+ back when the document
/// needs it), the number when it has one, and the new expiry date — after
/// today and after the current expiry. Submit sends it to Gora
/// (POST /auth/driver/documents/renewals); once sent, "Sent for review".
/// Pops true when a renewal was sent.
class RenewDocumentPage extends StatefulWidget {
  final RenewalDoc doc;
  const RenewDocumentPage({super.key, required this.doc});

  @override
  State<RenewDocumentPage> createState() => _RenewDocumentPageState();
}

class _RenewDocumentPageState extends State<RenewDocumentPage> {
  /// The admin's document type (photo / number labels, instructions), once read.
  DocSpec? _type;
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadType());
  }

  /// Best effort: without it the form uses generic labels.
  Future<void> _loadType() async {
    try {
      final res = await DriverApiService.getDocumentTypes();
      final list = res['documents'];
      if (list is! List || !mounted) return;
      for (final m in list) {
        if (m is! Map) continue;
        final s = DocSpec.fromJson(Map<String, dynamic>.from(m));
        if (s != null && s.key == widget.doc.type) {
          setState(() => _type = s);
          return;
        }
      }
    } catch (_) {}
  }

  Future<String?> _submit(DocData data) async {
    final day = parseDate(data.expiry);
    if (day == null) return 'Please select the expiry date'.tr;
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.submitDocumentRenewal(
        type: widget.doc.type,
        frontUrl: data.frontUrl ?? '',
        backUrl: widget.doc.needsBack ? data.backUrl : null,
        number: widget.doc.needsNumber ? data.number : null,
        expiryDate: isoDay(day),
      );
    } catch (_) {
      return 'Could not reach Gora. Check your internet and try again.'.tr;
    }
    if (res['error'] != null || res['_status'] != null || res['success'] != true) return renewalError(res);
    if (mounted) setState(() => _sent = true);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (_sent) return _sentView(context);
    final d = widget.doc;
    return DocumentDetailPage(
      spec: d.spec(_type),
      initial: DocData(),
      showSteps: false,
      minExpiry: d.minNewExpiry(),
      saveLabel: 'Send for review'.tr,
      subtitle: 'Add clear photos of the renewed document and its new expiry date. Gora checks it before it counts.'.tr,
      onSubmit: _submit,
    );
  }

  Widget _sentView(BuildContext context) => Scaffold(
        key: const ValueKey('renewal_sent'),
        backgroundColor: Cap.tile,
        appBar: AppBar(
          backgroundColor: Cap.tile,
          surfaceTintColor: Cap.tile,
          elevation: 0,
          automaticallyImplyLeading: false,
          title: Text(widget.doc.name.tr, style: Cap.body(size: 17, weight: FontWeight.w800)),
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Icon(Icons.verified_rounded, color: Cap.green, size: 72),
              const SizedBox(height: 18),
              Text('Renewal sent'.tr, textAlign: TextAlign.center, style: Cap.body(size: 20, weight: FontWeight.w900)),
              const SizedBox(height: 10),
              Text(renewalSentText(widget.doc),
                  key: const ValueKey('renewal_sent_text'),
                  textAlign: TextAlign.center, style: Cap.body(size: 14.5).copyWith(height: 1.4)),
              const SizedBox(height: 28),
              FilledButton(
                key: const ValueKey('renewal_done'),
                onPressed: () => Navigator.pop(context, true),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                child: Text('Done'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ),
            ]),
          ),
        ),
      );
}
