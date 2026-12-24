import 'package:flutter/material.dart';

import '../../config/app_config.dart';
import '../../core/constants/app_colors.dart';
import '../../core/widgets/date_field.dart' show dismissKeyboard;
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../registration/doc_expiry_check.dart' show storedExpiryTooEarly;
import '../registration/document_detail_page.dart';
import '../registration/widgets/reg_step_scaffold.dart';
import '../registration/widgets/reg_ui.dart';
import '../registration/widgets/vehicle_visuals.dart';
import 'vehicle_docs.dart';
import 'vehicles_api.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Admin approval of vehicles (1.7.9, goraadmin lib/driver-vehicles.ts): a
// vehicle added under My vehicles is 'pending' until a Gora admin has checked
// its documents, and only an approved one can be made active. A rejected one
// shows the admin's reason and "Upload documents again", which sends its
// documents once more (PUT /auth/driver/vehicles/{id}) — pending again.
//
// A car another captain shared with this one has no review of its own: the
// owner's vehicle decides, and only the owner sends its documents again.
//
// Every line here is written on the phone in the captain's language: the
// server's English (its add message, a 409's error) is never shown.
// ─────────────────────────────────────────────────────────────────────────────

/// The server's code for making active (or going online with) a vehicle
/// that is not approved.
const vehicleNotApprovedCode = 'VEHICLE_NOT_APPROVED';

/// A shared car whose owner's documents were not accepted.
String sharedVehicleRejectedText() =>
    "The owner's documents for this vehicle were not approved. Ask the owner to upload them again.".tr;

/// 409 VEHICLE_NOT_APPROVED on "Set active", by the vehicle's reviewStatus
/// (and, rejected, whether it is the captain's own — a shared car's owner
/// sends its documents).
String vehicleNotApprovedText(Object? reviewStatus, {bool owned = true}) {
  if (reviewStatus == VehicleReview.rejected) {
    if (!owned) return sharedVehicleRejectedText();
    return 'This vehicle was not approved. Upload its documents again to send it for approval.'.tr;
  }
  return 'This vehicle is waiting for approval. You can use it once Gora approves its documents.'.tr;
}

/// The day of a stored expiry (the server keeps the end of that day in IST,
/// as an ISO time) as the form's yyyy-MM-dd; '' when missing or unreadable.
String vehicleDocExpiryDay(Object? v) {
  final s = (v ?? '').toString().trim();
  if (s.isEmpty) return '';
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return s;
  final t = DateTime.tryParse(s);
  if (t == null) return '';
  return t.toUtc().add(const Duration(hours: 5, minutes: 30)).toIso8601String().substring(0, 10);
}

/// A vehicle's stored documents as the form's data, by type, to send again:
/// number, photos (full urls) and expiry. An expiry of today or earlier is
/// left empty — that document has to be renewed.
Map<String, DocData> prefillVehicleDocs(List<Map<String, dynamic>> stored, {DateTime? now}) {
  String url(Object? v) {
    final s = (v ?? '').toString().trim();
    return s.isEmpty ? '' : AppConfig.imageUrl(s);
  }

  final out = <String, DocData>{};
  for (final d in stored) {
    final type = (d['type'] ?? '').toString().trim();
    if (type.isEmpty || out.containsKey(type)) continue;
    final front = url(d['frontUrl']);
    final back = url(d['backUrl']);
    final expiry = vehicleDocExpiryDay(d['expiry']);
    out[type] = DocData(
      number: (d['number'] ?? '').toString().trim(),
      expiry: expiry.isEmpty || storedExpiryTooEarly(expiry, now: now) ? '' : expiry,
      frontUrl: front.isEmpty ? null : front,
      backUrl: back.isEmpty ? null : back,
    );
  }
  return out;
}

/// "Approval pending" (amber) / "Not approved" (red) with what it means —
/// and, rejected, the admin's reason and "Upload documents again" (own
/// vehicles only: a shared car's owner sends them). Nothing for an approved
/// vehicle.
class VehicleReviewBox extends StatelessWidget {
  final MyVehicle v;
  final bool enabled;
  final VoidCallback onUploadAgain;
  const VehicleReviewBox({super.key, required this.v, required this.onUploadAgain, this.enabled = true});

