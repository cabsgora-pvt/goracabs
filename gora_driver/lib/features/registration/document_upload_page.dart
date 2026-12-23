import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../providers/driver_provider.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'widgets/reg_motion.dart';
import 'widgets/reg_step_scaffold.dart';
import 'widgets/reg_ui.dart';
import '../../services/driver_api_service.dart';
import '../../services/token_store.dart';
import 'doc_expiry_check.dart';
import 'document_detail_page.dart';
import 'kyc_success_page.dart';
import '../../l10n/l10n.dart';

// Documents asked for at registration. The admin manages the list
// (GET /document-types); this is the fallback when that call fails or is
// empty. Each opens its own detail page where the driver enters the number
// (+ expiry) and uploads front/back images.
const kDefaultDocSpecs = <DocSpec>[
  DocSpec(key: 'aadhaar', name: 'Aadhaar Card', numberLabel: 'Aadhaar Number', needsBack: true, category: 'identity'),
  DocSpec(key: 'pan', name: 'PAN Card', numberLabel: 'PAN Number', category: 'identity'),
  DocSpec(key: 'rc', name: 'RC Book', numberLabel: 'RC Book Number', category: 'vehicle'),
  DocSpec(key: 'insurance', name: 'Vehicle Insurance', numberLabel: 'Insurance Number', needsBack: true, needsExpiry: true,
      category: 'vehicle'),
  DocSpec(key: 'dl', name: 'Driving License', numberLabel: 'License Number', category: 'driving'),
];

/// Section header shown above each document category on the list page.
const kDocCategoryTitles = <String, String>{
  'identity': 'Identity',
  'vehicle': 'Vehicle',
  'driving': 'Driving licence',
  'other': 'Other',
};

/// [specs] in category order (Identity, Vehicle, Driving licence, Other),
/// keeping server order inside each category. Empty categories are left out.
List<(String, List<DocSpec>)> groupDocSpecs(List<DocSpec> specs) => [
      for (final c in DocSpec.categories)
        if (specs.any((s) => s.category == c)) (c, specs.where((s) => s.category == c).toList()),
    ];

class DocumentUploadPage extends StatefulWidget {
  static const route = '/registration/documents';

  /// The driver's selected vehicle type name ('Cab', 'Bike' ...). When null
  /// the page looks in its route arguments ({'vehicleType': ...}), then the
  /// loaded profile, then fetches the profile.
  final String? vehicleType;

  /// Why the application could not be submitted yet — e.g. the server's
  /// "Please upload: …" when a resumed driver's saved documents are no longer
  /// complete. Shown as a banner on top. When null the page looks in its
  /// route arguments ({'error': ...}).
  final String? initialError;

  /// Hire a Driver (no vehicle of their own): only the driver's own
  /// documents (GET /document-types?driverOnly=1, never a vehicle one). When
  /// null the page looks in its route arguments ({'driverOnly': true}), then
  /// the loaded profile, then fetches the profile.
  final bool? driverOnly;
  const DocumentUploadPage({super.key, this.vehicleType, this.initialError, this.driverOnly});
  @override
  State<DocumentUploadPage> createState() => _DocumentUploadPageState();
}

/// The active document list from GET /document-types, in server order —
/// or [kDefaultDocSpecs] when the reply has none we can use. Documents limited
/// to other vehicle types than [vehicleType] are dropped too, in case an older
/// server ignores ?vehicleType.
///
/// [driverOnly] (Hire a Driver): no vehicle documents at all — neither the
/// 'vehicle' category nor one limited to some vehicle types — in case an older
/// server ignores ?driverOnly=1; the fallback list loses its vehicle ones too.
List<DocSpec> docSpecsFromApi(Map<String, dynamic> res, {String? vehicleType, bool driverOnly = false}) {
  bool keep(DocSpec s) => !driverOnly || (s.category != 'vehicle' && s.vehicleTypes.isEmpty);
  final fallback = kDefaultDocSpecs.where(keep).toList();
  final rows = res['documents'];
  if (rows is! List) return fallback;
  final seen = <String>{};
  final specs = <DocSpec>[];
  for (final r in rows) {
    if (r is! Map) continue;
    final m = Map<String, dynamic>.from(r);
    if (m['isActive'] == false) continue;
    final s = DocSpec.fromJson(m);
    if (s != null && keep(s) && s.appliesTo(driverOnly ? null : vehicleType) && seen.add(s.key)) specs.add(s);
  }
  return specs.isEmpty ? fallback : specs;
}

