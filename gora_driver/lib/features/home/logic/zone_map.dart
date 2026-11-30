import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import '../../../services/driver_api_service.dart';

/// One active zone as drawn on the home map.
class ZoneShape {
  final String id;
  final String name;
  final List<LatLng> polygon;
  const ZoneShape(this.id, this.name, this.polygon);

  static ZoneShape? fromApi(Object? raw) {
    if (raw is! Map) return null;
    final pts = <LatLng>[];
    for (final p in (raw['polygon'] as List?) ?? const []) {
      if (p is! Map) continue;
      final lat = p['lat'], lng = p['lng'];
      if (lat is num && lng is num) pts.add(LatLng(lat.toDouble(), lng.toDouble()));
    }
    if (pts.length < 3) return null;
    return ZoneShape((raw['id'] ?? '').toString(), (raw['name'] ?? '').toString(), pts);
  }
}

/// GET /auth/driver/zone-map: the driver's own zone and the active zones near
/// them. Fetched again every few minutes, so an admin's edit to a border shows.
class ZoneMapData {
  /// The driver's own zone; null when they have none, or it is switched off
  /// ([zoneMissing]) or has no border yet.
  final ZoneShape? zone;
  final bool zoneMissing;
  final String zoneName;
  final List<ZoneShape> neighbours;
  final int refreshSec;
  const ZoneMapData({this.zone, this.zoneMissing = false, this.zoneName = '', this.neighbours = const [], this.refreshSec = 180});

  /// Null for an error reply.
  static ZoneMapData? fromApi(Map<String, dynamic> res) {
    if (res['error'] != null) return null;
    final ns = <ZoneShape>[];
    for (final n in (res['neighbours'] as List?) ?? const []) {
      final z = ZoneShape.fromApi(n);
      if (z != null) ns.add(z);
    }
    final rs = res['refreshSec'];
    return ZoneMapData(
      zone: ZoneShape.fromApi(res['zone']),
      zoneMissing: res['zoneMissing'] == true,
      zoneName: (res['zoneName'] ?? '').toString(),
      neighbours: ns,
      refreshSec: rs is num && rs >= 30 ? rs.toInt() : 180,
    );
  }

  /// Every active zone in this answer, own zone first.
  List<ZoneShape> get active => [if (zone != null) zone!, ...neighbours];
}

/// Ray casting, the same rule as the server's lib/geo.ts pointInPolygon.
bool pointInPolygon(LatLng p, List<LatLng> poly) {
  if (poly.length < 3) return false;
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final xi = poly[i].longitude, yi = poly[i].latitude;
    final xj = poly[j].longitude, yj = poly[j].latitude;
    final crosses = (yi > p.latitude) != (yj > p.latitude) &&
        p.longitude < (xj - xi) * (p.latitude - yi) / (yj - yi) + xi;
    if (crosses) inside = !inside;
  }
  return inside;
}

enum ZoneWhere {
  /// No position yet, or the zone map has not loaded.
  unknown,
  /// Inside the driver's own zone.
  ownZone,
  /// Inside another active zone (no requests come from there unless the zone
  /// follows the driver).
  otherZone,
  /// Outside every active zone: no ride service here.
  outside,
}

class ZoneStatus {
  final ZoneWhere where;
  /// The zone the driver is standing in (own or other).
  final ZoneShape? here;
  const ZoneStatus(this.where, [this.here]);
  static const unknown = ZoneStatus(ZoneWhere.unknown);

  bool get isOutside => where == ZoneWhere.outside;

  @override
  bool operator ==(Object other) => other is ZoneStatus && other.where == where && other.here?.id == here?.id;
  @override
  int get hashCode => Object.hash(where, here?.id);
}

/// Where [pos] is with respect to the zones in [map].
ZoneStatus zoneStatusAt(LatLng? pos, ZoneMapData? map) {
  if (pos == null || map == null) return ZoneStatus.unknown;
  final own = map.zone;
  if (own != null && pointInPolygon(pos, own.polygon)) return ZoneStatus(ZoneWhere.ownZone, own);
  for (final z in map.neighbours) {
    if (pointInPolygon(pos, z.polygon)) return ZoneStatus(ZoneWhere.otherZone, z);
  }
  return const ZoneStatus(ZoneWhere.outside);
}

/// The home map's calls to the server.
class HomeMapApi {
  static Future<Map<String, dynamic>> zoneMap({double? lat, double? lng}) => DriverApiService.get(
      lat != null && lng != null
          ? '/auth/driver/zone-map?lat=${lat.toStringAsFixed(6)}&lng=${lng.toStringAsFixed(6)}'
          : '/auth/driver/zone-map');

  static Future<Map<String, dynamic>> peakAreas() => DriverApiService.get('/auth/driver/peak-areas');
}
