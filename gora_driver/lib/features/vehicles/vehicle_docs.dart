import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../services/token_store.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../registration/document_detail_page.dart';
import '../registration/document_upload_page.dart' show kDefaultDocSpecs;
import '../registration/widgets/reg_motion.dart';
import '../registration/widgets/reg_ui.dart';
import '../../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// My vehicles → Add vehicle also collects that vehicle's documents (RC book,
// insurance …): the admin's document types of category 'vehicle' that apply
// to the chosen vehicle type (GET /document-types?vehicleType=…). Each is
// filled in on the registration's document page (number, expiry, front and,
// when asked, back photo — the same private uploads) and goes with
// POST /auth/driver/vehicles as documents: [{type, frontUrl, backUrl?,
// number?, expiry?}].
//
// A car another driver shared with this one needs none of them: the server
// skips the check for it, so the app never blocks the add over missing
// documents — the server answers 400 DOCS_REQUIRED {missing: [{type, name}]}
// for an own car that lacks some, and the page then says which.
// ─────────────────────────────────────────────────────────────────────────────

/// The vehicle documents for [vehicleType] from a GET /document-types reply,
/// in server order: category 'vehicle' only, limited to [vehicleType] (in
/// case an older server ignores ?vehicleType). An unreadable reply (offline,
/// an error) falls back to the usual ones (RC book, insurance); a reply with
/// none for this vehicle type means none are asked.
List<DocSpec> vehicleDocSpecsFromApi(Map<String, dynamic> res, {String? vehicleType}) {
  final rows = res['documents'];
  if (rows is! List) return kDefaultDocSpecs.where((s) => s.category == 'vehicle').toList();
  final seen = <String>{};
  final specs = <DocSpec>[];
  for (final r in rows) {
    if (r is! Map) continue;
    final m = Map<String, dynamic>.from(r);
    if (m['isActive'] == false) continue;
    final s = DocSpec.fromJson(m);
    if (s != null && s.category == 'vehicle' && s.appliesTo(vehicleType) && seen.add(s.key)) specs.add(s);
  }
  return specs;
}

/// One document a 400 DOCS_REQUIRED reply lists as missing.
class MissingDoc {
  final String type;
  final String name;
  const MissingDoc(this.type, this.name);
}

/// The documents a POST /vehicles refusal (400 DOCS_REQUIRED) says are
/// missing; empty for any other reply. A row without a name is named after
/// its type.
List<MissingDoc> missingVehicleDocs(Map<String, dynamic> res) {
  if (res['code'] != 'DOCS_REQUIRED') return const [];
  final m = res['missing'];
  if (m is! List) return const [];
  final out = <MissingDoc>[];
  for (final r in m) {
    if (r is Map) {
      final type = (r['type'] ?? r['key'] ?? '').toString().trim();
      final name = (r['name'] ?? '').toString().trim();
      if (type.isNotEmpty || name.isNotEmpty) out.add(MissingDoc(type, name.isNotEmpty ? name : type));
    } else if (r is String && r.trim().isNotEmpty) {
      out.add(MissingDoc(r.trim(), r.trim()));
    }
  }
  return out;
}

/// POST /vehicles `documents`: every document filled in completely, as
/// {type, frontUrl, backUrl?, number?, expiry?} (with its name, for the
/// admin). Incomplete ones are left out — the server then lists a required
/// one as missing.
List<Map<String, dynamic>> vehicleDocsBody(List<DocSpec> specs, Map<String, DocData> data) => [
      for (final s in specs)
        if (data[s.key]?.isComplete(s) ?? false)
          {
            'type': s.key,
            'name': s.name,
            'frontUrl': data[s.key]!.frontUrl,
            if (s.needsBack) 'backUrl': data[s.key]!.backUrl,
            if (s.needsNumber) 'number': data[s.key]!.number,
            if (s.needsExpiry) 'expiry': data[s.key]!.expiry,
          },
    ];

/// The "Vehicle documents" list on Add vehicle: one tile per document, its
/// state (Uploaded / Required / Optional, or Missing once the server said
/// so), tap to fill it in.
class VehicleDocsSection extends StatelessWidget {
  final List<DocSpec> specs;
  final Map<String, DocData> data;
  final bool loading;
  /// Keys the server listed as missing (DOCS_REQUIRED).
  final Set<String> missing;
  final ValueChanged<DocSpec> onOpen;
  /// The line under the title, translated; null: Add vehicle's.
  final String? caption;
  const VehicleDocsSection({
    super.key,
    required this.specs,
    required this.data,
    required this.onOpen,
    this.loading = false,
    this.missing = const {},
    this.caption,
  });

  @override
  Widget build(BuildContext context) {
    return RegSectionCard(
      key: const ValueKey('vehicle_docs_section'),
      icon: Icons.folder_copy_rounded,
      color: RegPalette.orange,
      title: 'Vehicle documents'.tr,
      caption: caption ?? 'Needed for your own vehicle. Not needed for a car its owner has shared with you.'.tr,
      children: [
        if (loading)
          for (var i = 0; i < 2; i++)
            Container(
              height: 64,
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(color: RegPalette.field, borderRadius: BorderRadius.circular(16)),
            )
        else if (specs.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('No documents are needed for this vehicle type.'.tr,
                key: const ValueKey('vehicle_docs_none'), style: Cap.caption(size: 13)),
          )
        else
          for (final s in specs)
            VehicleDocTile(
              spec: s,
              data: data[s.key],
              missing: missing.contains(s.key),
              onTap: () => onOpen(s),
            ),
      ],
    );
  }
}

/// One vehicle document: icon (or the uploaded photo), name, what it needs
/// or its number, and a status chip.
class VehicleDocTile extends StatelessWidget {
  final DocSpec spec;
  final DocData? data;
  final bool missing;
  final VoidCallback onTap;
  const VehicleDocTile({super.key, required this.spec, required this.data, required this.onTap, this.missing = false});

  @override
  Widget build(BuildContext context) {
    final d = data;
    final done = d != null && d.isComplete(spec);
    final thumb = done ? (d.frontUrl ?? '') : '';
    final (label, color, icon) = done
        ? ('Uploaded'.tr, Cap.green, Icons.check_circle_rounded)
        : missing
            ? ('Missing'.tr, AppColors.red, Icons.error_outline_rounded)
            : spec.required
                ? ('Required'.tr, RegPalette.orange, Icons.upload_rounded)
                : ('Optional'.tr, Cap.muted, Icons.upload_rounded);
    final needs = <String>[if (spec.needsNumber) 'Number'.tr, spec.frontLabel.tr, if (spec.needsBack) spec.backLabel.tr,
      if (spec.needsExpiry) 'Expiry'.tr];
    final radius = BorderRadius.circular(16);
    const badge = RegIconBadge(icon: Icons.description_outlined, color: RegPalette.orange, size: 44);
    return Padding(
      key: ValueKey('vehicle_doc_${spec.key}'),
      padding: const EdgeInsets.only(bottom: 10),
      child: RegPressScale(
        pressed: 0.98,
        child: Material(
          color: done ? Cap.green.withValues(alpha: 0.05) : RegPalette.field,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(
              color: done ? Cap.green.withValues(alpha: 0.45) : (missing ? AppColors.red.withValues(alpha: 0.6) : RegPalette.hairline),
              width: missing && !done ? 1.6 : 1.2,
            ),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                SizedBox(
                  width: 44,
                  height: 44,
                  child: thumb.isNotEmpty
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.network(thumb, headers: imageHeadersFor(thumb), fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => badge),
                        )
                      : badge,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(spec.name.tr, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14.5, weight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text(done && d.number.isNotEmpty ? d.number : 'Needs: {list}'.trf({'list': needs.join(', ')}),
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
                    const SizedBox(height: 5),
                    Container(
                      key: ValueKey('vehicle_doc_state_${spec.key}'),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(color: color.withValues(alpha: 0.11), borderRadius: BorderRadius.circular(20)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(icon, size: 12, color: color),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: color)),
                        ),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded, color: Cap.muted),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// 400 DOCS_REQUIRED: which documents the server still needs for this
/// vehicle, by name.
class MissingDocsCard extends StatelessWidget {
  final List<MissingDoc> missing;
  /// The heading, translated; null: Add vehicle's.
  final String? title;
  const MissingDocsCard({super.key, required this.missing, this.title});

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('vehicle_docs_required'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: AppColors.dark ? 0.16 : 0.07),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.folder_off_outlined, size: 20, color: AppColors.red),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title ?? 'Upload these documents to add this vehicle'.tr,
                  style: Cap.body(size: 14.5, weight: FontWeight.w800, color: AppColors.red)),
              const SizedBox(height: 6),
              for (final m in missing)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6, right: 8),
                      child: Container(
                          width: 5, height: 5, decoration: const BoxDecoration(color: AppColors.red, shape: BoxShape.circle)),
                    ),
                    Expanded(
                      child: Text(m.name.tr,
                          style: Cap.body(size: 13.5, weight: FontWeight.w700).copyWith(height: 1.3)),
                    ),
                  ]),
                ),
            ]),
          ),
        ]),
      );
}