class _DocumentUploadPageState extends State<DocumentUploadPage> {
  List<DocSpec> _specs = kDefaultDocSpecs;
  final Map<String, DocData> _data = {};
  bool _loadingSpecs = true;
  bool _submitting = false;

  DocData _dataOf(DocSpec s) => _data.putIfAbsent(s.key, DocData.new);
  bool _done(DocSpec s) => _dataOf(s).isComplete(s);

  List<DocSpec> get _required => _specs.where((s) => s.required).toList();
  int get _completed => _required.where(_done).length;
  bool get _allComplete => _completed == _required.length;

  bool _started = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Route arguments are only readable from here, not from initState.
    if (_started) return;
    _started = true;
    final args = ModalRoute.of(context)?.settings.arguments;
    final e = (widget.initialError ?? (args is Map ? args['error'] : null) ?? '').toString().trim();
    _error = e.isEmpty ? null : e;
    _loadSpecs();
  }

  /// Whose documents these are: Hire a Driver (no vehicle), or the selected
  /// vehicle type ('' when it cannot be found). From the widget, then the
  /// route arguments, then the loaded profile, then — one fetch — the
  /// server's profile.
  Future<({bool driverOnly, String vehicleType})> _whose() async {
    String clean(Object? v) => (v ?? '').toString().trim();
    final args = ModalRoute.of(context)?.settings.arguments;
    final argMap = args is Map ? args : const {};
    if (widget.driverOnly == true || argMap['driverOnly'] == true) return (driverOnly: true, vehicleType: '');
    var t = clean(widget.vehicleType);
    if (t.isEmpty) t = clean(argMap['vehicleType']);
    if (t.isNotEmpty) return (driverOnly: false, vehicleType: t);
    try {
      final dp = Provider.of<DriverProvider>(context, listen: false);
      if (widget.driverOnly == null && dp.driverOnly) return (driverOnly: true, vehicleType: '');
      t = clean(dp.vehicleType);
    } catch (_) {} // no provider above this page
    if (t.isNotEmpty) return (driverOnly: false, vehicleType: t);
    try {
      final d = (await DriverApiService.getProfile())['driver'];
      if (d is Map) {
        if (widget.driverOnly == null && d['driverOnly'] == true) return (driverOnly: true, vehicleType: '');
        t = clean(d['selectedVehicleTypeName'] ?? d['vehicleType']);
      }
    } catch (_) {}
    return (driverOnly: false, vehicleType: t);
  }

  /// an3-1223 item 10: the admin's document list could not be loaded (no
  /// connection, a refused reply). Said so, with Retry — it used to fall back
  /// to the five built-in documents without a word, which may not be the
  /// list the server then asks for at submit.
  bool _specsFailed = false;

  Future<void> _loadSpecs() async {
    if (_specsFailed) setState(() { _specsFailed = false; _loadingSpecs = true; });
    List<DocSpec>? specs;
    try {
      final who = await _whose();
      _driverOnly = who.driverOnly;
      final res = await DriverApiService.getDocumentTypes(vehicleType: who.vehicleType, driverOnly: who.driverOnly);
      // A reply that is a refusal / failure is not "the built-in list".
      if (res['error'] == null) {
        specs = docSpecsFromApi(res, vehicleType: who.vehicleType, driverOnly: who.driverOnly);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      if (specs != null) _specs = specs;
      _specsFailed = specs == null;
      _loadingSpecs = false;
    });
  }

  /// Hire a Driver: no vehicle documents.
  bool _driverOnly = false;

  Future<void> _openDoc(DocSpec spec) async {
    final result = await Navigator.push<DocData>(
      context,
      MaterialPageRoute(builder: (_) => DocumentDetailPage(spec: spec, initial: _dataOf(spec).copy())),
    );
    if (result != null && mounted) setState(() => _data[spec.key] = result);
  }

  Future<void> _submit() async {
    final missing = _required.where((s) => !_done(s)).toList();
    if (missing.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Please complete: {name}'.trf({'name': missing.first.name.tr})), backgroundColor: AppColors.orange),
      );
      return;
    }
    // Item 21: an expiry date that has passed since it was picked (the form
    // left open overnight) is refused here too: named, and taken off the
    // document so it is filled in again.
    final expired = [for (final s in _specs.where(_done)) if (s.needsExpiry && storedExpiryTooEarly(_dataOf(s).expiry)) s];
    if (expired.isNotEmpty) {
      setState(() {
        for (final s in expired) {
          _dataOf(s).expiry = '';
        }
      });
      _expiredError(expiredDocsText([for (final s in expired) s.name]));
      return;
    }
    setState(() => _submitting = true);
    try {
      // Optional documents go only when filled in completely.
      final docs = _specs.where(_done).map((s) {
        final d = _dataOf(s);
        return {
          'type': s.key,
          'name': s.name,
          'number': s.needsNumber ? d.number : '',
          'frontUrl': d.frontUrl,
          if (s.needsBack) 'backUrl': d.backUrl,
          if (s.needsExpiry) 'expiryDate': d.expiry,
          'fileUrl': d.frontUrl, // backward-compat with the old single-image field
        };
      }).toList();
      // finish: true — documents are the last registration step. The server
      // checks the required ones, then sets registrationStep='submitted' and
      // status='pending' (what the splash check relies on to land a
      // relaunched, not-yet-approved driver on "Under Review").
      final res = await DriverApiService.saveDocuments(docs, finish: true);
      if (!mounted) return;
      if (isDocExpiredDateRefusal(res)) {
        // Item 21: the server refused an expiry date of today or earlier
        // (400 DOC_EXPIRED_DATE): which documents, in the captain's language,
        // and those documents are to be filled in again.
        final types = docExpiredDateTypes(res);
        setState(() {
          for (final t in types) {
            _data[t]?.expiry = '';
          }
        });
        _expiredError(docExpiredDateText(res, nameOf: _nameOf));
      } else if (res['error'] != null) {
        // e.g. 400 {error: 'Please upload: Police Verification, RC Book', missing: [...]}:
        // say so and stay here so the driver can add them.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res['error'].toString()), backgroundColor: AppColors.red));
      } else {
        // Submitted — the same screen a bank submit used to open, with the
        // back stack cleared: there is nothing left to go back to.
        Navigator.pushNamedAndRemoveUntil(context, KycSuccessPage.route, (_) => false);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: {e}'.trf({'e': e})), backgroundColor: AppColors.red));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// The form's name of document type [type] (the type itself if unknown).
  String _nameOf(String type) {
    for (final s in _specs) {
      if (s.key == type) return s.name;
    }
    return type;
  }

  void _expiredError(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('doc_expired_date'),
        content: Text(text),
        backgroundColor: AppColors.red,
        duration: const Duration(seconds: 8),
      ));

  @override
  Widget build(BuildContext context) {
    final total = _required.length;
    return RegStepScaffold(
      step: CapRegSteps.documents,
      stepLabel: 'Documents'.tr,
      title: 'Upload your documents'.tr,
      subtitle: _driverOnly
          ? 'Hire a Driver: only your own documents, no vehicle papers.'.tr
          : 'Clear, uncropped photos help us approve you faster.'.tr,
      heroExtra: _specsFailed ? null : _progressCard(total),
      bottom: RegCta(
        label: _allComplete ? 'Submit documents'.tr : 'Complete all required documents to continue'.tr,
        loading: _submitting,
        onPressed: _allComplete && !_loadingSpecs && !_specsFailed ? _submit : null,
      ),
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: CapBanner(
              key: const ValueKey('doc_submit_error'),
              icon: Icons.error_outline_rounded,
              tone: CapTone.danger,
              title: "We couldn't submit your application yet".tr,
              text: _error!,
            ),
          ),
        if (_specsFailed && !_loadingSpecs)
          CapEmpty(
            key: const ValueKey('doc_types_failed'),
            icon: Icons.cloud_off_rounded,
            title: 'Could not load the document list. Check your internet and try again.'.tr,
            action: OutlinedButton.icon(
              key: const ValueKey('doc_types_retry'),
              onPressed: _loadSpecs,
              icon: const Icon(Icons.refresh_rounded),
              label: Text('Retry'.tr),
            ),
          )
        else if (_loadingSpecs)
          // Static placeholders in the shape of the cards (no spinner).
          for (var i = 0; i < 3; i++)
            Container(
              height: 76,
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(18)),
            )
        else
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // Each section header / card fades in a beat after the one above.
            for (final (i, w) in _buildGroupedCards().indexed) RegEntrance(index: i, child: w),
          ]),
      ],
    );
  }

  /// On the hero: a ring "N/M" that sweeps to the new value each time a
  /// document is completed (orange, then green when all are done), with
  /// "3 of 5 required uploaded" beside it.
  Widget _progressCard(int total) {
    return Container(
      key: const ValueKey('doc_progress_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Row(children: [
        RegProgressRing(key: const ValueKey('doc_progress_ring'), done: _completed, total: total),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('{done} of {total} required uploaded'.trf({'done': _completed, 'total': total}),
                style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w800)),
            const SizedBox(height: 3),
            Text(_allComplete ? 'All set. Submit when you are ready.'.tr : 'Tap a document below to add it.'.tr,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 12.5, fontWeight: FontWeight.w500)),
          ]),
        ),
      ]),
    );
  }

  static (IconData, Color) _categoryLook(String cat) => switch (cat) {
        'identity' => (Icons.badge_rounded, RegPalette.blue),
        'vehicle' => (Icons.directions_car_rounded, RegPalette.orange),
        'driving' => (Icons.card_membership_rounded, RegPalette.purple),
        _ => (Icons.folder_rounded, RegPalette.teal),
      };

  /// Cards under category headers. When every document is 'other' there is
  /// nothing to tell apart, so no headers at all.
  List<Widget> _buildGroupedCards() {
    final groups = groupDocSpecs(_specs);
    if (groups.length == 1 && groups.single.$1 == 'other') return _specs.map(_buildDocCard).toList();
    return [
      for (final (i, (cat, specs)) in groups.indexed) ...[
        Padding(
          key: ValueKey('doc_section_$cat'),
          padding: EdgeInsets.only(top: i == 0 ? 0 : 10, bottom: 10),
          child: Row(children: [
            RegIconBadge(icon: _categoryLook(cat).$1, color: _categoryLook(cat).$2, size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: Text((kDocCategoryTitles[cat] ?? 'Other').tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Cap.body(size: 14.5, weight: FontWeight.w800)),
            ),
            Text('{done}/{total} done'.trf({'done': specs.where(_done).length, 'total': specs.length}),
                style: Cap.caption(size: 12, color: Cap.muted).copyWith(fontWeight: FontWeight.w700)),
          ]),
        ),
        ...specs.map(_buildDocCard),
      ],
    ];
  }

  static IconData _iconFor(String key) => switch (key) {
        'aadhaar' => Icons.badge_outlined,
        'pan' => Icons.credit_card_rounded,
        'rc' => Icons.menu_book_rounded,
        'insurance' => Icons.verified_user_outlined,
        'dl' => Icons.card_membership_rounded,
        _ => Icons.description_outlined,
      };

  Widget _buildDocCard(DocSpec spec) {
    final d = _dataOf(spec);
    final done = d.isComplete(spec);
    final thumb = d.frontUrl ?? '';
    final color = _categoryLook(spec.category).$2;
    final dur = regDuration(context, const Duration(milliseconds: 300));
    final radius = BorderRadius.circular(18);
    final badge = RegIconBadge(icon: _iconFor(spec.key), color: color, size: 52);
    return Padding(
      key: ValueKey('doc_card_${spec.key}'),
      padding: const EdgeInsets.only(bottom: 10),
      child: RegPressScale(
        pressed: 0.98,
        child: AnimatedContainer(
          duration: dur,
          decoration: BoxDecoration(
            color: done ? Cap.green.withValues(alpha: 0.05) : Cap.surface,
            borderRadius: radius,
            border: Border.all(color: done ? Cap.green.withValues(alpha: 0.45) : RegPalette.hairline, width: 1.2),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.035), blurRadius: 12, offset: const Offset(0, 4))],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: radius,
              onTap: () => _openDoc(spec),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(children: [
                  SizedBox(
                    width: 52, height: 52,
                    child: Stack(clipBehavior: Clip.none, children: [
                      // Completed: the uploaded photo itself; until then the
                      // category-coloured icon.
                      if (done && thumb.isNotEmpty)
                        ClipRRect(
                          key: ValueKey('doc_thumb_${spec.key}'),
                          borderRadius: BorderRadius.circular(14),
                          child: SizedBox(
                            width: 52, height: 52,
                            child: Image.network(thumb, headers: imageHeadersFor(thumb), fit: BoxFit.cover, errorBuilder: (_, __, ___) => badge),
                          ),
                        )
                      else
                        badge,
                      if (done)
                        Positioned(
                          right: -4, bottom: -4,
                          child: RegPopIn(
                            key: ValueKey('doc_done_${spec.key}'),
                            child: Container(
                              width: 20, height: 20,
                              decoration: BoxDecoration(
                                color: Cap.green,
                                shape: BoxShape.circle,
                                border: Border.all(color: Cap.surface, width: 2),
                              ),
                              child: const Icon(Icons.check_rounded, size: 12, color: Colors.white),
                            ),
                          ),
                        ),
                    ]),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(spec.name.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: Cap.body(size: 15, weight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text(done ? (d.number.isNotEmpty ? d.number : 'Completed'.tr) : _requirementHint(spec),
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
                      const SizedBox(height: 6),
                      // Only what this screen actually knows: nothing is
                      // reviewed until the application is submitted, so no
                      // "Under review" / "Rejected" here. The chip swaps with
                      // a quick fade + scale when a document is done.
                      AnimatedSwitcher(
                        duration: dur,
                        transitionBuilder: (child, a) => FadeTransition(
                          opacity: a,
                          child: ScaleTransition(scale: Tween(begin: 0.8, end: 1.0).animate(a), child: child),
                        ),
                        child: _DocChip(
                          key: ValueKey(done),
                          label: done ? 'Uploaded'.tr : (spec.required ? 'Required'.tr : 'Optional'.tr),
                          color: done ? Cap.green : (spec.required ? RegPalette.orange : Cap.muted),
                          icon: done ? Icons.check_circle_rounded : (spec.required ? Icons.upload_rounded : null),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    width: 30, height: 30,
                    decoration: BoxDecoration(color: RegPalette.field, shape: BoxShape.circle),
                    child: Icon(Icons.chevron_right_rounded, color: Cap.muted, size: 20),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _requirementHint(DocSpec s) {
    final parts = <String>[if (s.needsNumber) 'Number'.tr, s.frontLabel.tr];
    if (s.needsBack) parts.add(s.backLabel.tr);
    if (s.needsExpiry) parts.add('Expiry'.tr);
    return 'Needs: {list}'.trf({'list': parts.join(', ')});
  }
}

/// Small tinted status chip on a document card.
class _DocChip extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;
  const _DocChip({super.key, required this.label, required this.color, this.icon});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.11), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 12, color: color), const SizedBox(width: 4)],
          Flexible(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: color)),
          ),
        ]),
      );
}
