import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/constants/app_colors.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../../widgets/camera_permission.dart';
import '../../core/widgets/date_field.dart';
import '../../services/driver_api_service.dart';
import '../../services/token_store.dart';
import 'widgets/reg_motion.dart';
import 'widgets/reg_step_scaffold.dart';
import 'widgets/reg_ui.dart';
import 'doc_expiry_check.dart';
import '../../l10n/l10n.dart';

// Describes one registration document and which fields it needs.
class DocSpec {
  /// The categories the list page groups by, in display order.
  static const categories = ['identity', 'vehicle', 'driving', 'other'];

  final String key;         // 'aadhaar' | 'pan' | ... or an admin-defined key
  final String name;        // 'Aadhaar Card'
  final String numberLabel; // 'Aadhaar Number'
  final bool needsBack;     // front + back image
  final bool needsExpiry;   // expiry date (insurance)
  final bool required;      // optional ones may be skipped
  final String category;    // one of [categories]
  final String description; // admin's instructions for the driver, may be ''
  final bool needsNumber;   // false = photo only, no number field
  final String frontLabel;  // label of the first photo
  final String backLabel;   // label of the second photo
  final List<String> vehicleTypes; // [] = every vehicle type
  const DocSpec({
    required this.key,
    required this.name,
    required this.numberLabel,
    this.needsBack = false,
    this.needsExpiry = false,
    this.required = true,
    this.category = 'other',
    this.description = '',
    this.needsNumber = true,
    this.frontLabel = 'Front side',
    this.backLabel = 'Back side',
    this.vehicleTypes = const [],
  });

  /// One row of GET /api/document-types. Null when it has no key or name.
  /// Older servers send none of category/description/needsNumber/labels/
  /// vehicleTypes, so each has a default that matches the old behaviour.
  static DocSpec? fromJson(Map<String, dynamic> m) {
    String str(String k) => (m[k] ?? '').toString().trim();
    final key = str('key');
    final name = str('name');
    if (key.isEmpty || name.isEmpty) return null;
    final label = str('numberLabel');
    final cat = str('category').toLowerCase();
    final front = str('frontLabel');
    final back = str('backLabel');
    final types = m['vehicleTypes'];
    return DocSpec(
      key: key,
      name: name,
      numberLabel: label.isNotEmpty ? label : 'Document Number',
      needsBack: m['needsBack'] == true,
      needsExpiry: m['needsExpiry'] == true,
      required: m['required'] != false,
      category: categories.contains(cat) ? cat : 'other',
      description: str('description'),
      needsNumber: m['needsNumber'] != false,
      frontLabel: front.isNotEmpty ? front : 'Front side',
      backLabel: back.isNotEmpty ? back : 'Back side',
      vehicleTypes: types is List
          ? types.map((t) => t.toString().trim()).where((t) => t.isNotEmpty).toList()
          : const [],
    );
  }

  /// Whether this document applies to [vehicleType] (case-insensitive).
  /// An empty [vehicleTypes] list, or an unknown vehicle type, means yes.
  bool appliesTo(String? vehicleType) {
    final t = (vehicleType ?? '').trim().toLowerCase();
    if (t.isEmpty || vehicleTypes.isEmpty) return true;
    return vehicleTypes.any((v) => v.toLowerCase() == t);
  }
}

/// The fewest characters a vehicle document's number may have (goraadmin
/// lib/vehicle-docs checkVehicleDocs: `number.length >= 3`).
const vehicleDocNumberMin = 3;

/// "The RC Book Number must be at least 3 characters."
String docNumberTooShortText(String numberLabel, int min) =>
    'The {field} must be at least {n} characters.'.trf({'field': numberLabel.tr, 'n': min});

// Data collected for one document.
class DocData {
  String number;
  String expiry; // ISO yyyy-MM-dd
  String? frontUrl;
  String? backUrl;
  DocData({this.number = '', this.expiry = '', this.frontUrl, this.backUrl});

  DocData copy() => DocData(number: number, expiry: expiry, frontUrl: frontUrl, backUrl: backUrl);

