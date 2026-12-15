import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

// ─────────────────────────────────────────────────────────────────────────────
// What the driver's location looks like to Gora, beyond the position itself:
// whether it comes from a fake-GPS app (C7) and whether the phone's location
// is switched off while the driver is online.
// ─────────────────────────────────────────────────────────────────────────────

/// The blocking banner while the server refuses positions as fake (C7).
/// English; shown through `.tr`.
const mockLocationText = 'Turn off fake-location apps to receive rides';

/// The red banner while the phone's location is off and the driver is online.
/// English; shown through `.tr`.
const gpsOffText = "Location is off — you won't get rides";

/// Fake GPS (C7). Every location the app sends carries `mocked` — Android's
/// own flag on the fix (Position.isMocked). The server refuses a mocked one
/// with 403 {code: 'MOCK_LOCATION'} (when the admin blocks fake GPS), and the
/// app then shows [mockLocationText] until a real position is accepted.
class MockLocation {
  MockLocation._();

  /// The server's refusal code for a fake position.
  static const code = 'MOCK_LOCATION';

  /// Whether the newest fix this isolate saw was mocked. Sent with the
  /// arrive / start / complete calls, which carry no fix of their own.
  static bool lastMocked = false;

  /// Remembers whether [p] is mocked; returns [p].
  static Position? note(Position? p) {
    if (p != null) lastMocked = p.isMocked;
    return p;
  }

  /// The `mocked` to send with [p] (remembered); without a fix, the newest
  /// one seen.
  static bool flagOf(Position? p) => p == null ? lastMocked : note(p)!.isMocked;

  /// True from a 403 MOCK_LOCATION until a real position is accepted.
  static final ValueNotifier<bool> blocked = ValueNotifier(false);

  /// Whether [res] is the server refusing a fake position.
  static bool isRefusal(Map<String, dynamic>? res) => (res?['code'] ?? '').toString() == code;

  /// Every reply passes here (DriverApiService): a MOCK_LOCATION refusal
  /// raises the banner.
  static void onReply(Map<String, dynamic> res) {
    if (isRefusal(res) && !blocked.value) blocked.value = true;
  }

  /// The reply to a location ping sent with [sentMocked]: a real position the
  /// server took (or acknowledged) clears the banner.
  static void onPingReply(Map<String, dynamic> res, {required bool sentMocked}) {
    if (!sentMocked && res['error'] == null && blocked.value) blocked.value = false;
  }

  @visibleForTesting
  static void resetForTest() {
    lastMocked = false;
    blocked.value = false;
  }
}

/// The phone's location switch while the driver is online (fix 2).
///
/// With location off, [quietFix] returned null and nothing was sent: the
/// driver looked online, the server stopped getting positions and no rides
/// came — and nothing said why. Now home shows a red banner and the online
/// notification says so, until location is back on.
class GpsWatch {
  GpsWatch._();

  /// True while the phone's location is switched off (only watched online).
  static final ValueNotifier<bool> off = ValueNotifier(false);

  /// The phone's location switch changes. A test replaces it.
  @visibleForTesting
  static Stream<ServiceStatus> Function() statusStream = Geolocator.getServiceStatusStream;

  /// Whether the phone's location is on now. A test replaces it.
  @visibleForTesting
  static Future<bool> Function() isEnabled = Geolocator.isLocationServiceEnabled;

  /// Whether the phone's location is on now (the background service asks
  /// on each location tick).
  static Future<bool> enabledNow() => isEnabled();

  static StreamSubscription<ServiceStatus>? _sub;
  static bool get watching => _sub != null;

  /// Starts watching (online): looks once now, then follows the changes.
  static Future<void> start() async {
    if (_sub != null) return;
    try {
      _sub = statusStream().listen((s) => _set(s == ServiceStatus.disabled), onError: (_) {});
    } catch (_) {
      // No such plugin (a test host): nothing to watch.
    }
    await check();
  }

  /// Looks at the switch now (start, and back in front).
  static Future<void> check() async {
    try {
      _set(!await isEnabled());
    } catch (_) {}
  }

  /// Stops watching (offline, signed out): no banner.
  static void stop() {
    _sub?.cancel();
    _sub = null;
    _set(false);
  }

  static void _set(bool v) {
    if (off.value != v) off.value = v;
  }

  @visibleForTesting
  static void resetForTest() {
    _sub?.cancel();
    _sub = null;
    off.value = false;
    statusStream = Geolocator.getServiceStatusStream;
    isEnabled = Geolocator.isLocationServiceEnabled;
  }
}
