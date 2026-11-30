import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/utils/map_start.dart';

// Maps open where the rider is: the last GPS fix, kept across restarts — or
// all of India, never a made-up city (the pickers used to open in Ahmedabad).
void main() {
  setUp(() {
    MapStart.reset();
    SharedPreferences.setMockInitialValues({});
  });

  test('no fix yet: the middle of India, zoomed out', () {
    expect(MapStart.point, const LatLng(22.0, 79.0));
    expect(MapStart.known, isFalse);
    expect(MapStart.zoom(14), 4.5);
  });

  test('a real fix is remembered (and zooms in); junk is ignored', () async {
    MapStart.remember(0, 0);
    MapStart.remember(double.nan, 70);
    MapStart.remember(95, 70);
    expect(MapStart.known, isFalse);
    MapStart.remember(22.2916, 70.7932);
    expect(MapStart.point, const LatLng(22.2916, 70.7932));
    expect(MapStart.zoom(14), 14);
    await Future<void>.delayed(Duration.zero);
    expect((await SharedPreferences.getInstance()).getString('last_gps_fix'), '22.291600,70.793200');
  });

  test('the next app start reads it back before the first map', () async {
    SharedPreferences.setMockInitialValues({'last_gps_fix': '26.238900,73.024300'});
    await MapStart.load();
    expect(MapStart.point, const LatLng(26.2389, 73.0243));
    SharedPreferences.setMockInitialValues({'last_gps_fix': 'junk'});
    MapStart.reset();
    await MapStart.load();
    expect(MapStart.known, isFalse);
  });

  test('no screen falls back to Ahmedabad any more', () {
    final hits = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      if (f.readAsStringSync().contains('23.0225')) hits.add(f.path);
    }
    expect(hits, isEmpty);
  });
}
