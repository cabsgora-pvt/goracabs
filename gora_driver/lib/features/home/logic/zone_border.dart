import 'dart:math' as math;

import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;

import 'zone_map.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The zone border as a jagged line (the honeycomb edge ride apps draw round
// their zones). The teeth sit ON the admin's border: points every `step`
// metres along it, pushed alternately to one side and the other by
// step × tan 30° ÷ 2, so they meet at 120° and the line never strays more
// than that (≈ 0.29 × step) from the real border — a driver near the edge is
// not shown inside a zone they are outside.
// ─────────────────────────────────────────────────────────────────────────────

/// Metres per degree of latitude.
const _mLat = 110574.0;

/// Below this many teeth the border is drawn plain (a tiny zone would turn
/// into a star).
const zigzagMinTeeth = 12;

/// The tooth step for a zone of [areaM2]: about a 35th of its width, kept
/// between 150 m and 800 m (a city zone ≈ 600 m: teeth reach ≈ 170 m).
double zigzagStepFor(double areaM2) => (math.sqrt(areaM2) / 35).clamp(150.0, 800.0).toDouble();

/// How far a tooth reaches from the real border for [step] metres.
double zigzagReach(double step) => step * math.tan(math.pi / 6) / 2;

/// [polygon] (open or closed) as a closed jagged ring. [stepM] fixes the
/// tooth step (else [zigzagStepFor] the zone's area). A zone too small for
/// [zigzagMinTeeth] teeth comes back as its plain closed ring; fewer than 3
/// distinct points, empty.
List<LatLng> zigzagRing(List<LatLng> polygon, {double? stepM}) {
  final pts = [...polygon];
  if (pts.length > 1 && pts.first == pts.last) pts.removeLast();
  if (pts.length < 3) return const [];
  // Local metres round the zone's middle (flat-earth is fine at city size).
  var lat0 = 0.0, lng0 = 0.0;
  for (final p in pts) {
    lat0 += p.latitude;
    lng0 += p.longitude;
  }
  lat0 /= pts.length;
  lng0 /= pts.length;
  final mLng = 111320.0 * math.cos(lat0 * math.pi / 180);
  final xs = [for (final p in pts) (p.longitude - lng0) * mLng];
  final ys = [for (final p in pts) (p.latitude - lat0) * _mLat];
  final n = pts.length;

  var perimeter = 0.0, twiceArea = 0.0;
  final segLen = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final j = (i + 1) % n;
    segLen[i] = math.sqrt(math.pow(xs[j] - xs[i], 2) + math.pow(ys[j] - ys[i], 2));
    perimeter += segLen[i];
    twiceArea += xs[i] * ys[j] - xs[j] * ys[i];
  }
  final plain = [...pts, pts.first];
  if (perimeter <= 0) return plain;
  final step0 = stepM ?? zigzagStepFor(twiceArea.abs() / 2);
  var teeth = (perimeter / step0).round();
  if (teeth.isOdd) teeth++; // even: the last tooth meets the first
  if (teeth < zigzagMinTeeth) return plain;
  final step = perimeter / teeth;
  final reach = zigzagReach(step);

  LatLng back(double x, double y) => LatLng(lat0 + y / _mLat, lng0 + x / mLng);
  final out = <LatLng>[];
  var seg = 0, segStart = 0.0;
  for (var k = 0; k < teeth; k++) {
    final t = k * step;
    while (seg < n - 1 && t > segStart + segLen[seg]) {
      segStart += segLen[seg];
      seg++;
    }
    final len = segLen[seg];
    final j = (seg + 1) % n;
    final dx = len > 0 ? (xs[j] - xs[seg]) / len : 0.0;
    final dy = len > 0 ? (ys[j] - ys[seg]) / len : 0.0;
    final along = (t - segStart).clamp(0.0, len);
    final side = k.isEven ? reach : -reach;
    out.add(back(xs[seg] + dx * along - dy * side, ys[seg] + dy * along + dx * side));
  }
  out.add(out.first);
  return out;
}

final _rings = Expando<List<LatLng>>('zone border');

/// [zone]'s jagged border, worked out once per zone shape (the feed brings a
/// new one when the admin edits the border).
List<LatLng> zoneBorderRing(ZoneShape zone) => _rings[zone] ??= zigzagRing(zone.polygon);
