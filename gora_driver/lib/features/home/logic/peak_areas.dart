import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

/// One busy ~500 m cell from GET /auth/driver/peak-areas: where many ride
/// requests in the driver's zone came from lately.
class PeakCell {
  final LatLng center;
  final int count;
  /// 0..1 — this cell's count over the busiest cell's.
  final double intensity;
  final double radiusM;
  const PeakCell(this.center, this.count, this.intensity, this.radiusM);
}

class PeakAreas {
  /// 'live' (last 60 min), 'week' (last 7 days at this hour) or 'none'.
  final String window;
  final List<PeakCell> cells;
  const PeakAreas({this.window = 'none', this.cells = const []});
  static const empty = PeakAreas();

  bool get isEmpty => cells.isEmpty;

  /// Null for an error reply (keep showing the last good answer).
  static PeakAreas? fromApi(Map<String, dynamic> res) {
    if (res['error'] != null) return null;
    final out = <PeakCell>[];
    for (final c in (res['cells'] as List?) ?? const []) {
      if (c is! Map) continue;
      final lat = c['lat'], lng = c['lng'];
      if (lat is! num || lng is! num) continue;
      final i = c['intensity'];
      final r = c['radiusM'];
      final n = c['count'];
      out.add(PeakCell(
        LatLng(lat.toDouble(), lng.toDouble()),
        n is num ? n.toInt() : 0,
        i is num ? i.toDouble().clamp(0.0, 1.0) : 0.0,
        r is num && r > 0 ? r.toDouble() : 250,
      ));
    }
    return PeakAreas(window: (res['window'] ?? 'none').toString(), cells: out);
  }
}
