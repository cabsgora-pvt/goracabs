import 'package:flutter/foundation.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where a map opens before the phone's GPS answers: the last fix this phone
/// had (kept across restarts), else all of India — never a made-up city (the
/// pickers used to open in Ahmedabad for a rider anywhere in the country).
class MapStart {
  static const india = LatLng(22.0, 79.0);
  static const _key = 'last_gps_fix';
  static LatLng? _last;

  /// The last known fix, or the middle of India.
  static LatLng get point => _last ?? india;

  /// A real fix is known (zoom in), or only India (zoom out).
  static bool get known => _last != null;

  /// Zoom for [point]: [near] with a real fix, else all of India.
  static double zoom(double near) => known ? near : 4.5;

  static bool _valid(double lat, double lng) =>
      lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180 && !(lat == 0 && lng == 0);

  /// Reads the saved fix (main(), before the first screen). Never throws.
  static Future<void> load() async {
    try {
      final s = (await SharedPreferences.getInstance()).getString(_key);
      final parts = (s ?? '').split(',');
      if (parts.length == 2) {
        final lat = double.tryParse(parts[0]), lng = double.tryParse(parts[1]);
        if (lat != null && lng != null && _valid(lat, lng)) _last = LatLng(lat, lng);
      }
    } catch (_) {}
  }

  /// Keeps a real GPS fix for the next map (and the next app start).
  static void remember(double lat, double lng) {
    if (!_valid(lat, lng)) return;
    _last = LatLng(lat, lng);
    SharedPreferences.getInstance()
        .then((p) => p.setString(_key, '${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}'))
        .catchError((_) => false);
  }

  @visibleForTesting
  static void reset() => _last = null;
}
