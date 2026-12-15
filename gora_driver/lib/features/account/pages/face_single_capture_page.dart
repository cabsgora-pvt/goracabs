import 'dart:async';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/temp_files.dart';
import '../../registration/face_capture_page.dart';
import '../../ride/widgets/face_camera_view.dart';

/// Single-shot "look straight at the camera" capture, used both for the
/// check at the pickup (C1) and the standalone unlock-after-lock flow.
/// [submit] does the actual API call and gets back the raw response, so the
/// caller decides what matched/mismatch/error means for its own flow.
///
/// Same one front-facing photo and liveness-lite check as registration
/// (captureFrontFace: one face, looking straight, centred, eyes open), and
/// the same camera overlay.
class FaceSingleCapturePage extends StatefulWidget {
  final String title;
  final String subtitle;
  final int? deadlineSec;
  final Future<Map<String, dynamic>> Function(List<double> embedding, String photoUrl) submit;
  const FaceSingleCapturePage({super.key, required this.title, required this.subtitle, this.deadlineSec, required this.submit});

  @override
  State<FaceSingleCapturePage> createState() => _FaceSingleCapturePageState();
}

class _FaceSingleCapturePageState extends State<FaceSingleCapturePage> {
  bool _busy = false;
  bool _saving = false;
  String? _error;
  int? _remaining;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (widget.deadlineSec != null) {
      _remaining = widget.deadlineSec;
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _remaining = (_remaining ?? 1) - 1);
        if ((_remaining ?? 0) <= 0) {
          _timer?.cancel();
          Navigator.pop(context, {'matched': false, 'timedOut': true});
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _onCapture(Future<XFile?> Function() capture) async {
    if (_busy || _saving) return;
    setState(() { _busy = true; _error = null; });
    final shot = await captureFrontFace(capture);
    if (!mounted) return;
    final photo = shot.photo, vec = shot.vector;
    if (photo == null || vec == null) {
      setState(() { _busy = false; _error = shot.error; });
      return;
    }
    setState(() { _busy = false; _saving = true; });
    try {
      // Face photos are private uploads (served only with the driver's token).
      final String? url;
      try {
        url = await DriverApiService.uploadFile(photo, private: true, purpose: 'face');
      } finally {
        // Fix 6: sent (or failed) — the photo is not left on the phone.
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
      final res = await widget.submit(vec, url);
      _timer?.cancel();
      if (!mounted) return;
      Navigator.pop(context, res);
    } catch (e) {
      if (mounted) setState(() { _saving = false; _error = 'Error: {e}'.trf({'e': e}); });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: widget.deadlineSec == null,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: FaceCameraView(builder: (context, capture) => FaceCaptureChrome(
          registrationHeader: false,
          title: widget.title,
          subtitle: widget.subtitle,
          secondsLeft: _remaining,
          instruction: 'Look straight at the camera'.tr,
          error: _error,
          busy: _busy,
          saving: _saving,
          onCapture: () => _onCapture(capture),
        )),
      ),
    );
  }
}
