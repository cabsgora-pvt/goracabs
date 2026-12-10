import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/location_service.dart';
import '../services/session.dart';

/// Says why the phone's settings are about to open for location, and opens
/// them only if the driver agrees (LocationService.explainSettings).
///
/// Without it the app jumped straight to Android's Location Settings — from
/// a request screen, a map opening, the automatic re-online — with no word
/// of why, which looked like a crash out of the app.
Future<bool> explainLocationSettings(LocationSettingsReason why) async {
  final ctx = Session.navigatorKey.currentState?.overlay?.context;
  // No screen to explain on (the app is in the background): settings are
  // not opened over whatever the driver is doing.
  if (ctx == null || !ctx.mounted) return false;
  final gpsOff = why == LocationSettingsReason.gpsOff;
  final ok = await showDialog<bool>(
    context: ctx,
    builder: (d) => AlertDialog(
      key: const ValueKey('location-settings-explainer'),
      title: Text(gpsOff ? 'Turn on location'.tr : 'Allow location'.tr),
      content: Text(gpsOff ? _gpsOffText.tr : _blockedText.tr),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: Text('Not now'.tr)),
        FilledButton(
          key: const ValueKey('location-settings-open'),
          onPressed: () => Navigator.pop(d, true),
          child: Text('Open settings'.tr),
        ),
      ],
    ),
  );
  return ok == true;
}

const _gpsOffText =
    "Your phone's location (GPS) is off. Gora needs it to find rides near you and to guide you to the rider. Open Location settings to turn it on.";
const _blockedText =
    'Location permission is off for Gora Captain. In the app settings, open Permissions → Location and choose "Allow all the time".';
