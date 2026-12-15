import 'dart:async' show unawaited;
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:geolocator/geolocator.dart';
import '../l10n/l10n.dart';
import 'location_guard.dart' show MockLocation;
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

  /// Shown before Android's own location prompt ("While using the app"):
  /// what the location is used for, and when. True to go on to the prompt.
  /// The app sets this (widgets/location_settings_dialog.dart). Unset (the
  /// background isolate, tests): the prompt shows as before.
  static Future<bool> Function()? explainBeforeAsk;
  static Future<bool>? _explainingAsk;

  static Future<bool> _mayAsk() {
    final explain = explainBeforeAsk;
    if (explain == null) return Future.value(true);
    return _explainingAsk ??= () async {
      try {
        return await explain();
      } catch (_) {
        return false;
      } finally {
        _explainingAsk = null;
      }
    }();
  }

  /// Android's location prompt, after the explanation ([explainBeforeAsk]).
  /// Only "while using the app" is ever asked for. A test replaces it.
  @visibleForTesting
  static Future<LocationPermission> Function() requestPermissionImpl = Geolocator.requestPermission;

  /// Asks for location ("while using the app"), the explanation first; when
  /// it was refused for good, offers the app's settings (explained too).
  /// The permission after asking.
  static Future<LocationPermission> requestWhileInUse() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        if (!await _mayAsk()) return p;
        p = await requestPermissionImpl();
      }
      if (p == LocationPermission.deniedForever && await _mayOpenSettings(LocationSettingsReason.permissionBlocked)) {
        await Geolocator.openAppSettings();
      }
      return p;
    } catch (_) {
      return LocationPermission.denied;
    }
  }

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
        if (age <= const Duration(seconds: 20) && age >= const Duration(seconds: -30)) return MockLocation.note(known);
      }
    } catch (_) {}
    // A periodic ping never prompts: no permission dialog, no settings.
    return getCurrentLocation(ask: false);
  }

  /// A fix to remember for the next start's map (see [LastFix]), and
  /// whether it is mocked (C7: sent with arrive / start / complete).
  static Position? _keep(Position? p) {
    if (p != null) unawaited(LastFix.remember(p.latitude, p.longitude));
    return MockLocation.note(p);
  }

  /// Android's precise / approximate switch. A test replaces it.
  @visibleForTesting
  static Future<LocationAccuracyStatus> Function() accuracyImpl = Geolocator.getLocationAccuracy;

  /// The location permission now (asks nothing). A test replaces it.
  @visibleForTesting
  static Future<LocationPermission> Function() permissionImpl = Geolocator.checkPermission;

  /// True when location is allowed but only as "Approximate" (Android 12+):
  /// a fix off by a kilometre or more, so dispatch would match the driver to
  /// the wrong riders and "Arrived" could never be marked. False when it is
  /// precise, not allowed at all (the permission flow handles that), or the
  /// phone cannot say.
  static Future<bool> isApproximate() async {
    try {
      final p = await permissionImpl();
      if (p != LocationPermission.whileInUse && p != LocationPermission.always) return false;
      return await accuracyImpl() == LocationAccuracyStatus.reduced;
    } catch (_) {
      return false;
    }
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
        // Never a prompt out of nowhere: what it is for, then Android's.
        if (!ask || !await _mayAsk()) return null;
        permission = await requestPermissionImpl();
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

  /// Live position stream.
  ///
  /// [background] keeps the stream alive when the app is not in the foreground
  /// by running an Android foreground service (and enabling the iOS background
  /// location indicator). Without it, tracking silently stops the moment the
  /// driver switches apps — which is why the rental odometer under-counted and
  /// navigation froze mid-ride.
  ///
  /// The stream starts while the trip screen is in front, so the "location"
  /// foreground service it runs keeps the while-in-use grant once the app is
  /// minimised (the manifest declares FOREGROUND_SERVICE_LOCATION, WAKE_LOCK
  /// and POST_NOTIFICATIONS; no background location).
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
            // The monochrome status-bar icon (res/drawable/ic_stat_gora.xml):
            // the launcher icon showed as a white square there.
            notificationIcon: const AndroidResource(name: 'ic_stat_gora', defType: 'drawable'),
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
