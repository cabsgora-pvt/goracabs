import 'dart:async';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import '../../core/constants/app_colors.dart';
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart';
import '../../services/face_service.dart';
import '../../services/temp_files.dart';
import '../ride/widgets/face_camera_view.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'face_consent.dart';
import 'vehicle_selection_page.dart';
import 'widgets/reg_motion.dart';
import 'widgets/reg_ui.dart';

/// What to tell the driver when a photo is not a usable front-facing capture.
String frontFaceIssueText(FrontFaceIssue issue) => switch (issue) {
      FrontFaceIssue.noFace => 'No face found. Hold the phone at eye level and look at the camera.'.tr,
      FrontFaceIssue.manyFaces => 'Only your face should be in the photo.'.tr,
      FrontFaceIssue.notStraight => 'Look straight at the camera.'.tr,
      FrontFaceIssue.tooFar => 'Come a little closer, so your face fills the oval.'.tr,
      FrontFaceIssue.notCentred => 'Keep your face in the middle of the oval.'.tr,
      FrontFaceIssue.eyesClosed => 'Keep your eyes open.'.tr,
      FrontFaceIssue.unreadable => "Couldn't read your face clearly. Try better light.".tr,
    };

/// One photo and whether it is a usable front-facing capture: the photo, the
/// signature vector, or the reason it was refused.
typedef FrontCapture = ({XFile? photo, List<double>? vector, String? error});

/// Takes a photo with [capture] and checks it (FaceService.frontIssue):
/// one face, looking straight, centred and close enough, eyes open.
Future<FrontCapture> captureFrontFace(Future<XFile?> Function() capture) async {
  final photo = await capture();
  if (photo == null) return (photo: null, vector: null, error: "Couldn't take the photo. Please try again.".tr);
  final FaceShot shot;
  try {
    shot = await FaceService.analyze(photo.path);
  } catch (_) {
    unawaited(TempFiles.delete(photo)); // fix 6: a refused shot is not kept
    return (photo: null, vector: null, error: "Couldn't check the photo. Please try again.".tr);
  }
  final issue = FaceService.frontIssue(shot);
  if (issue != null) {
    unawaited(TempFiles.delete(photo));
    return (photo: null, vector: null, error: frontFaceIssueText(issue));
  }
  return (photo: photo, vector: shot.vector, error: null);
}

/// Registration selfie: ONE front-facing photo. It becomes the profile
/// picture and the reference signature later checks are compared against
/// (POST /auth/driver/face-signature {embedding, photoUrl} — unchanged).
///
/// It used to ask for four poses (straight, one side, the other side, tilt).
/// Now the single photo must pass a liveness-lite check instead: exactly one
/// face, looking straight, in the middle of the frame and close enough, eyes
/// open.
class FaceCapturePage extends StatefulWidget {
  static const route = '/registration/face';
  const FaceCapturePage({super.key});
  @override
  State<FaceCapturePage> createState() => _FaceCapturePageState();
}

class _FaceCapturePageState extends State<FaceCapturePage> {
  bool _busy = false;
  String? _error;
  bool _saving = false;
  /// The face consent (C6) on this phone: null while it is read. Until it is
  /// given the consent step shows and the camera stays closed.
  bool? _consented;

  @override
  void initState() {
    super.initState();
    FaceConsent.given().then((v) {
      if (mounted) setState(() => _consented = v);
    });
  }

  Future<void> _onCapture(Future<XFile?> Function() capture) async {
    if (_busy || _saving) return;
    setState(() { _busy = true; _error = null; });
    final shot = await captureFrontFace(capture);
    if (!mounted) return;
    final photo = shot.photo, vector = shot.vector;
    if (photo == null || vector == null) {
      setState(() { _busy = false; _error = shot.error; });
      return;
    }
    setState(() { _busy = false; _saving = true; });
    await _save(photo, vector);
  }

