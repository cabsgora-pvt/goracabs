import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'package:customer_app/utils/polyline_utils.dart';

// cameraToFit: the camera that frames a trip in the part of the map left open
// (the parcel route view builds its map with it, so no fit waits on the map).

/// Where [p] lands, in logical pixels from the centre of the view, under [cam].
Offset _onScreen(LatLng p, CameraPosition cam) {
  double x(double lng) => (lng + 180) / 360;
  double y(double lat) {
    final s = math.sin(lat * math.pi / 180);
    return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
  }
  final scale = 256 * math.pow(2, cam.zoom);
  return Offset((x(p.longitude) - x(cam.target.longitude)) * scale, (y(p.latitude) - y(cam.target.latitude)) * scale);
}

void main() {
  const junction = LatLng(22.3127, 70.8030), raceCourse = LatLng(22.3005, 70.7984);

  test('every point inside the view, the margin kept clear', () {
    const view = Size(411, 210);
    final pts = [junction, raceCourse, const LatLng(22.3060, 70.7950), const LatLng(22.3150, 70.8061)];
    final cam = cameraToFit(pts, view, margin: 36)!;
    for (final p in pts) {
      final o = _onScreen(p, cam);
      expect(o.dx.abs(), lessThanOrEqualTo(view.width / 2 - 36 + 0.01), reason: '$p x');
      expect(o.dy.abs(), lessThanOrEqualTo(view.height / 2 - 36 + 0.01), reason: '$p y');
    }
  });

  test('as close as it fits: one step in and a point leaves the view', () {
    const view = Size(411, 210);
    final cam = cameraToFit([junction, raceCourse], view, margin: 36)!;
    final closer = CameraPosition(target: cam.target, zoom: cam.zoom + 0.1);
    final out = [junction, raceCourse].any((p) {
      final o = _onScreen(p, closer);
      return o.dx.abs() > view.width / 2 - 36 || o.dy.abs() > view.height / 2 - 36;
    });
    expect(out, isTrue);
    expect(cam.zoom, inInclusiveRange(13, 17), reason: 'a 1.7 km trip is a street-level view');
  });

  test('one point: centred at the closest zoom; a long trip zooms out', () {
    final one = cameraToFit([junction], const Size(400, 300))!;
    expect(one.target.latitude, closeTo(junction.latitude, 1e-9));
    expect(one.target.longitude, closeTo(junction.longitude, 1e-9));
    expect(one.zoom, 17);
    final far = cameraToFit([junction, const LatLng(23.0225, 72.5714)], const Size(400, 300))!;
    expect(far.zoom, lessThan(10));
  });

  test('a view above the middle of the map (a sheet below): the points land in that view', () {
    const view = Size(411, 240);
    const centre = Offset(0, -150); // the open band's middle, 150 px above the map's
    final pts = [junction, raceCourse];
    final cam = cameraToFit(pts, view, margin: 36, viewCentre: centre)!;
    final plain = cameraToFit(pts, view, margin: 36)!;
    expect(cam.zoom, plain.zoom, reason: 'the same fit, only moved');
    expect(cam.target.latitude, lessThan(plain.target.latitude), reason: 'the camera looks further south');
    for (final p in pts) {
      final o = _onScreen(p, cam) - centre;
      expect(o.dx.abs(), lessThanOrEqualTo(view.width / 2 - 36 + 0.01), reason: '$p x');
      expect(o.dy.abs(), lessThanOrEqualTo(view.height / 2 - 36 + 0.01), reason: '$p y');
    }
  });

  test('no points or no room: null', () {
    expect(cameraToFit(const [], const Size(400, 300)), isNull);
    expect(cameraToFit([junction], const Size(400, 0)), isNull);
    expect(cameraToFit([junction], const Size(0, -20)), isNull);
  });
}
