import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/constants/app_colors.dart';
import '../../core/widgets/date_field.dart' show dismissKeyboard;
import '../../widgets/captain_ui/captain_ui.dart';
import 'widgets/reg_motion.dart';
import 'widgets/reg_step_scaffold.dart';
import '../../services/driver_api_service.dart';
import 'document_detail_page.dart';
import 'document_upload_page.dart';
import 'widgets/reg_ui.dart';
import 'widgets/vehicle_visuals.dart';
import 'registration_draft.dart';
import 'vehicle_categories.dart';
import 'vehicle_selection_page.dart' show VehicleSelectionPage, isAddVehicleFlow;
import '../vehicles/vehicle_docs.dart';
import '../vehicles/vehicles_api.dart';
import '../../l10n/l10n.dart';

/// Why /register/vehicle refused the vehicle for the chosen type
/// (400 {code: 'VEHICLE_NOT_ELIGIBLE', error, problems: [...]}): every
/// problem, or the error alone when the list is missing. Empty for any other
/// reply.
List<String> vehicleEligibilityProblems(Map<String, dynamic> res) {
  if (res['code'] != 'VEHICLE_NOT_ELIGIBLE') return const [];
  final p = res['problems'];
  final list = p is List ? p.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList() : <String>[];
  if (list.isNotEmpty) return list;
  final e = (res['error'] ?? '').toString().trim();
  return [e.isNotEmpty ? e : 'This vehicle does not meet the rules for this type'.tr];
}

/// The plate is on another account (409 VEHICLE_ON_OTHER_ACCOUNT, from
/// /register/vehicle or My vehicles → Add): that account's driver has been
/// told, and once they remove it the plate can be added here.
bool vehicleOnOtherAccount(Map<String, dynamic> res) => res['code'] == 'VEHICLE_ON_OTHER_ACCOUNT';

class VehicleDetailsPage extends StatefulWidget {
  static const route = '/registration/vehicle-details';
  const VehicleDetailsPage({super.key});
  @override
  State<VehicleDetailsPage> createState() => _VehicleDetailsPageState();
}

class _VehicleDetailsPageState extends State<VehicleDetailsPage> {
  final _form = GlobalKey<FormState>();
  final _regNumber = TextEditingController();
  final _vehicleModel = TextEditingController();
  bool _loading = false;
  late Map<String, dynamic> _vehicle;
  bool _restored = false;
  /// The vehicle's model year (tier rules: "2019 or newer").
  int? _year;
  /// Bumped when a draft restores the year, so the picker shows it.
  int _yearGen = 0;
  /// The server's BAD_YEAR message, shown under the picker until it changes.
  String? _yearError;
  /// The server's VEHICLE_NOT_ELIGIBLE reasons for the chosen type.
  List<String> _problems = const [];

  // What is typed here survives the app closing mid-form (RegistrationDraft).
  late final DraftSaver _draft = DraftSaver(RegistrationDraft.vehicle, () => {
    'model': _vehicleModel.text, 'regNumber': _regNumber.text, 'year': _year?.toString(),
  });

  /// My vehicles → Add vehicle: no registration draft, the vehicle goes to
  /// POST /vehicles, and the page closes with it.
  bool _addMode = false;
  /// The server said the plate is on another account.
  bool _otherAccount = false;

  /// Add vehicle: the vehicle's documents (category 'vehicle' for this type)
  /// and what is filled in for each.
  List<DocSpec> _docSpecs = const [];
  final Map<String, DocData> _docs = {};
  bool _docsLoading = false;
  /// The server's DOCS_REQUIRED list (an own vehicle without them).
  List<MissingDoc> _missingDocs = const [];

  /// Registration only: what is typed is kept as a draft.
  void _scheduleDraft() {
    if (!_addMode) _draft.schedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final args = ModalRoute.of(context)?.settings.arguments as Map?;
    _vehicle = Map<String, dynamic>.from(args?['vehicle'] as Map? ?? {});
    if (_restored) return;
    _restored = true;
    _addMode = isAddVehicleFlow(args);
    if (_addMode) {
      _loadVehicleDocs();
      return;
    }
    RegistrationDraft.sealed = false; // filling in (again): drafts are kept
    _regNumber.addListener(_draft.schedule);
    _vehicleModel.addListener(_draft.schedule);
    RegistrationDraft.load(RegistrationDraft.vehicle).then((d) {
      if (!mounted || d.isEmpty) return;
      RegistrationDraft.restoreInto(_vehicleModel, d, 'model');
      RegistrationDraft.restoreInto(_regNumber, d, 'regNumber');
      final y = int.tryParse(d['year'] ?? '');
      if (_year == null && y != null && modelYearOptions().contains(y)) {
        setState(() { _year = y; _yearGen++; });
      }
    });
  }

