import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/token_store.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../core/widgets/date_field.dart' show fmtDate;
import '../document_renewal.dart';
import 'renew_document_page.dart';

class DocumentsPage extends StatefulWidget {
  static const route = '/documents';
  const DocumentsPage({super.key});
  @override
  State<DocumentsPage> createState() => _DocumentsPageState();
}

class _DocumentsPageState extends State<DocumentsPage> {
  /// R2: the documents to renew (GET /auth/driver/documents/renewals); empty
  /// when nothing needs renewing or it could not be read.
  List<RenewalDoc> _renewals = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<DriverProvider>().loadProfile();
    });
    _loadRenewals();
  }

  Future<void> _loadRenewals() async {
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.getDocumentRenewals();
    } catch (_) {
      return; // offline: the documents still show; pull down to try again
    }
    if (!mounted || res['error'] != null) return;
    setState(() => _renewals = RenewalDoc.listOf(res));
  }

  Future<void> _refresh() async {
    final dp = context.read<DriverProvider>();
    await Future.wait([dp.loadProfile(), _loadRenewals()]);
  }

  Future<void> _renew(RenewalDoc d) async {
    await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => RenewDocumentPage(doc: d)));
    // Sent — or refused because it changed meanwhile: show where it stands.
    if (mounted) await _loadRenewals();
  }

  Color _statusColor(String s) {
    switch (s) {
      case 'verified':
      case 'approved':
        return AppColors.green;
      case 'rejected':
        return AppColors.red;
      default:
        return AppColors.orange;
    }
  }

  void _previewDoc(BuildContext context, String name, String url) {
    showDialog(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: const BoxDecoration(
                color: Color(0xFF111111),
                borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
              ),
              child: Row(children: [
                Expanded(child: Text(name.tr, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: const Icon(Icons.close, color: Colors.white),
                ),
              ]),
            ),
            Flexible(
              child: Container(
                color: Cap.surface,
                child: url.isEmpty
                    ? Padding(padding: const EdgeInsets.all(40), child: Text('No image uploaded'.tr, style: Cap.body()))
                    : InteractiveViewer(
                        child: Image.network(
                          url,
                          // KYC documents are private: sent with the token.
                          headers: imageHeadersFor(url),
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => Padding(
                            padding: const EdgeInsets.all(40),
                            child: Text('Could not load image'.tr, style: Cap.body()),
                          ),
                          loadingBuilder: (_, child, progress) =>
                              progress == null ? child : Padding(
                                padding: const EdgeInsets.all(40),
                                child: CircularProgressIndicator(color: Cap.accent),
                              ),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  CapStatus _status(String s) {
    switch (s) {
      case 'verified':
      case 'approved':
        return CapStatus.done;
      case 'rejected':
        return CapStatus.rejected;
      case 'expired':
        return CapStatus.expired;
      default:
        return CapStatus.review;
    }
  }

  @override
  Widget build(BuildContext context) {
    final dp = context.watch<DriverProvider>();
    final docs = dp.documents;

    final renewals = _renewals;
    final expiredTypes = {for (final r in renewals) if (r.expired) r.type};

    return Scaffold(
      appBar: blueAppBar('Documents'.tr),
      backgroundColor: Cap.tile,
      body: dp.loading && docs.isEmpty && renewals.isEmpty
          ? const AppLoader()
          : docs.isEmpty && renewals.isEmpty
              ? RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
                    const SizedBox(height: 80),
                    CapEmpty(icon: Icons.folder_open_rounded, title: 'No documents uploaded yet'.tr),
                  ]),
                )
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      // R2: what to renew first, then every document as before.
                      if (renewals.isNotEmpty) ...[
                        _sectionTitle('Renew documents'.tr),
                        for (final r in renewals) ...[
                          _renewalCard(r),
                          const SizedBox(height: 10),
                        ],
                        if (docs.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          _sectionTitle('All documents'.tr),
                        ],
                      ],
                      for (var i = 0; i < docs.length; i++) ...[
                        if (i > 0) const SizedBox(height: 10),
                        _docCard(context, docs[i], expiredTypes),
                      ],
                    ],
                  ),
                ),
    );
  }

  Widget _docCard(BuildContext context, Map<String, dynamic> doc, Set<String> expiredTypes) {
    final name = doc['name'] as String? ?? 'Document';
    // Document names come from the server in English.
    final url = doc['fileUrl'] as String? ?? '';
    final number = (doc['number'] ?? '').toString();
    // R2: a verified document past its expiry is not "Verified".
    final status = expiredTypes.contains((doc['type'] ?? '').toString())
        ? 'expired'
        : doc['status'] as String? ?? 'pending';
    final color = _statusColor(status);

    return CapCard(
      padding: const EdgeInsets.all(12),
      onTap: () => _previewDoc(context, name, url),
      child: Row(children: [
        // Thumbnail
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: url.isNotEmpty
              ? Image.network(
                  url,
                  headers: imageHeadersFor(url),
                  width: 52, height: 52, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => _docIcon(color),
                )
              : _docIcon(color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Cap.body(size: 14.5, weight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(number.isNotEmpty ? number : 'Tap to view'.tr,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
          ]),
        ),
        const SizedBox(width: 8),
        CapStatusChip(_status(status), label: _status(status) == CapStatus.done ? 'Verified'.tr : null),
      ]),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(t, style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.muted)),
      );

  /// One document to renew: its expiry, a chip for where it stands, and
  /// Renew — hidden while Gora is checking a renewal already sent.
  Widget _renewalCard(RenewalDoc d) {
    final (Color c, IconData icon) = d.pending
        ? (Cap.orange, Icons.schedule_rounded)
        : d.rejected || d.expired
            ? (Cap.red, d.rejected ? Icons.error_rounded : Icons.event_busy_rounded)
            : (Cap.orange, Icons.event_rounded);
    final when = renewalExpiryLine(d);
    final newExpiry = d.pending ? d.renewal?.expiryDate : null;
    return CapCard(
      key: ValueKey('renewal_${d.type}'),
      padding: const EdgeInsets.all(14),
      borderColor: c.withValues(alpha: 0.35),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Icon(Icons.description_outlined, color: c, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.name.tr, style: Cap.body(size: 14.5, weight: FontWeight.w800)),
              if (when.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(when, style: Cap.caption(size: 12.5)),
              ],
              if (newExpiry != null) ...[
                const SizedBox(height: 2),
                Text('New expiry {date}'.trf({'date': fmtDate(newExpiry)}), style: Cap.caption(size: 12.5)),
              ],
              const SizedBox(height: 8),
              // Wraps: a "not accepted" reason can be long.
              Container(
                key: ValueKey('renewal_chip_${d.type}'),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 14, color: c)),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(renewalChipText(d), maxLines: 4, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: c)),
                  ),
                ]),
              ),
            ]),
          ),
        ]),
        if (!d.pending) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: ValueKey('renew_${d.type}'),
              onPressed: () => _renew(d),
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: Text(d.rejected ? 'Send again'.tr : 'Renew'.tr),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _docIcon(Color color) => Container(
    width: 52, height: 52,
    decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(12)),
    child: Icon(Icons.description_outlined, color: Cap.ink, size: 24),
  );
}
