import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/l10n.dart';

/// The app's own Android hooks (MainActivity.kt, channel "gora/device").
/// Every call is best-effort: no platform (tests, iOS) means nothing happens.
class DeviceChannel {
  static const _ch = MethodChannel('gora/device');

  /// Stops showing over the lock screen (set only for a launch from the
  /// full-screen ride-request alert).
  static Future<void> releaseLockScreen() => _call('releaseLockScreen');

  /// The phone's own notification sound — the last ringtone fallback.
  static Future<bool> playSystemAlert() async => (await _call('playSystemAlert')) == true;

  static Future<void> stopSystemAlert() => _call('stopSystemAlert');

  /// Vibrates in a repeating ride-request pattern until [stopVibration].
  /// False when the phone cannot (no vibrator, no platform).
  static Future<bool> startVibration() async => (await _call('startVibration')) == true;

  static Future<void> stopVibration() => _call('stopVibration');

  /// A short beep and buzz — a new chat message.
  static Future<void> beep() => _call('beep');

  /// Keeps the display on while [on] (FLAG_KEEP_SCREEN_ON on the activity's
  /// window, so it only applies while the app is in front).
  static Future<void> keepScreenOn(bool on) => _call('keepScreenOn', on);

  /// Whether the "New ride request" alert may take over the screen of a
  /// locked phone. Android 14+ lets the user switch full-screen alerts off
  /// per app — the request is then only a small banner. True where the phone
  /// does not ask (older Android) or cannot say.
  static Future<bool> canUseFullScreenAlerts() async => (await _call('canUseFullScreenIntent')) != false;

  /// Android's "Full-screen notifications" page for this app (else its app
  /// info page).
  static Future<void> openFullScreenAlertSettings() => _call('openFullScreenIntentSettings');

  /// Android's notification settings for this app (else its app info page).
  static Future<void> openNotificationSettings() => _call('openNotificationSettings');

  /// True once after the app was opened, or brought back, from the "New ride
  /// request" alert.
  static Future<bool> takeAlertLaunch() async => (await _call('takeAlertLaunch')) == true;

  /// Called when the alert is tapped while the app is running.
  static VoidCallback? onAlertTapped;

  /// Listens for the activity's own messages ("alertTapped").
  static void listen() {
    try {
      _ch.setMethodCallHandler((call) async {
        if (call.method == 'alertTapped') onAlertTapped?.call();
        return null;
      });
    } catch (_) {}
  }

  static Future<Object?> _call(String m, [Object? args]) async {
    try {
      return await _ch.invokeMethod<Object?>(m, args);
    } catch (_) {
      return null;
    }
  }
}

/// Asks, once, to leave the app out of battery optimisation — with the reason
/// first. Doze otherwise stops the online service's polling on many phones,
/// and requests stop alerting while the screen is off.
///
/// Uses flutter_foreground_task's own request (the system dialog for
/// REQUEST_IGNORE_BATTERY_OPTIMIZATIONS). Never asked again once answered,
/// whatever the answer.
class BatteryOptimisation {
  static const askedKey = 'battery_opt_asked';

  /// Test seams.
  @visibleForTesting
  static Future<bool> Function() isIgnoring = () => FlutterForegroundTask.isIgnoringBatteryOptimizations;
  @visibleForTesting
  static Future<bool> Function() request = () => FlutterForegroundTask.requestIgnoreBatteryOptimization();

  /// Whether the app is left out of battery optimisation (asks nothing).
  static Future<bool> isUnrestricted() => isIgnoring();

  /// The system dialog to leave the app out of battery optimisation.
  static Future<bool> askSystem() => request();

  static Future<void> askOnce(BuildContext context) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(askedKey) == true) return;
      if (await isIgnoring()) {
        await prefs.setBool(askedKey, true);
        return;
      }
      if (!context.mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Keep ride alerts on'.tr),
          content: Text(
            'Your phone may pause Gora Captain in the background to save battery, '
            'and then new ride requests do not ring while the screen is off.\n\n'
            'Allow Gora Captain to run without battery restrictions?'.tr),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text('Not now'.tr)),
            ElevatedButton(onPressed: () => Navigator.pop(c, true), child: Text('Allow'.tr)),
          ],
        ),
      );
      await prefs.setBool(askedKey, true);
      if (ok == true) await request();
    } catch (_) {}
  }
}
