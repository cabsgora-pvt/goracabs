import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import '../l10n/l10n.dart';
import '../utils/map_start.dart';
import 'permission_gate.dart';
import 'session_guard.dart';

/// Why the phone's location cannot be read, for the dialog that explains it
/// before Settings opens.
enum LocationBlock { serviceOff, deniedForever }

class LocationService {
  /// A last-known position older than this is where the rider WAS: it is not
  /// used as their pickup.
  static const Duration maxCachedAge = Duration(minutes: 2);

  /// Explains [why] and asks whether to open Settings; true for "Open
  /// settings". Replaceable in tests.
  static Future<bool> Function(LocationBlock why) explain = _explainDialog;

  // The explanation on screen now, so several callers at once (home, the
  // booking screen) share one dialog instead of stacking them.
  static Future<bool>? _asking;

  /// For tests.
  static void reset() {
    explain = _explainDialog;
    _asking = null;
  }

  // Robust location fetch:
  // (1) ensure GPS service is on (2) request permission (3) try cached lastKnownPosition for instant UI
  // (4) fetch fresh high-accuracy fix with 10s timeout. Returns a recent cached
  // fix on timeout, null on deny.
  //
  // Settings is never opened without a word first: the rider is told why
  // (location off / permission refused for good) and chooses "Open settings".
  static Future<Position?> getCurrentLocation() async {
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (await _ask(LocationBlock.serviceOff)) {
          await Geolocator.openLocationSettings();
          serviceEnabled = await Geolocator.isLocationServiceEnabled();
        }
        if (!serviceEnabled) return null;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        // One system prompt at a time (PermissionGate).
        permission = await PermissionGate.requestLocation();
      }
      if (permission == LocationPermission.denied) return null;
      if (permission == LocationPermission.deniedForever) {
        if (await _ask(LocationBlock.deniedForever)) await Geolocator.openAppSettings();
        return null;
      }

      Position? cached;
      try { cached = await Geolocator.getLastKnownPosition(); } catch (_) {}

      try {
        final pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 10),
        );
        MapStart.remember(pos.latitude, pos.longitude);
        return pos;
      } on Exception {
        // No fresh fix in time. The phone's last known one only if it is
        // recent: it was taken with no age check, so a fix from hours ago
        // (another part of town) became the pickup.
        if (cached == null || !isRecent(cached.timestamp)) return null;
        MapStart.remember(cached.latitude, cached.longitude);
        return cached;
      }
    } catch (_) {
      return null;
    }
  }

  /// [at] is at most [maxCachedAge] ago (a time a little in the future, from
  /// a phone clock off by seconds, counts as recent).
  static bool isRecent(DateTime at, {DateTime? now}) =>
      (now ?? DateTime.now()).difference(at) <= maxCachedAge;

  static Future<bool> _ask(LocationBlock why) {
    final open = _asking;
    if (open != null) return open;
    final f = explain(why).catchError((_) => false);
    _asking = f;
    f.whenComplete(() {
      if (identical(_asking, f)) _asking = null;
    });
    return f;
  }

  /// The app's own dialog. With no screen to show it on, Settings opens as it
  /// always did.
  static Future<bool> _explainDialog(LocationBlock why) async {
    final ctx = SessionGuard.navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return true;
    final off = why == LocationBlock.serviceOff;
    final go = await showDialog<bool>(
      context: ctx,
      builder: (d) => AlertDialog(
        key: const ValueKey('location-explain'),
        icon: Icon(off ? Icons.location_off_rounded : Icons.location_disabled_rounded),
        title: Text(off ? 'Turn on location'.tr : 'Allow location access'.tr),
        content: Text(off
            ? "Your phone's location is off. Gora needs it to set your pickup and show drivers near you.".tr
            : 'Location access for Gora is turned off. Allow it in Settings to set your pickup automatically.'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.of(d).pop(false), child: Text('Not now'.tr)),
          FilledButton(
            key: const ValueKey('location-explain-open'),
            onPressed: () => Navigator.of(d).pop(true),
            child: Text('Open settings'.tr),
          ),
        ],
      ),
    );
    return go == true;
  }

  static Stream<Position> liveLocation() {
    return Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      ),
    );
  }
}