  /// Add vehicle: the documents this vehicle type needs
  /// (GET /document-types?vehicleType=…, category 'vehicle').
  Future<void> _loadVehicleDocs() async {
    final type = (_vehicle['name'] ?? '').toString().trim();
    // Called before the first build: no setState needed.
    _docsLoading = true;
    var specs = vehicleDocSpecsFromApi(const {});
    try {
      specs = vehicleDocSpecsFromApi(await DriverApiService.getDocumentTypes(vehicleType: type), vehicleType: type);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _docSpecs = specs;
      _docsLoading = false;
    });
  }

  /// One vehicle document: number, expiry, front (+ back) photo — the
  /// registration's document page and its private uploads.
  Future<void> _openDoc(DocSpec spec) async {
    // Live test 2026-12-23: coming back from the document page gave the last
    // text field (registration number) the keyboard back, covering the
    // documents. Dropped for good before the page opens (dismissKeyboard).
    dismissKeyboard();
    final result = await Navigator.push<DocData>(
      context,
      MaterialPageRoute(
        // an3-1223 item 11a: the server refuses a vehicle paper's number
        // under 3 characters (it lists the document as missing).
        builder: (_) => DocumentDetailPage(spec: spec, initial: (_docs[spec.key] ?? DocData()).copy(), showSteps: false,
            minNumberLength: vehicleDocNumberMin),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _docs[spec.key] = result;
      if (result.isComplete(spec)) {
        _missingDocs = _missingDocs.where((m) => m.type != spec.key).toList();
      }
    });
  }

  /// Back to the vehicle types — the page below, or (resumed straight into
  /// this step) a fresh one.
  void _changeType() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      nav.pushReplacementNamed(VehicleSelectionPage.route);
    }
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() { _loading = true; _problems = const []; _yearError = null; _otherAccount = false; _missingDocs = const []; });
    try {
      final res = _addMode
          ? await VehiclesApi.add(
              vehicleTypeId: vehicleTypeIdOf(_vehicle),
              model: _vehicleModel.text.trim(),
              year: _year,
              registrationNumber: _regNumber.text.trim().toUpperCase(),
              // Not required here: a car shared with this driver needs none,
              // and only the server knows whose the plate is.
              documents: vehicleDocsBody(_docSpecs, _docs),
            )
          : await DriverApiService.saveVehicle({
              'selectedVehicleTypeId': _vehicle['_id'] ?? _vehicle['id'],
              'selectedVehicleTypeName': _vehicle['name'],
              'vehicleRegistrationNumber': _regNumber.text.trim().toUpperCase(),
              'vehicleModel': _vehicleModel.text.trim(),
              'vehicleYear': _year,
            });
      if (!mounted) return;
      final problems = vehicleEligibilityProblems(res);
      final missingDocs = missingVehicleDocs(res);
      if (missingDocs.isNotEmpty) {
        // An own vehicle: the server needs these before adding it. Named on
        // the page (a card on top, each tile marked) — no snackbar, which
        // would sit over the document page's Save button.
        setState(() => _missingDocs = missingDocs);
      } else if (problems.isNotEmpty) {
        // Shown as a list at the top, with a way to pick another type.
        setState(() => _problems = problems);
      } else if (vehicleOnOtherAccount(res)) {
        setState(() => _otherAccount = true);
      } else if (res['code'] == 'BAD_YEAR') {
        final msg = (res['error'] ?? '').toString().trim();
        setState(() => _yearError = msg.isNotEmpty ? msg : 'Pick the model year from your RC book'.tr);
      } else if (res['code'] == 'VEHICLE_ALREADY_ADDED') {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('This vehicle is already in your list.'.tr), backgroundColor: AppColors.red));
      } else if (res['error'] != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res['error'].toString()), backgroundColor: AppColors.red));
      } else if (_addMode) {
        Navigator.pop(context, res['vehicle'] is Map ? res['vehicle'] : <String, dynamic>{});
      } else {
        // The documents asked for depend on the vehicle type.
        Navigator.pushNamed(context, DocumentUploadPage.route, arguments: {'vehicleType': _vehicle['name']});
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: {e}'.trf({'e': e})), backgroundColor: AppColors.red));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    if (!_addMode) {
      _draft.cancel();
      _draft.flush();
    }
    _regNumber.dispose();
    _vehicleModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final typeName = _vehicle['name'] as String? ?? '';
    return RegStepScaffold(
      step: CapRegSteps.vehicle,
      stepLabel: 'Vehicle'.tr,
      showSteps: !_addMode,
      title: 'Vehicle details'.tr,
      subtitle: 'Enter them exactly as on your RC book.'.tr,
      bottom: RegCta(label: _addMode ? 'Add vehicle'.tr : 'Continue'.tr, loading: _loading, onPressed: _submit),
      staggerChildren: false,
      children: [
        // Model, model year (v1.5.2 — a tier may need "2019 or newer") and
        // registration number, sent to /register/vehicle.
        Form(
          key: _form,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (typeName.isNotEmpty)
              RegEntrance(
                index: RegStepScaffold.firstChildIndex,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: _vehicleCard(typeName),
                ),
              ),
            if (_otherAccount)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _OtherAccountCard(addMode: _addMode),
              ),
            if (_problems.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _NotEligibleCard(typeName: typeName, problems: _problems, onChangeType: _changeType),
              ),
            if (_missingDocs.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: MissingDocsCard(missing: _missingDocs),
              ),
            RegEntrance(
              index: RegStepScaffold.firstChildIndex + 1,
              child: RegSectionCard(
                icon: Icons.directions_car_rounded,
                color: RegPalette.blue,
                title: 'Your vehicle'.tr,
                caption: 'As printed on your number plate and RC book.'.tr,
                children: [
                  RegField(
                    label: 'Vehicle name / model'.tr,
                    required: true,
                    child: TextFormField(
                      controller: _vehicleModel,
                      textCapitalization: TextCapitalization.words,
                      decoration: regInput(hint: 'e.g. Maruti Swift Dzire'.tr, icon: Icons.directions_car_filled_outlined),
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Vehicle model is required'.tr : null,
                    ),
                  ),
                  RegField(
                    label: 'Model year'.tr,
                    required: true,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      DropdownButtonFormField<int>(
                        key: ValueKey('vehicle_year_$_yearGen'),
                        initialValue: _year,
                        isExpanded: true,
                        menuMaxHeight: 360,
                        decoration: regInput(hint: 'Year on your RC book'.tr, icon: Icons.event_outlined,
                            iconColor: RegPalette.teal),
                        items: [
                          for (final y in modelYearOptions())
                            DropdownMenuItem(value: y, child: Text('$y')),
                        ],
                        validator: (v) => v == null ? 'Model year is required'.tr : null,
                        onChanged: (v) {
                          setState(() { _year = v; _yearError = null; });
                          _scheduleDraft();
                        },
                      ),
                      if (_yearError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6, left: 4),
                          child: Text(_yearError!,
                              key: const ValueKey('vehicle_year_error'),
                              style: Cap.caption(size: 12.5, color: AppColors.red).copyWith(fontWeight: FontWeight.w700)),
                        ),
                    ]),
                  ),
                  RegField(
                    label: 'Registration number'.tr,
                    required: true,
                    child: TextFormField(
                      controller: _regNumber,
                      textCapitalization: TextCapitalization.characters,
                      style: Cap.body(size: 15.5, weight: FontWeight.w800).copyWith(letterSpacing: 1.2),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9\s]')),
                        UpperCaseTextFormatter(),
                      ],
                      decoration: regInput(hint: 'e.g. GJ 03 AB 1234'.tr, icon: Icons.pin_outlined, iconColor: RegPalette.orange),
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Registration number is required'.tr : null,
                    ),
                  ),
                ],
              ),
            ),
            // Live number-plate preview of what is typed above (display only).
            RegEntrance(
              index: RegStepScaffold.firstChildIndex + 2,
              child: _PlatePreview(controller: _regNumber),
            ),
            // Add vehicle: the vehicle's own documents (RC book, insurance …).
            if (_addMode)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: VehicleDocsSection(
                  specs: _docSpecs,
                  data: _docs,
                  loading: _docsLoading,
                  missing: {for (final m in _missingDocs) m.type},
                  onOpen: _openDoc,
                ),
              ),
          ]),
        ),
      ],
    );
  }

  /// The chosen type with its real photo; tapping goes back to change it.
  Widget _vehicleCard(String typeName) {
    final radius = BorderRadius.circular(20);
    return RegPressScale(
      child: Material(
        color: Colors.transparent,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Cap.accent.withValues(alpha: 0.12), Cap.accent.withValues(alpha: 0.03)],
            ),
            border: Border.all(color: Cap.accent.withValues(alpha: 0.25)),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: _changeType,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Container(
                  width: 96,
                  height: 66,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(14)),
                  child: VehicleTypeImage(vt: _vehicle, width: 88, height: 58),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Vehicle type'.tr, style: Cap.caption(size: 12)),
                    const SizedBox(height: 2),
                    Text(typeName, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: Cap.body(size: 16, weight: FontWeight.w800).copyWith(height: 1.2)),
                    // The tier's rules, so the year and model below can match them.
                    if (vehicleRequirementsText(_vehicle).isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text('Needs: {list}'.trf({'list': vehicleRequirementsText(_vehicle)}),
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: Cap.body(size: 12, weight: FontWeight.w700, color: RegPalette.orange)),
                    ],
                  ]),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(20)),
                  child: Text('Change'.tr, style: Cap.body(size: 12.5, weight: FontWeight.w800, color: Cap.accent)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The server refused this vehicle for [typeName]: each reason on its own
/// line, and a button back to the vehicle types to pick another one.
class _NotEligibleCard extends StatelessWidget {
  final String typeName;
  final List<String> problems;
  final VoidCallback onChangeType;
  const _NotEligibleCard({required this.typeName, required this.problems, required this.onChangeType});

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('vehicle_not_eligible'),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.error_outline_rounded, size: 20, color: AppColors.red),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                  typeName.isEmpty ? 'Your vehicle does not qualify'.tr : 'Your vehicle does not qualify for {type}'.trf({'type': typeName}),
                  style: Cap.body(size: 14.5, weight: FontWeight.w800, color: AppColors.red)),
            ),
          ]),
          const SizedBox(height: 8),
          for (final p in problems)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 4, right: 8),
                  child: Container(
                      width: 5, height: 5, decoration: const BoxDecoration(color: AppColors.red, shape: BoxShape.circle)),
                ),
                Expanded(child: Text(p, style: Cap.body(size: 13.5, weight: FontWeight.w600).copyWith(height: 1.3))),
              ]),
            ),
          Text('Fix the details above, or pick a type your vehicle qualifies for.'.tr, style: Cap.caption(size: 12.5)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('vehicle_pick_another_type'),
              onPressed: onChangeType,
              style: TextButton.styleFrom(foregroundColor: Cap.accent, padding: const EdgeInsets.symmetric(horizontal: 4)),
              icon: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: Text('Choose another type'.tr, style: Cap.body(size: 13.5, weight: FontWeight.w800, color: Cap.accent)),
            ),
          ),
        ]),
      );
}

