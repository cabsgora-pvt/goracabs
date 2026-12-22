import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'location_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 15 (review 2026-12-22): the phone's location during a ride.
//
// GpsWatch (location_guard.dart) only runs while the captain is online and on
// the home screen. During a ride nothing looked: with location switched off,
// or the permission taken away, the ride screen carried on as if all was well
// while the rider's map froze and a round trip's extra km stopped counting.
// Now every ride screen watches, and shows a warning that stays until it is
// fixed (RideLocationBanner, widgets/ride_location_banner.dart).
// ─────────────────────────────────────────────────────────────────────────────

/// What stops the ride's location from reaching Gora.
enum RideLocationProblem {
  /// The phone's location (GPS) is switched off.
  gpsOff,

  /// Location permission for Gora Captain is not given (taken away in
  /// Settings, or "Ask every time" and not answered).
  permissionOff,
}

/// Watches the phone's location while a ride screen is open.
///
/// Each ride screen calls [start] when it opens and [stop] when it closes
/// (several can be open for a moment while one replaces another). The
/// location switch has its own stream; the permission has none, so the ride
/// screen also calls [check] every few seconds while it is in front and when
/// the app comes back to the front (after the captain was in Settings).
class RideLocationWatch {
  RideLocationWatch._();

  /// The problem now; null while all is well (and while no ride screen is open).
  static final ValueNotifier<RideLocationProblem?> problem = ValueNotifier(null);

  /// The phone's location switch changes. A test replaces it.
  @visibleForTesting
  static Stream<ServiceStatus> Function() statusStream = Geolocator.getServiceStatusStream;

  /// Whether the phone's location is on now. A test replaces it.
  @visibleForTesting
  static Future<bool> Function() isEnabled = Geolocator.isLocationServiceEnabled;

  /// The location permission now (asks nothing). A test replaces it.
  @visibleForTesting
  static Future<LocationPermission> Function() permission = Geolocator.checkPermission;

  /// Opens the phone's location settings. A test replaces it.
  @visibleForTesting
  static Future<void> Function() openLocationSettings = () async {
    try { await Geolocator.openLocationSettings(); } catch (_) {}
  };

  /// Asks for the location permission again (the explanation first; the
  /// app's settings when it was refused for good). A test replaces it.
  @visibleForTesting
  static Future<void> Function() askPermission = () async {
    await LocationService.requestWhileInUse();
  };

  static int _screens = 0;
  static StreamSubscription<ServiceStatus>? _sub;

  /// True while at least one ride screen is open.
  static bool get watching => _screens > 0;

  /// A ride screen opened: watch (looks once now).
  static void start() {
    if (_screens++ > 0) return;
    try {
      _sub = statusStream().listen((s) {
        if (s == ServiceStatus.disabled) {
          _set(RideLocationProblem.gpsOff);
        } else {
          unawaited(check());
        }
      }, onError: (_) {});
    } catch (_) {
      // No such plugin (a test host): the periodic check still runs.
    }
    unawaited(check());
  }

  /// A ride screen closed: the last one stops watching and clears the warning.
  static void stop() {
    if (_screens == 0) return;
    if (--_screens > 0) return;
    _sub?.cancel();
    _sub = null;
    _set(null);
  }

  /// Looks at the location switch and the permission now. When the phone
  /// cannot say, the warning stays as it was.
  static Future<void> check() async {
    if (!watching) return;
    RideLocationProblem? p;
    try {
      if (!await isEnabled()) {
        p = RideLocationProblem.gpsOff;
      } else {
        final perm = await permission();
        if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
          p = RideLocationProblem.permissionOff;
        }
      }
    } catch (_) {
      return;
    }
    if (watching) _set(p);
  }

  /// The way out of the current problem — the location settings, or the
  /// permission asked again — then looks again (back from Settings, the ride
  /// screen looks once more).
  static Future<void> fix() async {
    switch (problem.value) {
      case RideLocationProblem.gpsOff:
        await openLocationSettings();
      case RideLocationProblem.permissionOff:
        await askPermission();
      case null:
        return;
    }
    await check();
  }

  static void _set(RideLocationProblem? p) {
    if (problem.value != p) problem.value = p;
  }

  @visibleForTesting
  static void resetForTest() {
    _sub?.cancel();
    _sub = null;
    _screens = 0;
    problem.value = null;
    statusStream = () => const Stream<ServiceStatus>.empty();
    isEnabled = () async => true;
    permission = () async => LocationPermission.whileInUse;
    openLocationSettings = () async {};
    askPermission = () async {};
  }
}