  Future<void> _save(XFile photo, List<double> vector) async {
    try {
      // Private: the face photo is served only to the driver and admins.
      final String? url;
      try {
        url = await DriverApiService.uploadFile(photo, private: true, purpose: 'face');
      } finally {
        // Fix 6: sent (or failed) — the photo is not left on the phone. A
        // retry takes a new one.
        await TempFiles.delete(photo);
      }
      if (!mounted) return;
      if (url == null) {
        setState(() {
          _saving = false;
          _error = DriverApiService.lastUploadError ?? 'Upload failed. Check your connection and try again.'.tr;
        });
        return;
      }
      // Only reached after the consent step (C6).
      final res = await DriverApiService.saveFaceSignature(vector, url, faceConsent: true);
      if (!mounted) return;
      final args = ModalRoute.of(context)?.settings.arguments as Map<String, dynamic>?;
      if (res['code'] == 'FACE_LOCKED') {
        // Already registered (this step was done before): nothing to redo.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res['error'].toString())));
        Navigator.pushReplacementNamed(context, VehicleSelectionPage.route, arguments: args);
        return;
      }
      if (res['error'] != null) {
        setState(() { _saving = false; _error = res['error'].toString(); });
        return;
      }
      Navigator.pushReplacementNamed(context, VehicleSelectionPage.route, arguments: args);
    } catch (e) {
      if (mounted) setState(() { _saving = false; _error = 'Error: {e}'.trf({'e': e}); });
    }
  }

  @override
  Widget build(BuildContext context) {
    final consented = _consented;
    if (consented == null) {
      return const Scaffold(backgroundColor: Colors.black, body: Center(child: CircularProgressIndicator(color: Colors.white)));
    }
    if (!consented) {
      return FaceConsentBody(onAgreed: () => setState(() => _consented = true));
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: FaceCameraView(builder: (context, capture) => FaceCaptureChrome(
        instruction: 'Look straight at the camera'.tr,
        error: _error,
        busy: _busy,
        saving: _saving,
        onCapture: () => _onCapture(capture),
      )),
    );
  }
}

/// Everything drawn over the selfie camera: the registration step header,
/// the oval face guide and the bottom panel (tips, instruction, error,
/// shutter). Visual only — the page owns the capture logic.
///
/// Motion: the header and panel slide in, the guide turns red on an error,
/// the shutter dips while pressed. All of it is instant when the OS asks for
/// reduced motion.
class FaceCaptureChrome extends StatelessWidget {
  final String instruction;
  final String? error;
  final bool busy;
  final bool saving;
  final VoidCallback onCapture;
  /// Registration header (title + step stepper). Off for the re-verification.
  final bool registrationHeader;
  final String? title;
  final String? subtitle;
  /// Seconds left to answer a mid-ride check, shown big under the title.
  final int? secondsLeft;
  const FaceCaptureChrome({
    super.key,
    required this.instruction,
    this.error,
    this.busy = false,
    this.saving = false,
    required this.onCapture,
    this.registrationHeader = true,
    this.title,
    this.subtitle,
    this.secondsLeft,
  });

  /// The three things the photo is checked for.
  static List<(IconData, String)> get tips => [
        (Icons.center_focus_strong_rounded, 'Face in the oval'.tr),
        (Icons.visibility_rounded, 'Eyes open'.tr),
        (Icons.wb_sunny_outlined, 'Good light'.tr),
      ];