  bool isComplete(DocSpec s) =>
      (!s.needsNumber || number.trim().isNotEmpty) &&
      (frontUrl?.isNotEmpty ?? false) &&
      (!s.needsBack || (backUrl?.isNotEmpty ?? false)) &&
      (!s.needsExpiry || expiry.isNotEmpty);
}

// Per-document form: number (+ expiry) + front (+ back) image upload.
// Returns the filled [DocData] via Navigator.pop when the driver taps Save.
class DocumentDetailPage extends StatefulWidget {
  final DocSpec spec;
  final DocData initial;
  /// The "Step 4 of 4" header. Off when a document is added outside
  /// registration (My vehicles → Add vehicle).
  final bool showSteps;

  /// R2 renewal (Account → Documents → Renew): the new expiry must be on or
  /// after this day — the picker starts there and Save refuses an earlier
  /// one. Null (registration, a vehicle's papers): tomorrow — an expiry date
  /// of today or earlier is refused everywhere (item 21).
  final DateTime? minExpiry;
  /// The button's label and the line under the title; null: "Save" and the
  /// registration line.
  final String? saveLabel;
  final String? subtitle;
  /// Renewal: sends the filled data instead of popping it, and returns the
  /// error to show — or null once sent (the caller then moves on). The button
  /// spins meanwhile and cannot be pressed twice.
  final Future<String?> Function(DocData data)? onSubmit;
  /// The fewest characters the number may have (an3-1223 item 11a): a
  /// vehicle's papers on Add vehicle need [vehicleDocNumberMin] — the server
  /// lists a shorter one as missing (goraadmin lib/vehicle-docs).
  final int minNumberLength;
  const DocumentDetailPage({super.key, required this.spec, required this.initial, this.showSteps = true,
      this.minExpiry, this.saveLabel, this.subtitle, this.onSubmit, this.minNumberLength = 1});

  /// Tests: stands in for the camera / gallery (widget tests have no
  /// image_picker plugin). Null in the app.
  @visibleForTesting
  static Future<XFile?> Function(ImageSource source)? pickOverride;
  @override
  State<DocumentDetailPage> createState() => _DocumentDetailPageState();
}

/// Asks where a document photo comes from: the camera (listed first, the
/// default) or the gallery. Null when dismissed.
Future<ImageSource?> pickPhotoSource(BuildContext context) => showModalBottomSheet<ImageSource>(
  context: context,
  showDragHandle: true,
  builder: (c) => SafeArea(
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      ListTile(
        key: const ValueKey('photo_source_camera'),
        leading: const Icon(Icons.photo_camera_outlined),
        title: Text('Take a photo'.tr),
        subtitle: Text('Recommended — place the document flat, in good light'.tr),
        onTap: () => Navigator.pop(c, ImageSource.camera),
      ),
      ListTile(
        key: const ValueKey('photo_source_gallery'),
        leading: const Icon(Icons.photo_library_outlined),
        title: Text('Choose from gallery'.tr),
        onTap: () => Navigator.pop(c, ImageSource.gallery),
      ),
      const SizedBox(height: 8),
    ]),
  ),
);

class _DocumentDetailPageState extends State<DocumentDetailPage> {
  late final TextEditingController _number;
  DateTime? _expiry;
  String? _frontUrl, _backUrl;
  bool _frontBusy = false, _backBusy = false;

  @override
  void initState() {
    super.initState();
    _number = TextEditingController(text: widget.initial.number);
    _frontUrl = widget.initial.frontUrl;
    _backUrl = widget.initial.backUrl;
    _expiry = parseDate(widget.initial.expiry);
  }

  @override
  void dispose() { _number.dispose(); super.dispose(); }

