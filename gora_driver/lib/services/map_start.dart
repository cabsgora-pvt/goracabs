import 'dart:async';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:google_maps_flutter/google_maps_flutter.dart' show CameraPosition, LatLng;
import 'package:shared_preferences/shared_preferences.dart';

/// The last GPS fix this phone had, kept across app starts, so a map can open
/// where the driver is likely to be before GPS answers.
///
/// The maps used to open in Ahmedabad until the first fix — for a driver in
/// any other city, a jump across the country on every start.
class LastFix {
  LastFix._();

  static const prefsKey = 'last_gps_fix';

  /// A new fix is written at most this often, unless the driver moved more
  /// than [rewriteAfterM] (a live stream delivers one every few metres).
  static const rewriteEvery = Duration(minutes: 2);
  static const rewriteAfterM = 500.0;

  static LatLng? _current;
  static bool _loaded = false;
  static Future<LatLng?>? _loading;
  static LatLng? _written;
  static DateTime? _writtenAt;

  /// The newest fix known: this session's, else the stored one once [load]ed.
  static LatLng? get current => _current;

  /// Reads the stored fix (once). Called before the first frame, and again by
  /// a map that opens before it finished.
  static Future<LatLng?> load() {
    if (_loaded) return Future.value(_current);
    return _loading ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final stored = parse(prefs.getString(prefsKey));
        // A fix from this session (taken while loading) is newer.
        _current ??= stored;
      } catch (_) {/* no storage: the map falls back to the zone / India */}
      _loaded = true;
      _loading = null;
      return _current;
    }();
  }

  /// Remembers a real fix ([now] for tests). Never throws.
  static Future<void> remember(double lat, double lng, {DateTime? now}) async {
    if (!isUsable(lat, lng)) return;
    final p = LatLng(lat, lng);
    _current = p;
    final t = now ?? DateTime.now();
    final prev = _written, at = _writtenAt;
    if (prev != null && at != null && t.difference(at) < rewriteEvery &&
        Geolocator.distanceBetween(prev.latitude, prev.longitude, lat, lng) < rewriteAfterM) {
      return;
    }
    _written = p;
    _writtenAt = t;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, '${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}');
    } catch (_) {}
  }

  /// "23.022500,72.571400" → the point; anything else → null.
  static LatLng? parse(String? s) {
    final parts = (s ?? '').split(',');
    if (parts.length != 2) return null;
    final lat = double.tryParse(parts[0].trim()), lng = double.tryParse(parts[1].trim());
    if (lat == null || lng == null || !isUsable(lat, lng)) return null;
    return LatLng(lat, lng);
  }

  /// On the globe and not the 0,0 a failed fix reports.
  static bool isUsable(double lat, double lng) =>
      lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180 && !(lat == 0 && lng == 0);

  @visibleForTesting
  static void resetForTest() {
    _current = null;
    _loaded = false;
    _loading = null;
    _written = null;
    _writtenAt = null;
  }
}

/// Where a map's camera starts before GPS answers:
///  1. the last fix this phone had ([LastFix]), close in;
///  2. else the centre of the driver's zone, when the app has its border
///     (the home zone map);
///  3. else all of India.
/// Never a made-up city.
class MapStart {
  MapStart._();

  static const india = LatLng(22.0, 79.0);
  static const indiaZoom = 4.5;
  static const zoneZoom = 11.0;
  static const fixZoom = 15.0;

  /// The centre of the driver's own zone from the last zone-map answer this
  /// session (set by HomeMapFeed), for maps that have no zone at hand.
  static LatLng? zoneCentre;

  static CameraPosition initial({List<LatLng>? zone, double zoom = fixZoom}) {
    final last = LastFix.current;
    if (last != null) return CameraPosition(target: last, zoom: zoom);
    final c = (zone == null ? null : centreOf(zone)) ?? zoneCentre;
    if (c != null) return CameraPosition(target: c, zoom: zoneZoom);
    return const CameraPosition(target: india, zoom: indiaZoom);
  }

  /// The middle of a zone's border (its bounding box), or null for none.
  static LatLng? centreOf(List<LatLng> pts) {
    if (pts.isEmpty) return null;
    var minLat = pts.first.latitude, maxLat = minLat, minLng = pts.first.longitude, maxLng = minLng;
    for (final p in pts) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    return LatLng((minLat + maxLat) / 2, (minLng + maxLng) / 2);
  }
}
