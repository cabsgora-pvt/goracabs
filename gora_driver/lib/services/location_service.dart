import 'dart:async' show unawaited;
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:geolocator/geolocator.dart';
import '../l10n/l10n.dart';
import 'map_start.dart';

/// Why the app wants to open the phone's settings for location.
enum LocationSettingsReason {
  /// The phone's location (GPS) is switched off.
  gpsOff,
  /// Location permission was refused for good ("Don't allow" twice).
  permissionBlocked,
}

class LocationService {
  /// Asked before the phone's settings are opened for location (GPS off, or
  /// permission refused for good): the driver is told why, and the settings
  /// open only if they agree. Opening Settings out of nowhere — from a
  /// request screen, a map opening, the automatic re-online — looked like the
  /// app had thrown them out. The app sets this (a dialog; see
  /// widgets/location_settings_dialog.dart). Unset (the background isolate,
  /// tests): the settings open as before.
  static Future<bool> Function(LocationSettingsReason why)? explainSettings;

  /// One explanation at a time: two screens asking together share it.
  static Future<bool>? _explaining;

  static Future<bool> _mayOpenSettings(LocationSettingsReason why) {
    final explain = explainSettings;
    if (explain == null) return Future.value(true);
    return _explaining ??= () async {
      try {
        return await explain(why);
      } catch (_) {
        return false;
      } finally {
        _explaining = null;
      }
    }();
  }

  /// The newest fix any live stream (home map, navigation, rental) delivered.
  static Position? _lastStreamed;

  /// The last streamed fix when it is at most [maxAge] old ([now] for tests).
  static Position? recentFix({Duration maxAge = const Duration(seconds: 20), DateTime? now}) {
    final p = _lastStreamed;
    if (p == null) return null;
    final age = (now ?? DateTime.now()).difference(p.timestamp);
    return age <= maxAge && age >= const Duration(seconds: -30) ? p : null;
  }

  @visibleForTesting
  static set lastStreamedForTest(Position? p) => _lastStreamed = p;

  /// A position for a periodic ping, cheapest first: a fix a live stream just
  /// delivered, else the platform's last known fix if it is still fresh, and
  /// only then a new high-accuracy fix (GPS on for up to 10 s).
  static Future<Position?> fixForPing({DateTime? now}) async {
    final streamed = recentFix(now: now);
    if (streamed != null) return streamed;
    try {
      final known = await Geolocator.getLastKnownPosition();
      if (known != null) {
        final age = (now ?? DateTime.now()).difference(known.timestamp);
        if (age <= const Duration(seconds: 20) && age >= const Duration(seconds: -30)) return known;
      }
    } catch (_) {}
    // A periodic ping never prompts: no permission dialog, no settings.
    return getCurrentLocation(ask: false);
  }

  /// A fix to remember for the next start's map (see [LastFix]).
  static Position? _keep(Position? p) {
    if (p != null) unawaited(LastFix.remember(p.latitude, p.longitude));
    return p;
  }

  // Robust location fetch:
  // (1) ensure GPS service is on (2) request permission (3) try cached lastKnownPosition for instant UI
  // (4) fetch fresh high-accuracy fix with 10s timeout. Returns cached on timeout, null on deny.
  //
  // [ask] false: a background or periodic caller — nothing is shown (no
  // permission dialog, no explanation, no settings); null without a fix.
  static Future<Position?> getCurrentLocation({bool ask = true}) async => _keep(await _currentLocation(ask: ask));

  static Future<Position?> _currentLocation({required bool ask}) async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (!ask || !await _mayOpenSettings(LocationSettingsReason.gpsOff)) return null;
        await Geolocator.openLocationSettings();
        serviceEnabled = await Geolocator.isLocationServiceEnabled();
        if (!serviceEnabled) return null;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        if (!ask) return null;
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) return null;
      if (permission == LocationPermission.deniedForever) {
        if (ask && await _mayOpenSettings(LocationSettingsReason.permissionBlocked)) {
          await Geolocator.openAppSettings();
        }
        return null;
      }

      Position? cached;
      try { cached = await Geolocator.getLastKnownPosition(); } catch (_) {}

      try {
        return await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 10),
        );
      } on Exception {
        return cached;
      }
    } catch (_) {
      return null;
    }
  }

  /// Asks for "always" location, needed for tracking to survive backgrounding.
  ///
  /// Android requires the coarse/fine grant first and only then allows the
  /// background upgrade, so this is called after a normal permission flow —
  /// never as the first prompt a driver sees.
  static Future<bool> ensureBackgroundPermission() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied || p == LocationPermission.deniedForever) return false;
      if (p == LocationPermission.whileInUse) {
        // Second request is what surfaces the "Allow all the time" option.
        p = await Geolocator.requestPermission();
      }
      return p == LocationPermission.always || p == LocationPermission.whileInUse;
    } catch (_) {
      return false;
    }
  }

  /// Live position stream.
  ///
  /// [background] keeps the stream alive when the app is not in the foreground
  /// by running an Android foreground service (and enabling the iOS background
  /// location indicator). Without it, tracking silently stops the moment the
  /// driver switches apps — which is why the rental odometer under-counted and
  /// navigation froze mid-ride.
  ///
  /// The manifest already declares FOREGROUND_SERVICE_LOCATION,
  /// ACCESS_BACKGROUND_LOCATION, WAKE_LOCK and POST_NOTIFICATIONS.
  static Stream<Position> liveLocation({
    bool background = false,
    int distanceFilter = 10,
    String? notificationTitle,
    String? notificationText,
  }) =>
      _stream(background, distanceFilter, notificationTitle ?? 'Gora Captain', notificationText ?? 'Tracking your ride'.tr)
          .map((p) { _lastStreamed = p; _keep(p); return p; });

  static Stream<Position> _stream(bool background, int distanceFilter, String notificationTitle, String notificationText) {
    if (background && Platform.isAndroid) {
      return Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: distanceFilter,
          intervalDuration: const Duration(seconds: 5),
          foregroundNotificationConfig: ForegroundNotificationConfig(
            notificationTitle: notificationTitle,
            notificationText: notificationText,
            enableWakeLock: true,
            setOngoing: true,
          ),
        ),
      );
    }

    if (background && Platform.isIOS) {
      return Geolocator.getPositionStream(
        locationSettings: AppleSettings(
          accuracy: LocationAccuracy.high,
          activityType: ActivityType.automotiveNavigation,
          distanceFilter: distanceFilter,
          pauseLocationUpdatesAutomatically: false,
          showBackgroundLocationIndicator: true,
        ),
      );
    }

    return Geolocator.getPositionStream(
      locationSettings: LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilter,
      ),
    );
  }
}
