import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'device_channel.dart';

/// The app was opened — or brought back — from the "New ride request" alert.
///
/// A driver who tapped the alert waited through the 2 s splash pause and then
/// up to the home poller's first read (4 s later) before the request showed:
/// often most of the offer window. Now the splash goes straight on, and the
/// home screen reads the request feed at once.
class AlertLaunch {
  static bool _pending = false;

  /// Bumped each time the alert is tapped while the app is running; the home
  /// screen polls the feed on each bump.
  static final ValueNotifier<int> taps = ValueNotifier(0);

  /// Reads (once) whether this launch came from the alert, and listens for
  /// taps on it from now on.
  static Future<void> init() async {
    DeviceChannel.onAlertTapped = noteTap;
    DeviceChannel.listen();
    if (await DeviceChannel.takeAlertLaunch()) _pending = true;
  }

  /// The alert was tapped (the activity said so).
  static void noteTap() {
    _pending = true;
    taps.value++;
  }

  /// Whether a launch from the alert is still to be acted on.
  static bool get pending => _pending;

  /// True once per launch from the alert: the caller acts on it.
  static bool take() {
    final p = _pending;
    _pending = false;
    return p;
  }

  @visibleForTesting
  static void reset() {
    _pending = false;
    taps.value = 0;
  }
}

/// The payload's fixed part on the full-screen "New ride request"
/// notification (see [AlertToken.payloadFor]).
const rideRequestPayload = 'ride_request';

/// The action flutter_local_notifications puts on a notification's launch
/// intent ("SELECT_NOTIFICATION"). MainActivity.kt accepts a ride alert only
/// with it.
const notificationLaunchAction = 'SELECT_NOTIFICATION';

/// A per-install secret that only this app's own ride-request notification
/// carries, as `ride_request:<token>`.
///
/// MainActivity is the exported launcher activity, so any app could start it
/// with a "payload" extra of "ride_request" — and that launch used to show
/// the app over the lock screen (wallet, bank, withdraw included). Now
/// MainActivity.kt reads this token from the same place (shared_preferences'
/// Android file "FlutterSharedPreferences", key "flutter.alert_launch_token",
/// private to this app) and honours only an exact match. Keep [prefsKey] and
/// the Kotlin key in step: a test reads both.
class AlertToken {
  AlertToken._();

  static const prefsKey = 'alert_launch_token';

  /// 32 hex characters (128 bits). MainActivity refuses anything shorter.
  static const length = 32;

  /// The token, made once per install (both isolates read the same one).
  static Future<String> ensure() async {
    final prefs = await SharedPreferences.getInstance();
    try { await prefs.reload(); } catch (_) {}
    final have = prefs.getString(prefsKey);
    if (have != null && isWellFormed(have)) return have;
    final made = generate();
    await prefs.setString(prefsKey, made);
    return made;
  }

  /// A fresh random token ([Random.secure]).
  static String generate([Random? random]) {
    final r = random ?? Random.secure();
    return List.generate(length, (_) => r.nextInt(16).toRadixString(16)).join();
  }

  static bool isWellFormed(String t) => t.length >= length && RegExp(r'^[0-9a-f]+$').hasMatch(t);

  /// What the notification carries.
  static String payloadFor(String token) => '$rideRequestPayload:$token';

  /// The same test MainActivity.kt makes (isRideAlert): our notification's
  /// action, and the payload with this install's token.
  static bool isTrustedLaunch({required String? action, required String? payload, required String? token,
      bool fromRecents = false}) {
    if (action != notificationLaunchAction || fromRecents) return false;
    if (token == null || token.length < length) return false;
    return payload == payloadFor(token);
  }
}