  @override
  Widget build(BuildContext context) {
    if (v.approved) return const SizedBox.shrink();
    final rejected = v.rejected;
    final canUpload = rejected && v.owned;
    final color = rejected ? AppColors.red : Cap.orange;
    return Container(
      key: ValueKey('vehicle-review-${v.id}'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
      decoration: BoxDecoration(
        color: color.withValues(alpha: AppColors.dark ? 0.16 : 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CapChip(
          rejected ? 'Not approved'.tr : 'Approval pending'.tr,
          key: ValueKey(rejected ? 'vehicle-rejected-chip-${v.id}' : 'vehicle-pending-chip-${v.id}'),
          color: color,
          icon: rejected ? Icons.error_rounded : Icons.schedule_rounded,
        ),
        if (rejected && v.reviewNote.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            'Reason: {reason}'.trf({'reason': v.reviewNote}),
            key: ValueKey('vehicle-review-note-${v.id}'),
            style: Cap.body(size: 13, weight: FontWeight.w700).copyWith(height: 1.3),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          !rejected
              ? 'You can use this vehicle once Gora approves its documents.'.tr
              : canUpload
                  ? 'Upload the documents again to send this vehicle for approval.'.tr
                  : sharedVehicleRejectedText(),
          key: ValueKey('vehicle-review-text-${v.id}'),
          style: Cap.caption(size: 12.5).copyWith(height: 1.3),
        ),
        if (canUpload)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextButton.icon(
              key: ValueKey('vehicle-upload-again-${v.id}'),
              onPressed: enabled ? onUploadAgain : null,
              style: TextButton.styleFrom(foregroundColor: Cap.accent, padding: const EdgeInsets.symmetric(horizontal: 6)),
              icon: const Icon(Icons.upload_file_rounded, size: 19),
              label: Text('Upload documents again'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
      ]),
    );
  }
}

/// "Upload documents again" for a rejected (or pending) vehicle: its
/// documents filled in from what was sent before, each opened on the
/// registration's document page to change it, then sent with
/// PUT /auth/driver/vehicles/{id}. Pops with the server's reply — the
/// vehicle list, or 409 VEHICLE_ALREADY_APPROVED — or null when left.
class VehicleDocsResubmitPage extends StatefulWidget {
  final MyVehicle vehicle;
  const VehicleDocsResubmitPage({super.key, required this.vehicle});

  @override
  State<VehicleDocsResubmitPage> createState() => _VehicleDocsResubmitPageState();
}

class _VehicleDocsResubmitPageState extends State<VehicleDocsResubmitPage> {
  List<DocSpec> _specs = const [];
  late final Map<String, DocData> _docs = prefillVehicleDocs(widget.vehicle.documents);
  bool _loading = true;
  bool _sending = false;
  List<MissingDoc> _missing = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSpecs();
  }

  /// The documents this vehicle's type needs (as on Add vehicle).
  Future<void> _loadSpecs() async {
    final type = widget.vehicle.vehicleTypeName.trim();
    var specs = vehicleDocSpecsFromApi(const {});
    try {
      specs = vehicleDocSpecsFromApi(await DriverApiService.getDocumentTypes(vehicleType: type), vehicleType: type);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _specs = specs;
      _loading = false;
    });
  }

  Future<void> _openDoc(DocSpec spec) async {
    dismissKeyboard();
    final result = await Navigator.push<DocData>(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentDetailPage(spec: spec, initial: (_docs[spec.key] ?? DocData()).copy(), showSteps: false,
            minNumberLength: vehicleDocNumberMin),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _docs[spec.key] = result;
      if (result.isComplete(spec)) _missing = _missing.where((m) => m.type != spec.key).toList();
    });
  }

  Future<void> _submit() async {
    if (_sending || _loading) return;
    setState(() {
      _sending = true;
      _missing = const [];
      _error = null;
    });
    try {
      final r = await VehiclesApi.updateDocs(widget.vehicle.id, vehicleDocsBody(_specs, _docs));
      if (!mounted) return;
      final missing = missingVehicleDocs(r);
      if (missing.isNotEmpty) {
        setState(() {
          _sending = false;
          _missing = missing;
        });
        return;
      }
      if (r['code'] == 'VEHICLE_ALREADY_APPROVED' || (r['_status'] == null && r['vehicles'] is List)) {
        Navigator.pop(context, r);
        return;
      }
      setState(() {
        _sending = false;
        _error = r['code'] == 'RATE_LIMITED'
            ? 'Too many tries. Please try again later.'.tr
            : 'Could not send the documents. Please try again.'.tr;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = 'Could not send the documents. Check your internet and try again.'.tr;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.vehicle;
    return RegStepScaffold(
      step: CapRegSteps.vehicle,
      stepLabel: 'Vehicle'.tr,
      showSteps: false,
      title: 'Upload documents again'.tr,
      subtitle: 'Gora will check them again. You can use this vehicle once they are approved.'.tr,
      bottom: RegCta(
        key: const ValueKey('vehicle-resubmit-send'),
        label: 'Send for approval'.tr,
        loading: _sending,
        onPressed: _loading ? null : _submit,
      ),
      staggerChildren: false,
      children: [
        _summary(v),
        if (v.rejected && v.reviewNote.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Container(
              key: const ValueKey('vehicle-resubmit-reason'),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.red.withValues(alpha: AppColors.dark ? 0.16 : 0.07),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.error_outline_rounded, size: 20, color: AppColors.red),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Why it was not approved'.tr, style: Cap.body(size: 14, weight: FontWeight.w800, color: AppColors.red)),
                    const SizedBox(height: 4),
                    Text(v.reviewNote, style: Cap.body(size: 13.5, weight: FontWeight.w600).copyWith(height: 1.35)),
                  ]),
                ),
              ]),
            ),
          ),
        if (_missing.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: MissingDocsCard(missing: _missing, title: 'Upload these documents to send this vehicle for approval'.tr),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Row(key: const ValueKey('vehicle-resubmit-error'), crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.error_outline_rounded, size: 18, color: AppColors.red),
              const SizedBox(width: 6),
              Expanded(child: Text(_error!, style: Cap.body(size: 13, weight: FontWeight.w700, color: AppColors.red))),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: VehicleDocsSection(
            specs: _specs,
            data: _docs,
            loading: _loading,
            missing: {for (final m in _missing) m.type},
            onOpen: _openDoc,
            caption: 'Change the documents Gora could not accept, then send them again.'.tr,
          ),
        ),
      ],
    );
  }

  /// The vehicle: its type's photo, name and plate.
  Widget _summary(MyVehicle v) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: RegPalette.field, borderRadius: BorderRadius.circular(18)),
        child: Row(children: [
          Container(
            width: 84,
            height: 58,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(12)),
            child: VehicleTypeImage(vt: v.typeForImage, width: 76, height: 50),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v.vehicleTypeName.isEmpty ? 'Vehicle'.tr : v.vehicleTypeName,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 15, weight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(formatPlate(v.registrationNumber),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 13.5, weight: FontWeight.w800).copyWith(letterSpacing: 1.1)),
            ]),
          ),
        ]),
      );
}