  @override
  Widget build(BuildContext context) {
    final dur = regDuration(context, const Duration(milliseconds: 260));
    final topPad = MediaQuery.paddingOf(context).top;
    return Stack(children: [
      // Scrim behind the header so white text stays readable against a
      // bright patch of whatever the camera sees.
      Positioned(left: 0, right: 0, top: 0, height: 230, child: IgnorePointer(child: Container(
        decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
          colors: [RegPalette.heroTop.withValues(alpha: 0.85), RegPalette.heroTop.withValues(alpha: 0.35), Colors.transparent]))))),
      // Oval guide so the driver frames their face in the middle. Sits in
      // the band between the header and the bottom panel.
      Positioned.fill(
        top: topPad + (registrationHeader ? 104 : 96),
        bottom: 250,
        child: IgnorePointer(
          child: Center(
            child: LayoutBuilder(builder: (context, box) {
              final h = (box.maxHeight - 20).clamp(140.0, 310.0);
              return AnimatedContainer(
                key: const ValueKey('face_oval'),
                duration: dur,
                width: h * 0.76, height: h,
                decoration: BoxDecoration(
                  border: Border.all(color: error != null ? AppColors.red : Colors.white, width: 3),
                  borderRadius: BorderRadius.all(Radius.elliptical(h * 0.38, h * 0.5)),
                ),
              );
            }),
          ),
        ),
      ),
      Positioned(
        left: 0, right: 0, top: 0,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: RegEntrance(
              child: registrationHeader ? _registrationHeader() : _plainHeader(),
            ),
          ),
        ),
      ),
      // Bottom panel: tips, instruction, error, shutter.
      Positioned(
        left: 0, right: 0, bottom: 0,
        child: RegEntrance(
          offset: 40,
          child: Container(
            decoration: BoxDecoration(
              color: Cap.surface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(instruction, key: const ValueKey('face_instruction'), textAlign: TextAlign.center, style: Cap.title(size: 18)),
                  const SizedBox(height: 10),
                  Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 6, children: [
                    for (final (icon, label) in tips)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(20)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(icon, size: 14, color: Cap.accent),
                          const SizedBox(width: 5),
                          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: Cap.body(size: 12, weight: FontWeight.w700))),
                        ]),
                      ),
                  ]),
                  AnimatedSize(
                    duration: dur,
                    curve: Curves.easeOutCubic,
                    child: error == null
                        ? const SizedBox(width: double.infinity)
                        : Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Container(
                              key: const ValueKey('face_error'),
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(color: AppColors.red.withValues(alpha: 0.09), borderRadius: BorderRadius.circular(12)),
                              child: Row(children: [
                                const Icon(Icons.error_outline_rounded, size: 18, color: AppColors.red),
                                const SizedBox(width: 8),
                                Expanded(child: Text(error!, style: Cap.body(size: 12.5, weight: FontWeight.w600, color: AppColors.red))),
                              ]),
                            ),
                          ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    height: 72,
                    child: Center(
                      child: saving
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Cap.accent)),
                              const SizedBox(width: 12),
                              Flexible(child: Text('Saving your photo…'.tr, style: Cap.body(size: 14))),
                            ])
                          : Semantics(
                              button: true,
                              label: 'Capture'.tr,
                              child: RegPressScale(
                                pressed: 0.9,
                                child: GestureDetector(
                                  key: const ValueKey('face_shutter'),
                                  onTap: busy ? null : onCapture,
                                  child: Container(
                                    width: 70, height: 70,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: Cap.accent,
                                      border: Border.all(color: Cap.tile, width: 5),
                                    ),
                                    child: busy
                                        ? const Padding(padding: EdgeInsets.all(20),
                                            child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                                        : const Icon(Icons.camera_alt_rounded, color: Colors.white, size: 28),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    ]);
  }

  /// Which registration step this is, with the same numbered stepper as the
  /// other steps (drawn for a dark background).
  Widget _registrationHeader() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text('Take a selfie'.tr,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 8),
          Semantics(label: 'Face verification'.tr, child: const RegStepPill(step: CapRegSteps.face)),
        ]),
        const SizedBox(height: 14),
        const RegStepper(step: CapRegSteps.face, dotSize: 26),
      ]);

  /// Re-verification / mid-ride check: the caller's title and subtitle, and
  /// the seconds left when there is a deadline.
  Widget _plainHeader() => Column(children: [
        Text(title ?? '', textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w800)),
        if ((subtitle ?? '').isNotEmpty) ...[
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(subtitle!, textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.82), fontSize: 13.5, height: 1.35)),
          ),
        ],
        if (secondsLeft != null) ...[
          const SizedBox(height: 10),
          Text('{n} s'.trf({'n': secondsLeft}),
              key: const ValueKey('face_countdown'),
              style: TextStyle(color: (secondsLeft ?? 0) <= 15 ? AppColors.red : Colors.white, fontSize: 28, fontWeight: FontWeight.w900)),
        ],
      ]);
}
