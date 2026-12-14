import 'package:camera/camera.dart' show CameraException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:geolocator/geolocator.dart' show Geolocator;

import '../l10n/l10n.dart';

/// Camera permission refused, as the plugins report it.
///
/// * image_picker (Android): PlatformException `camera_access_denied`
///   (and `photo_access_denied` on iOS for the photo library).
/// * camera / camera_android_camerax: CameraException `CameraAccessDenied`;
///   on iOS also `CameraAccessDeniedWithoutPrompt` / `CameraAccessRestricted`;
///   older plugin versions said `cameraPermission`.
///
/// Android gives no separate "denied for good" answer here: once the driver
/// has refused twice the request fails at once, without a prompt. So every
/// refusal offers both "Try again" (the prompt, while Android still shows it)
/// and "Open settings" (the only way back once it no longer does).
bool isCameraPermissionDenied(Object e) {
  const codes = {
    'camera_access_denied',
    'photo_access_denied',
    'CameraAccessDenied',
    'CameraAccessDeniedWithoutPrompt',
    'CameraAccessRestricted',
    'cameraPermission',
  };
  if (e is CameraException) return codes.contains(e.code);
  if (e is PlatformException) return codes.contains(e.code);
  return false;
}

const cameraBlockedTitle = 'Camera access is off';
const cameraBlockedText =
    'Gora Captain cannot use the camera because camera access is turned off. '
    'Open Settings, tap Permissions → Camera and allow it, then try again.';

/// Opens this app's page in the phone's Settings. A seam for tests.
class CameraSettings {
  CameraSettings._();

  @visibleForTesting
  static Future<void> Function() openImpl = () async {
    await Geolocator.openAppSettings();
  };

  static Future<void> open() async {
    try {
      await openImpl();
    } catch (_) {}
  }
}

/// The refusal, explained, with "Open settings". True when Settings opened.
Future<bool> showCameraBlockedDialog(BuildContext context) async {
  final open = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      key: const ValueKey('camera_blocked_dialog'),
      icon: const Icon(Icons.no_photography_outlined, size: 32),
      title: Text(cameraBlockedTitle.tr),
      content: Text(cameraBlockedText.tr),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: Text('Not now'.tr)),
        FilledButton(
          key: const ValueKey('camera_blocked_settings'),
          onPressed: () => Navigator.pop(d, true),
          child: Text('Open settings'.tr),
        ),
      ],
    ),
  );
  if (open != true) return false;
  await CameraSettings.open();
  return true;
}