/// 409 VEHICLE_ON_OTHER_ACCOUNT: the plate is on another account. Adding a
/// vehicle (not registering) also says how a shift driver gets the owner's
/// car: the owner shares it, then the plate can be added here.
class _OtherAccountCard extends StatelessWidget {
  final bool addMode;
  const _OtherAccountCard({this.addMode = false});

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('vehicle_other_account'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.no_crash_outlined, size: 20, color: AppColors.red),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('This vehicle is on another account'.tr,
                  style: Cap.body(size: 14.5, weight: FontWeight.w800, color: AppColors.red)),
              const SizedBox(height: 4),
              Text('We have told the driver of that account. Once they remove it from their account, you can add it here.'.tr,
                  style: Cap.body(size: 13, weight: FontWeight.w600).copyWith(height: 1.35)),
              if (addMode) ...[
                const SizedBox(height: 6),
                Text('Drive this car in shifts? Ask its owner to share it with you from their My vehicles, then add it again.'.tr,
                    key: const ValueKey('vehicle_other_account_share_hint'),
                    style: Cap.caption(size: 12.5).copyWith(height: 1.35)),
              ],
            ]),
          ),
        ]),
      );
}

/// A small Indian number plate showing the registration number as typed.
class _PlatePreview extends StatelessWidget {
  final TextEditingController controller;
  const _PlatePreview({required this.controller});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, v, _) {
          final text = v.text.trim();
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: RegPalette.field,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Plate preview'.tr, style: Cap.body(size: 13, weight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text('Check it matches your vehicle.'.tr, style: Cap.caption(size: 12)),
                ]),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Container(
                  height: 40,
                  constraints: const BoxConstraints(minWidth: 96),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: const Color(0xFF111111), width: 2),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 16,
                      decoration: const BoxDecoration(
                        color: Color(0xFF1D4ED8),
                        borderRadius: BorderRadius.horizontal(left: Radius.circular(4)),
                      ),
                      alignment: Alignment.center,
                      child: const RotatedBox(
                        quarterTurns: 3,
                        child: Text('IND', textScaler: TextScaler.noScaling,
                            style: TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w800)),
                      ),
                    ),
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            text.isEmpty ? 'GJ 03 AB 1234' : text,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2,
                              color: text.isEmpty ? const Color(0xFFB0B6C3) : const Color(0xFF111111),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ]),
          );
        },
      );
}

class UpperCaseTextFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    return newValue.copyWith(text: newValue.text.toUpperCase());
  }
}
