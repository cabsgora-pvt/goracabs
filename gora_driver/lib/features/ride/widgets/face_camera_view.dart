import 'dart:math';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/camera_permission.dart';

/// Front-camera preview + still capture, shared by every face-capture screen
/// (registration, mid-ride re-check, standalone re-verify). Handles its own
/// lifecycle — including releasing the camera when the app is backgrounded
/// and reopening it on resume, which `CameraController` does not do itself.
class FaceCameraView extends StatefulWidget {
  final Widget Function(BuildContext context, Future<XFile?> Function() capture) builder;
  const FaceCameraView({super.key, required this.builder});

  /// Test hook (widget tests have no camera plugin): when set, no camera is
  /// opened and [builder] gets this as its capture, over a black preview.
  @visibleForTesting
  static Future<XFile?> Function()? debugCapture;

  /// Opens the front camera. A seam for tests (no camera plugin there): a
  /// replacement may throw, e.g. CameraException('CameraAccessDenied').
  @visibleForTesting
  static Future<CameraController> Function() openCamera = _openFrontCamera;

  static Future<CameraController> _openFrontCamera() async {
    final cameras = await availableCameras();
    if (cameras.isEmpty) throw const _NoCamera();
    final front = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.front,
      orElse: () => cameras.first,
    );
    final controller = CameraController(front, ResolutionPreset.medium, enableAudio: false);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      rethrow;
    }
    return controller;
  }

  @override
  State<FaceCameraView> createState() => FaceCameraViewState();
}

class _NoCamera implements Exception {
  const _NoCamera();
}

class FaceCameraViewState extends State<FaceCameraView> with WidgetsBindingObserver {
  CameraController? _controller;
  String? _error;
  /// The error is a refused camera permission: offer Settings, and look
  /// again when the driver comes back from there.
  bool _denied = false;
  /// The camera was let go because the app left the screen: reopen on resume.
  bool _released = false;
  /// The app really left the screen (paused/hidden — e.g. to Settings), not
  /// just a system dialog over it. Only then is a refused permission tried
  /// again by itself on resume: Android's own permission prompt makes the app
  /// "inactive", and retrying after that would ask again in a loop.
  bool _leftApp = false;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (FaceCameraView.debugCapture == null) _init();
  }

  Future<void> _init() async {
    if (_opening) return;
    _opening = true;
    try {
      final controller = await FaceCameraView.openCamera();
      if (!mounted) {
        controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _error = null;
        _denied = false;
      });
    } on _NoCamera {
      if (mounted) {
        setState(() {
          _error = 'No camera found on this device.'.tr;
          _denied = false;
        });
      }
    } catch (e) {
      if (mounted) {
        final denied = isCameraPermissionDenied(e);
        setState(() {
          _denied = denied;
          _error = denied ? cameraBlockedText.tr : 'Could not open the camera. Please try again.'.tr;
        });
      }
    } finally {
      _opening = false;
    }
  }

  /// "Try again" on the error screen.
  void _retry() {
    setState(() {
      _error = null;
      _denied = false;
    });
    _init();
  }

  Future<XFile?> _capture() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized || c.value.isTakingPicture) return null;
    try {
      return await c.takePicture();
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (FaceCameraView.debugCapture != null) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) _leftApp = true;
    final c = _controller;
    if (c != null && (state == AppLifecycleState.inactive || state == AppLifecycleState.paused)) {
      c.dispose();
      _released = true;
      setState(() => _controller = null);
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    final leftApp = _leftApp;
    _leftApp = false;
    if (_released) {
      // Back on screen: the camera let go on the way out is opened again.
      // (Before, nothing reopened it and the preview stayed on a spinner.)
      _released = false;
      _init();
    } else if (_error != null && _denied && leftApp) {
      // Back from Settings, perhaps with the camera now allowed: look again.
      _retry();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fake = FaceCameraView.debugCapture;
    if (fake != null) {
      return Stack(fit: StackFit.expand, children: [
        const ColoredBox(color: Colors.black),
        widget.builder(context, fake),
      ]);
    }
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_denied) ...[
              const Icon(Icons.no_photography_outlined, color: Colors.white, size: 40),
              const SizedBox(height: 12),
              Text(cameraBlockedTitle.tr, textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
            ],
            Text(_error!, key: const ValueKey('face_camera_error'), textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 16),
            Wrap(alignment: WrapAlignment.center, spacing: 12, runSpacing: 8, children: [
              if (_denied)
                FilledButton(
                  key: const ValueKey('face_camera_settings'),
                  onPressed: CameraSettings.open,
                  child: Text('Open settings'.tr),
                ),
              OutlinedButton(
                key: const ValueKey('face_camera_retry'),
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white54)),
                onPressed: _retry,
                child: Text('Try again'.tr),
              ),
            ]),
          ]),
        ),
      );
    }
    final c = _controller;
    if (c == null || !c.value.isInitialized) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }
    return Stack(fit: StackFit.expand, children: [
      // Mirrored so it feels like a selfie, matching what the driver expects.
      Transform(
        alignment: Alignment.center,
        transform: Matrix4.rotationY(pi),
        child: CameraPreview(c),
      ),
      widget.builder(context, _capture),
    ]);
  }
}
