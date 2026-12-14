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
    'Location permission is off for Gora Captain. In the app settings, open Permissions → Location and choose "Allow only while using the app".';

/// Before Android's location prompt (LocationService.explainBeforeAsk): what
/// the location is used for and when — accurate to what the app does. Offline,
/// the home map still sends the position to look up the zone around it
/// (/auth/driver/zone-map); online, the "You're online" service keeps sending
/// it while the app is minimised; offline and not on screen, nothing.
Future<bool> explainForegroundLocation() async {
  final ctx = Session.navigatorKey.currentState?.overlay?.context;
  // No screen to explain on: no prompt either.
  if (ctx == null || !ctx.mounted) return false;
  final ok = await showDialog<bool>(
    context: ctx,
    builder: (d) => const ForegroundLocationExplainer(),
  );
  return ok == true;
}

/// The explanation itself (a dialog that pops true for "Continue").
class ForegroundLocationExplainer extends StatelessWidget {
  const ForegroundLocationExplainer({super.key});

  static const body =
      'While the app is open — online or offline — Gora Captain uses your location to show you and your zone on the map (it is sent to Gora to look up your zone) and to guide you to the rider.\n\n'
      'While you are online, it is also used to find ride requests near you: your location is sent to Gora and shared with your rider during a ride — also when the app is minimised, while the "You\'re online" notification shows.\n\n'
      'When you are offline and the app is not on screen, your location is not used.';

  @override
  Widget build(BuildContext context) => AlertDialog(
        key: const ValueKey('location-explainer'),
        icon: const Icon(Icons.location_on_rounded, size: 34),
        title: Text('Allow location while using the app'.tr),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(body.tr),
            const SizedBox(height: 12),
            Text('On the next screen, choose "While using the app".'.tr,
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Not now'.tr)),
          FilledButton(
            key: const ValueKey('location-explainer-continue'),
            onPressed: () => Navigator.pop(context, true),
            child: Text('Continue'.tr),
          ),
        ],
      );
}