  Future<void> _pick(bool front) async {
    // The number field does not take the keyboard back when the camera /
    // gallery sheet closes (see dismissKeyboard).
    dismissKeyboard();
    // Camera first: a document is usually photographed there and then. The
    // gallery is still offered for a photo already taken.
    final source = await pickPhotoSource(context);
    if (source == null || !mounted) return;
    final override = DocumentDetailPage.pickOverride;
    XFile? file;
    try {
      file = override != null
          ? await override(source)
          : await ImagePicker().pickImage(source: source, imageQuality: 70,
              maxWidth: DriverApiService.maxImageSide, maxHeight: DriverApiService.maxImageSide);
    } catch (e) {
      // Camera access refused (or the picker failed): say so plainly, with a
      // way to Settings, instead of an unhandled error and no feedback.
      if (!mounted) return;
      if (isCameraPermissionDenied(e)) {
        await showCameraBlockedDialog(context);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('doc_pick_failed'),
          content: Text(source == ImageSource.camera
              ? 'Could not open the camera. Please try again.'.tr
              : 'Could not open your photos. Please try again.'.tr),
          backgroundColor: AppColors.red));
      }
      return;
    }
    if (file == null || !mounted) return;
    setState(() => front ? _frontBusy = true : _backBusy = true);
    try {
      // KYC documents are private uploads (/api/files/…, shown with the token).
      final url = await DriverApiService.uploadFile(file, private: true, purpose: 'kyc');
      if (!mounted) return;
      if (url == null) {
        // Keep the photo that was there; say why this one did not go up.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(DriverApiService.lastUploadError ?? 'Upload failed'.tr), backgroundColor: AppColors.red));
      } else {
        setState(() => front ? _frontUrl = url : _backUrl = url);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Upload failed: {e}'.trf({'e': e})), backgroundColor: AppColors.red));
      }
    } finally {
      if (mounted) setState(() => front ? _frontBusy = false : _backBusy = false);
    }
  }

  void _remove(bool front) => setState(() => front ? _frontUrl = null : _backUrl = null);

  // Full-screen zoomable preview of the uploaded image.
  void _previewImage(String label, String url) {
    showDialog(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: const BoxDecoration(
              color: Color(0xFF111111),
              borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
            ),
            child: Row(children: [
              Expanded(child: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
              GestureDetector(onTap: () => Navigator.pop(context), child: const Icon(Icons.close, color: Colors.white)),
            ]),
          ),
          Flexible(
            child: Container(
              color: Cap.surface,
              child: InteractiveViewer(
                child: Image.network(
                  url,
                  headers: imageHeadersFor(url),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Padding(padding: const EdgeInsets.all(40), child: Text('Could not load image'.tr, style: Cap.body())),
                  loadingBuilder: (_, child, progress) =>
                      progress == null ? child : Padding(padding: const EdgeInsets.all(40), child: CircularProgressIndicator(color: Cap.accent)),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Future<void> _pickExpiry() async {
    // Live test 2026-12-23: closing the picker gave the number field the
    // keyboard back, over the form. pickDate drops it for good first
    // (dismissKeyboard).
    final now = DateTime.now();
    // Only a date the server takes: after today (item 21), and for a renewal
    // after the old expiry too.
    final min = widget.minExpiry ?? firstValidExpiry(now);
    final first = DateTime(min.year, min.month, min.day);
    // Bug 9: up to the server's own limit (30 years), not 15.
    var last = lastValidExpiry(now);
    if (last.isBefore(first)) last = first;
    var initial = _expiry ?? first;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await pickDate(context, initial: initial, first: first, last: last);
    // Fix 10: the page can close while the date picker is open.
    if (picked != null && mounted) setState(() => _expiry = picked);
  }

  bool _sending = false;

  Future<void> _save() async {
    if (_sending) return;
    final s = widget.spec;
    if (s.needsNumber && _number.text.trim().isEmpty) return _err('Please enter the {field}'.trf({'field': s.numberLabel.tr}));
    if (s.needsNumber && _number.text.trim().length < widget.minNumberLength) {
      return _err(docNumberTooShortText(s.numberLabel, widget.minNumberLength));
    }
    if ((_frontUrl ?? '').isEmpty) return _err('Please upload the photo: {side}'.trf({'side': s.frontLabel.tr}));
    if (s.needsBack && (_backUrl ?? '').isEmpty) return _err('Please upload the photo: {side}'.trf({'side': s.backLabel.tr}));
    if (s.needsExpiry && _expiry == null) return _err('Please select the expiry date'.tr);
    final min = widget.minExpiry;
    if (min != null && _expiry != null &&
        DateTime(_expiry!.year, _expiry!.month, _expiry!.day).isBefore(DateTime(min.year, min.month, min.day))) {
      // The day before the earliest one taken: today, or the old expiry.
      final after = DateTime(min.year, min.month, min.day - 1);
      return _err('The new expiry date must be after {date}.'.trf({'date': fmtDate(after)}));
    }
    // Item 21: an expired document (expiry today or earlier) is refused here,
    // before anything is sent — approved, the captain would be blocked at once.
    if (s.needsExpiry && expiryTooEarly(_expiry)) return _err(expiryTooEarlyText.tr);
    final data = DocData(
      number: s.needsNumber ? _number.text.trim() : '',
      expiry: _expiry == null ? '' : fmtDate(_expiry!), // dd-MM-yyyy
      frontUrl: _frontUrl,
      backUrl: _backUrl,
    );
    final submit = widget.onSubmit;
    if (submit == null) {
      Navigator.pop(context, data);
      return;
    }
    setState(() => _sending = true);
    String? error;
    try {
      error = await submit(data);
    } catch (_) {
      error = 'Could not reach Gora. Check your internet and try again.'.tr;
    }
    if (!mounted) return;
    setState(() => _sending = false);
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('doc_submit_error'), content: Text(error), backgroundColor: AppColors.red));
    }
  }

  void _err(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), backgroundColor: AppColors.orange));

  @override
  Widget build(BuildContext context) {
    final s = widget.spec;
    // Part of the documents step, so it carries the same "Step 4 of 4" header;
    // the document's name is the page title. Fields are unchanged.
    return RegStepScaffold(
      step: CapRegSteps.documents,
      stepLabel: 'Documents'.tr,
      showSteps: widget.showSteps,
      title: s.name.tr,
      subtitle: widget.subtitle ?? 'Add the details and a clear photo of this document.'.tr,
      bottom: RegCta(
        key: const ValueKey('doc_save'),
        label: widget.saveLabel ?? 'Save'.tr,
        trailing: Icons.check_rounded,
        loading: _sending,
        onPressed: _sending ? null : _save,
      ),
      children: [
        // The admin's instructions for this document.
        if (s.description.isNotEmpty)
          Container(
            key: const ValueKey('doc_description'),
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Cap.accent.withValues(alpha: 0.10), Cap.accent.withValues(alpha: 0.03)],
              ),
              border: Border.all(color: Cap.accent.withValues(alpha: 0.18)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              RegIconBadge(icon: Icons.info_rounded, color: Cap.accent, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(s.description, style: Cap.caption(size: 13, color: Cap.ink).copyWith(height: 1.4)),
                ),
              ),
            ]),
          ),
        // What a good photo looks like.
        Container(
          margin: const EdgeInsets.only(bottom: 18),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: RegPalette.field,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const RegIconBadge(icon: Icons.photo_camera_back_rounded, color: RegPalette.green, size: 32),
              const SizedBox(width: 10),
              Expanded(child: Text('Upload a clear photo'.tr, style: Cap.body(size: 14, weight: FontWeight.w800))),
            ]),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final tip in const ['All four corners visible', 'No glare or blur', 'Every detail readable'])
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.check_circle_rounded, size: 14, color: Cap.green),
                    const SizedBox(width: 5),
                    Flexible(child: Text(tip.tr, style: Cap.caption(size: 12, color: Cap.ink))),
                  ]),
                ),
            ]),
          ]),
        ),
        if (s.needsNumber)
          RegField(
            label: s.numberLabel.tr,
            required: true,
            child: TextField(
              controller: _number,
              textCapitalization: TextCapitalization.characters,
              style: Cap.body(size: 15.5, weight: FontWeight.w700).copyWith(letterSpacing: 0.8),
              decoration: regInput(hint: 'Enter {field}'.trf({'field': s.numberLabel.tr}), icon: Icons.tag_rounded),
            ),
          ),
        // Expiry (insurance)
        if (s.needsExpiry)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: DateField(label: 'Expiry Date'.tr, value: _expiry, hint: 'Select expiry date (dd-mm-yyyy)'.tr, onTap: _pickExpiry),
          ),
        // Images
        _imageTile(s.frontLabel.tr, _frontUrl, _frontBusy, () => _pick(true), () => _remove(true)),
        if (s.needsBack)
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: _imageTile(s.backLabel.tr, _backUrl, _backBusy, () => _pick(false), () => _remove(false)),
          ),
      ],
    );
  }

  Widget _imageTile(String label, String? url, bool busy, VoidCallback onPick, VoidCallback onRemove) {
    final has = (url ?? '').isNotEmpty;
    final src = url ?? '';
    final state = busy ? 'busy' : (has ? 'has:$src' : 'empty');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CapLabel(label, required: true),
      // Uploading → uploaded → empty cross-fade with a slight zoom; the
      // "Uploaded" chip pops in once the photo is there.
      AnimatedSwitcher(
        duration: regDuration(context, const Duration(milliseconds: 280)),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: ScaleTransition(scale: Tween(begin: 0.96, end: 1.0).animate(a), child: child),
        ),
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [...previous, if (current != null) current],
        ),
        child: KeyedSubtree(key: ValueKey(state), child: _imageBody(label, src, has, busy, onPick)),
      ),
      // Change / Remove actions once an image is present
      if (has && !busy) ...[
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: TextButton.icon(
              onPressed: onPick,
              icon: Icon(Icons.photo_camera_outlined, size: 18, color: Cap.accent),
              label: Text('Retake'.tr, style: Cap.body(size: 13, weight: FontWeight.w700, color: Cap.accent)),
              style: TextButton.styleFrom(
                backgroundColor: Cap.accent.withValues(alpha: 0.08),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextButton.icon(
              onPressed: onRemove,
              icon: const Icon(Icons.delete_outline_rounded, size: 18, color: AppColors.red),
              label: Text('Remove'.tr, style: Cap.body(size: 13, weight: FontWeight.w700, color: AppColors.red)),
              style: TextButton.styleFrom(
                backgroundColor: AppColors.red.withValues(alpha: 0.08),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
        ]),
      ],
    ]);
  }

  Widget _imageBody(String label, String src, bool has, bool busy, VoidCallback onPick) {
    if (busy) {
      return RegDropZone(
        height: 168,
        child: Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.6, color: Cap.accent))),
      );
    }
    if (has) {
      return GestureDetector(
        onTap: () => _previewImage(label, src),
        child: Container(
          height: 176,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Cap.tile,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Cap.green, width: 2),
          ),
          child: Stack(fit: StackFit.expand, children: [
            Image.network(src, headers: imageHeadersFor(src), fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Center(child: Icon(Icons.broken_image_rounded, color: Cap.muted, size: 36))),
            Positioned(
              top: 10, left: 10,
              child: RegPopIn(child: CapChip('Uploaded'.tr, color: AppColors.green, icon: Icons.check_circle_rounded, solid: true)),
            ),
            Positioned(
              top: 10, right: 10,
              child: Container(
                padding: const EdgeInsets.all(7),
                decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
                child: const Icon(Icons.zoom_in_rounded, color: Colors.white, size: 18),
              ),
            ),
          ]),
        ),
      );
    }
    return RegPressScale(
      child: RegDropZone(
        height: 168,
        onTap: onPick,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Container(
            width: 56, height: 56,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RegPalette.ctaAction,
              boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.28), blurRadius: 14, offset: const Offset(0, 5))],
            ),
            child: const Icon(Icons.photo_camera_rounded, color: Colors.white, size: 26),
          ),
          const SizedBox(height: 12),
          Text('Tap to upload'.tr, style: Cap.body(size: 14, weight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
        ]),
      ),
    );
  }
}
