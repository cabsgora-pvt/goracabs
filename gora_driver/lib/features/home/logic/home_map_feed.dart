import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import '../../../services/map_start.dart';
import 'peak_areas.dart';
import 'zone_map.dart';

/// What the home map draws besides the driver: the zone borders and the peak
/// areas, plus where the driver is with respect to the zones.
///
/// The zone map is fetched again every few minutes (the server's refreshSec,
/// 3 min) and whenever the app comes back to the front, so an admin's edit to
/// a border shows without a restart; the peak areas every 2 min (the server
/// caches them as long).
class HomeMapFeed extends ChangeNotifier with WidgetsBindingObserver {
  HomeMapFeed({
    Future<Map<String, dynamic>> Function({double? lat, double? lng})? zoneMapApi,
    Future<Map<String, dynamic>> Function()? peakApi,
  })  : _zoneMapApi = zoneMapApi ?? HomeMapApi.zoneMap,
        _peakApi = peakApi ?? HomeMapApi.peakAreas;

  final Future<Map<String, dynamic>> Function({double? lat, double? lng}) _zoneMapApi;
  final Future<Map<String, dynamic>> Function() _peakApi;

  static const peakEvery = Duration(minutes: 2);

  ZoneMapData? _zoneMap;
  PeakAreas _peaks = PeakAreas.empty;
  LatLng? _position;
  LatLng? _fetchedAt;
  DateTime? _triedHereAt;
  bool _refetchHere = false;
  bool _zoneFailed = false;
  ZoneStatus _status = ZoneStatus.unknown;
  Timer? _zoneTimer, _peakTimer;
  bool _started = false, _disposed = false;
  Future<void>? _zoneInFlight;

  ZoneMapData? get zoneMap => _zoneMap;
  PeakAreas get peaks => _peaks;
  LatLng? get position => _position;
  /// The last zone-map fetch failed (and none has succeeded since).
  bool get zoneFailed => _zoneFailed && _zoneMap == null;
  ZoneStatus get zoneStatus => _status;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    unawaited(refreshZone());
    unawaited(refreshPeaks());
    _peakTimer = Timer.periodic(peakEvery, (_) => refreshPeaks());
  }

  void _scheduleZone() {
    _zoneTimer?.cancel();
    if (_disposed || !_started) return;
    _zoneTimer = Timer(Duration(seconds: _zoneMap?.refreshSec ?? 180), () => refreshZone());
  }

  /// The driver's position (from the home map's live stream).
  void setPosition(LatLng p) {
    _position = p;
    // Only zones near the driver are sent: fetch them around the driver once
    // a fix is known, and again after a long drive (> 15 km) from there. A
    // failed try is not repeated on every fix — at most every 30 s.
    final from = _fetchedAt;
    final far = from == null ||
        Geolocator.distanceBetween(from.latitude, from.longitude, p.latitude, p.longitude) > 15000;
    final last = _triedHereAt;
    if (_started && far && (last == null || DateTime.now().difference(last) > const Duration(seconds: 30))) {
      unawaited(refreshZone());
    }
    _updateStatus();
  }

  void _updateStatus() {
    final s = zoneStatusAt(_position, _zoneMap);
    if (s != _status) {
      _status = s;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> refreshZone() {
    return _zoneInFlight ??= _fetchZone().whenComplete(() {
      _zoneInFlight = null;
      // The first fix came while a fetch without one was on its way: fetch
      // again around the driver now (a parked driver sends no more fixes).
      if (_refetchHere && !_disposed) {
        _refetchHere = false;
        unawaited(refreshZone());
      }
    });
  }

  Future<void> _fetchZone() async {
    final at = _position;
    if (at != null) _triedHereAt = DateTime.now();
    _refetchHere = false;
    try {
      final res = await _zoneMapApi(lat: at?.latitude, lng: at?.longitude);
      if (_disposed) return;
      final m = ZoneMapData.fromApi(res);
      if (m != null) {
        _zoneMap = m;
        _zoneFailed = false;
        // Other maps (a ride's) can start there before GPS answers.
        final own = m.zone;
        if (own != null) MapStart.zoneCentre = MapStart.centreOf(own.polygon);
        _fetchedAt = at;
        if (at == null && _position != null) _refetchHere = true;
      } else {
        _zoneFailed = true;
      }
    } catch (_) {
      if (_disposed) return;
      _zoneFailed = true;
    }
    _scheduleZone();
    _status = zoneStatusAt(_position, _zoneMap);
    notifyListeners();
  }

  Future<void> refreshPeaks() async {
    try {
      final res = await _peakApi();
      if (_disposed) return;
      final p = PeakAreas.fromApi(res);
      if (p != null) {
        _peaks = p;
        notifyListeners();
      }
    } catch (_) {/* keep the last good answer */}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _started) {
      unawaited(refreshZone());
      unawaited(refreshPeaks());
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _zoneTimer?.cancel();
    _peakTimer?.cancel();
    if (_started) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
