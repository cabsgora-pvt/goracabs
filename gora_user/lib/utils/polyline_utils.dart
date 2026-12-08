import 'dart:math' as math;
import 'package:flutter/widgets.dart' show Offset, Size;
import 'package:google_maps_flutter/google_maps_flutter.dart';

// Decodes an encoded Google polyline string into a list of LatLng points.
// Reference: https://developers.google.com/maps/documentation/utilities/polylinealgorithm
List<LatLng> decodePolyline(String encoded) {
  final points = <LatLng>[];
  int index = 0, lat = 0, lng = 0;
  while (index < encoded.length) {
    int b, shift = 0, result = 0;
    do {
      b = encoded.codeUnitAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    final dlat = ((result & 1) != 0) ? ~(result >> 1) : (result >> 1);
    lat += dlat;
    shift = 0; result = 0;
    do {
      b = encoded.codeUnitAt(index++) - 63;
      result |= (b & 0x1f) << shift;
      shift += 5;
    } while (b >= 0x20);
    final dlng = ((result & 1) != 0) ? ~(result >> 1) : (result >> 1);
    lng += dlng;
    points.add(LatLng(lat / 1e5, lng / 1e5));
  }
  return points;
}

// Build LatLngBounds covering a list of points (skip empty)
LatLngBounds? boundsFromPoints(List<LatLng> pts) {
  if (pts.isEmpty) return null;
  double minLat = pts.first.latitude, maxLat = pts.first.latitude;
  double minLng = pts.first.longitude, maxLng = pts.first.longitude;
  for (final p in pts) {
    if (p.latitude  < minLat) minLat = p.latitude;
    if (p.latitude  > maxLat) maxLat = p.latitude;
    if (p.longitude < minLng) minLng = p.longitude;
    if (p.longitude > maxLng) maxLng = p.longitude;
  }
  return LatLngBounds(
    southwest: LatLng(minLat, minLng),
    northeast: LatLng(maxLat, maxLng),
  );
}

/// Total length of a polyline in metres.
///
/// Used for trip progress. The route is re-fetched from the driver's CURRENT
/// position on every refresh, so the live polyline's length is exactly the
/// distance still to travel — which makes progress
/// `1 - (currentLength / lengthWhenThisLegStarted)`.
double polylineLengthMeters(List<LatLng> pts) {
  if (pts.length < 2) return 0;
  const r = 6371000.0;
  double total = 0;
  for (var i = 0; i < pts.length - 1; i++) {
    final a = pts[i], b = pts[i + 1];
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLng = (b.longitude - a.longitude) * math.pi / 180;
    final la1 = a.latitude * math.pi / 180;
    final la2 = b.latitude * math.pi / 180;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.sin(dLng / 2) * math.sin(dLng / 2) * math.cos(la1) * math.cos(la2);
    total += r * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  }
  return total;
}

/// The camera that shows every one of [pts] inside a [view] of that many
/// logical pixels, [margin] kept clear on each side (Web Mercator, 256 px
/// tiles). Worked out here rather than with `CameraUpdate.newLatLngBounds`,
/// which fails while the map has no size yet — the first frames of a map
/// that has just been built. Null for no points or no room.
///
/// [viewCentre]: where the middle of [view] is from the middle of the whole
/// map, in logical pixels (negative dy: above it) — for a view that is only
/// the part of the map a sheet leaves open.
CameraPosition? cameraToFit(List<LatLng> pts, Size view,
    {double margin = 40, double maxZoom = 17, Offset viewCentre = Offset.zero}) {
  if (pts.isEmpty || view.width <= 0 || view.height <= 0) return null;
  // 0..1 across the world map: x from the antimeridian, y from the north.
  double yOf(double lat) {
    final s = math.sin(lat.clamp(-85.0, 85.0) * math.pi / 180);
    return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
  }
  var minX = double.infinity, maxX = -double.infinity, minY = double.infinity, maxY = -double.infinity;
  for (final p in pts) {
    final x = (p.longitude + 180) / 360, y = yOf(p.latitude);
    minX = math.min(minX, x); maxX = math.max(maxX, x);
    minY = math.min(minY, y); maxY = math.max(maxY, y);
  }
  final w = math.max(1.0, view.width - 2 * margin), h = math.max(1.0, view.height - 2 * margin);
  double log2(double v) => math.log(v) / math.ln2;
  var zoom = maxZoom;
  if (maxX > minX) zoom = math.min(zoom, log2(w / (256 * (maxX - minX))));
  if (maxY > minY) zoom = math.min(zoom, log2(h / (256 * (maxY - minY))));
  zoom = zoom.clamp(2.0, maxZoom);
  // The map's centre sits [viewCentre] away from the points' middle.
  final scale = 256 * math.pow(2, zoom);
  final cx = (minX + maxX) / 2 - viewCentre.dx / scale, cy = (minY + maxY) / 2 - viewCentre.dy / scale;
  final lat = 90 - 360 * math.atan(math.exp((cy - 0.5) * 2 * math.pi)) / math.pi;
  return CameraPosition(target: LatLng(lat, cx * 360 - 180), zoom: zoom);
}
