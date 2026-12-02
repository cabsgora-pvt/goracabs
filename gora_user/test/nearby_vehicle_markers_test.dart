import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 7 — nearby online drivers as Rapido / Uber style vehicle icons:
//  * a small top-view icon per vehicle kind (bike / auto / car / cargo), drawn
//    crisp at a fixed logical size and centred so it turns about itself;
//  * turned to the driver's heading, gliding between polls;
//  * every type until the rider picks one, then only that type;
//  * still on the map on the confirm step, and on the ride screen until a
//    driver is assigned.
// ─────────────────────────────────────────────────────────────────────────────

const _pickup = LatLng(23.0225, 72.5714);
const _drop = LatLng(23.0732, 72.6208);

final _drivers = <Map<String, dynamic>>[
  {'id': 'b1', 'lat': 23.0231, 'lng': 72.5722, 'heading': 40, 'vehicleType': 'Bike'},
  {'id': 'a1', 'lat': 23.0219, 'lng': 72.5701, 'heading': 180, 'vehicleType': 'Auto'},
  {'id': 'c1', 'lat': 23.0240, 'lng': 72.5730, 'heading': 270, 'vehicleType': 'Cab'},
];

/// Server stand-in. Nearby drivers come back WITHOUT the server's own type
/// filter, so the screen's own filter is what is tested on the map; the query
/// it sends is checked separately.
class NearbyServer {
  final requests = <http.Request>[];
  Map<String, dynamic> ride = {};

  List<Uri> get nearbyQueries =>
      requests.where((r) => r.url.path.endsWith('/rides/nearby-drivers')).map((r) => r.url).toList();

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        http.Response json(Object o) => http.Response(jsonEncode(o), 200);
        if (p.endsWith('/rides/nearby-drivers')) return json({'drivers': _drivers});
        if (p.endsWith('/fare/estimate')) {
          return json({
            'available': true,
            'distance': 8.1,
            'duration': 22,
            'vehicles': [
              {'name': 'Bike', 'fare': 120, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q-bike'},
              {'name': 'Auto', 'fare': 160, 'etaMin': 4, 'capacity': 3, 'quoteToken': 'q-auto'},
              {'name': 'Cab', 'fare': 240, 'etaMin': 5, 'capacity': 4, 'quoteToken': 'q-cab'},
            ],
          });
        }
        if (p.endsWith('/directions')) return json({'polyline': '_p~iF~ps|U_ulLnnqC', 'durationMin': 20, 'distanceKm': 8});
        if (p.endsWith('/driver-location')) {
          return json({'status': ride['status'], 'driver': ride['status'] == 'pending' ? null : {'lat': 23.03, 'lng': 72.58}});
        }
        if (p.endsWith('/rides/ride-n')) return json(ride);
        return json({});
      });
}

late NearbyServer server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

Future<void> advance(WidgetTester tester, Duration d) async {
  for (var i = 0; i < d.inMilliseconds ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Set<String> vehicleIds(WidgetTester tester) => tester
    .widget<GoogleMap>(find.byType(GoogleMap).first)
    .markers
    .map((m) => m.markerId.value)
    .where((id) => id.startsWith('veh_'))
    .toSet();

/// The non-transparent box of a PNG (decoded with real async).
Future<Rect> opaqueBox(WidgetTester tester, Uint8List png) async {
  return (await tester.runAsync(() async {
    final codec = await ui.instantiateImageCodec(png);
    final img = (await codec.getNextFrame()).image;
    final data = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    var minX = img.width, minY = img.height, maxX = -1, maxY = -1;
    for (var y = 0; y < img.height; y++) {
      for (var x = 0; x < img.width; x++) {
        if (data.getUint8((y * img.width + x) * 4 + 3) > 128) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    return Rect.fromLTRB(minX.toDouble(), minY.toDouble(), maxX + 1.0, maxY + 1.0);
  }))!;
}

int pngWidth(Uint8List png) => ByteData.sublistView(png).getUint32(16);

Future<void> warmIcons(WidgetTester tester) async {
  for (final t in ['Bike', 'Auto', 'Cab']) {
    await tester.runAsync(() => VehicleMarkers.descriptorFor(t));
  }
}

void main() {
  setUp(() {
    server = NearbyServer();
    SharedPreferences.setMockInitialValues({'token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });

  group('the icon', () {
    test('its kind follows the vehicle type name', () {
      expect(VehicleMarkers.kindFor('Bike'), VehicleKind.bike);
      expect(VehicleMarkers.kindFor('Bike Lite'), VehicleKind.bike);
      expect(VehicleMarkers.kindFor('Scooty'), VehicleKind.bike);
      expect(VehicleMarkers.kindFor('Auto'), VehicleKind.auto);
      expect(VehicleMarkers.kindFor('E-Rickshaw'), VehicleKind.auto);
      expect(VehicleMarkers.kindFor('EV Auto'), VehicleKind.auto);
      expect(VehicleMarkers.kindFor('Cab'), VehicleKind.car);
      expect(VehicleMarkers.kindFor('Prime Sedan'), VehicleKind.car);
      expect(VehicleMarkers.kindFor('Prime SUV'), VehicleKind.car);
      expect(VehicleMarkers.kindFor('Mini Truck'), VehicleKind.cargo);
      expect(VehicleMarkers.kindFor(''), VehicleKind.car);
    });

    testWidgets('is given to the map at a fixed logical size, drawn at 4x', (tester) async {
      final d = await tester.runAsync(() => VehicleMarkers.descriptorFor('Cab'));
      expect(d, isA<BytesMapBitmap>(), reason: 'not the raw asset bytes at whatever pixel size');
      expect((d! as BytesMapBitmap).width, VehicleMarkers.size);
      final png = (await tester.runAsync(() => VehicleMarkers.renderSprite('Cab')))!;
      expect(pngWidth(png), (VehicleMarkers.size * VehicleMarkers.supersample).round());
    });

    testWidgets('is cropped to the vehicle and centred, so it turns about itself', (tester) async {
      final px = VehicleMarkers.size * VehicleMarkers.supersample;
      for (final t in ['Cab', 'Bike', 'Auto']) {
        final box = await opaqueBox(tester, (await tester.runAsync(() => VehicleMarkers.renderSprite(t)))!);
        expect((box.center.dx - px / 2).abs(), lessThan(px * 0.03), reason: '$t centred across');
        expect((box.center.dy - px / 2).abs(), lessThan(px * 0.03), reason: '$t centred down');
      }
      // The old marker was the whole 500 px square, the car a strip in its
      // middle: now the car's length takes most of the icon.
      final car = await opaqueBox(tester, (await tester.runAsync(() => VehicleMarkers.renderSprite('Cab')))!);
      expect(car.height, greaterThan(px * 0.85));
      // …and a bike is drawn smaller than a car, as on Rapido.
      final bike = await opaqueBox(tester, (await tester.runAsync(() => VehicleMarkers.renderSprite('Bike')))!);
      expect(bike.height, lessThan(car.height));
    });
  });

  group('the fleet', () {
    late AmbientVehicleFleet fleet;
    // Disposed at the end of each test body: a glide still running when the
    // body ends fails the test.
    Future<void> start(WidgetTester tester) async {
      await warmIcons(tester);
      fleet = AmbientVehicleFleet(vsync: const TestVSync(), duration: const Duration(seconds: 4));
    }

    Marker one(String id) => fleet.markers.firstWhere((m) => m.markerId.value == 'veh_$id');

    testWidgets('each vehicle points the way its driver is heading, as a flat icon', (tester) async {
      await start(tester);
      await fleet.update(_drivers);
      expect(one('b1').rotation, 40);
      expect(one('a1').rotation, 180);
      expect(one('c1').rotation, 270);
      expect(one('b1').flat, isTrue, reason: 'turns with the map, lies on the road');
      expect(one('b1').anchor, const Offset(0.5, 0.5));
      // Its own kind's icon.
      expect(identical(one('a1').icon, await tester.runAsync(() => VehicleMarkers.descriptorFor('Auto'))), isTrue);
      fleet.dispose();
    });

    testWidgets('glides between polls at a steady pace instead of jumping', (tester) async {
      await start(tester);
      await fleet.update([{'id': 'b1', 'lat': 23.0000, 'lng': 72.0000, 'vehicleType': 'Bike'}]);
      await fleet.update([{'id': 'b1', 'lat': 23.0040, 'lng': 72.0000, 'vehicleType': 'Bike'}]);
      expect(one('b1').position.latitude, closeTo(23.0000, 1e-6), reason: 'starts where it was drawn');
      await tester.pump(); // the glide's first frame
      await tester.pump(const Duration(seconds: 2));
      expect(one('b1').position.latitude, closeTo(23.0020, 1e-5), reason: 'half way at half time (linear)');
      expect(one('b1').rotation, closeTo(0, 1), reason: 'no heading sent: points the way it moves (north)');
      await tester.pump(const Duration(seconds: 2));
      expect(one('b1').position.latitude, closeTo(23.0040, 1e-6));
      fleet.dispose();
    });

    testWidgets('a parked vehicle with no heading keeps its bearing (no spin to north)', (tester) async {
      await start(tester);
      await fleet.update([{'id': 'c1', 'lat': 23.01, 'lng': 72.01, 'heading': 120, 'vehicleType': 'Cab'}]);
      await fleet.update([{'id': 'c1', 'lat': 23.01, 'lng': 72.01, 'heading': 0, 'vehicleType': 'Cab'}]);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(one('c1').rotation, closeTo(120, 0.5));
      fleet.dispose();
    });

    testWidgets('a jump across town is placed, not driven across the map', (tester) async {
      await start(tester);
      await fleet.update([{'id': 'c1', 'lat': 23.00, 'lng': 72.00, 'vehicleType': 'Cab'}]);
      await fleet.update([{'id': 'c1', 'lat': 23.05, 'lng': 72.00, 'vehicleType': 'Cab'}]);
      expect(one('c1').position.latitude, closeTo(23.05, 1e-6));
      fleet.dispose();
    });

    testWidgets('onlyType shows just that type, at once; null shows all again', (tester) async {
      await start(tester);
      await fleet.update(_drivers);
      expect(fleet.markers, hasLength(3));
      fleet.onlyType = 'Bike';
      expect(fleet.markers.map((m) => m.markerId.value), ['veh_b1']);
      expect(fleet.listenable.value.map((m) => m.markerId.value), ['veh_b1'], reason: 'published to the map now');
      fleet.onlyType = ' bike ';
      expect(fleet.markers, hasLength(1), reason: 'case and spacing aside');
      fleet.onlyType = null;
      expect(fleet.markers, hasLength(3));
      fleet.dispose();
    });

    testWidgets('positions sent as text are read, junk ones skipped', (tester) async {
      await start(tester);
      await fleet.update([
        {'id': 'x', 'lat': '23.02', 'lng': '72.57', 'heading': '90', 'vehicleType': 'Cab'},
        {'id': 'y', 'lat': null, 'lng': 72.57, 'vehicleType': 'Cab'},
        {'id': 'z', 'lat': 123.0, 'lng': 72.57, 'vehicleType': 'Cab'},
      ]);
      expect(fleet.markers.map((m) => m.markerId.value), ['veh_x']);
      expect(one('x').rotation, 90);
      fleet.dispose();
    });
  });

  group('taxi booking map', () {
    Widget app() => MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: TaxiBookingScreen(
              fromLocation: 'Navrangpura, Ahmedabad', toLocation: 'Bodakdev, Ahmedabad',
              initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude,
              initialDropLat: _drop.latitude, initialDropLng: _drop.longitude,
            ),
          ),
        );

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await warmIcons(tester);
      await act(() async {
        await tester.pumpWidget(app());
        await advance(tester, const Duration(seconds: 1));
      });
    }

    Future<void> teardown(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('every type before a pick, then only the picked type — on the list and the confirm step', (tester) async {
      await open(tester);
      // Straight away (not after the first 5 s poll), every type, unfiltered.
      expect(vehicleIds(tester), {'veh_b1', 'veh_a1', 'veh_c1'});
      expect(server.nearbyQueries.first.queryParameters.containsKey('vehicleType'), isFalse);
      expect(server.nearbyQueries.first.queryParameters['service'], 'taxi');

      await act(() async {
        await tester.tap(find.text('Bike'));
        await tester.pump(const Duration(milliseconds: 100));
      });
      // At once: only bikes (the server here ignores the filter).
      expect(vehicleIds(tester), {'veh_b1'});
      await act(() => advance(tester, const Duration(milliseconds: 600)));
      expect(server.nearbyQueries.last.queryParameters['vehicleType'], 'Bike');
      expect(vehicleIds(tester), {'veh_b1'});

      // The confirm step keeps the layer and its polls.
      await act(() async {
        await tester.tap(find.text('Choose Bike'));
        await advance(tester, const Duration(milliseconds: 600));
      });
      expect(find.text('Confirm pickup'), findsOneWidget);
      final before = server.nearbyQueries.length;
      await act(() => advance(tester, const Duration(seconds: 6)));
      expect(server.nearbyQueries.length, greaterThan(before), reason: 'still polled on the confirm step');
      expect(server.nearbyQueries.last.queryParameters['vehicleType'], 'Bike');
      expect(vehicleIds(tester), {'veh_b1'});

      // Another type: the map follows.
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('confirm-change-vehicle')));
        await advance(tester, const Duration(milliseconds: 400));
        await tester.tap(find.text('Auto'));
        await advance(tester, const Duration(milliseconds: 400));
      });
      expect(vehicleIds(tester), {'veh_a1'});
      await teardown(tester);
    });

    testWidgets('a home tile pick narrows the map once the real type name is known', (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await warmIcons(tester);
      await act(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: TaxiBookingScreen(
              fromLocation: 'Navrangpura', toLocation: 'Bodakdev', preselectedVehicle: 'Cab Economy',
              initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude,
              initialDropLat: _drop.latitude, initialDropLng: _drop.longitude,
            ),
          ),
        ));
        await advance(tester, const Duration(seconds: 1));
      });
      // "Cab Economy" (the tile) became the admin's "Cab".
      expect(find.text('Choose Cab'), findsOneWidget);
      expect(vehicleIds(tester), {'veh_c1'});
      expect(server.nearbyQueries.last.queryParameters['vehicleType'], 'Cab');
      await teardown(tester);
    });
  });

  group('live ride screen', () {
    Map<String, dynamic> ride(String status) => {
          '_id': 'ride-n', 'status': status,
          'uiPhase': status == 'pending' ? 'finding' : 'assigned',
          'service': 'taxi', 'vehicleType': 'Bike', 'fare': 120, 'paymentMode': 'cash', 'otp': '4821',
          'pickupLat': _pickup.latitude, 'pickupLng': _pickup.longitude,
          'dropLat': _drop.latitude, 'dropLng': _drop.longitude,
          'pickupAddress': 'Navrangpura', 'dropAddress': 'Bodakdev',
          if (status != 'pending') 'driver': {'name': 'Ramesh', 'vehicleTypeName': 'Bike', 'vehicleNumber': 'GJ01AB1234'},
        };

    testWidgets('vehicles of the booked type stay on the map until a driver is assigned', (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await warmIcons(tester);
      server.ride = ride('pending');
      await act(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(theme: AppTheme.lightTheme, home: const ActiveRideScreen(rideId: 'ride-n')),
        ));
        await advance(tester, const Duration(milliseconds: 1200));
      });
      expect(vehicleIds(tester), {'veh_b1'}, reason: 'the booked type only');
      final q = server.nearbyQueries.last.queryParameters;
      expect(q['vehicleType'], 'Bike');
      expect(double.parse(q['lat']!), _pickup.latitude);

      // A driver accepts: the nearby layer goes, and its polls stop.
      server.ride = ride('accepted');
      await act(() => advance(tester, const Duration(seconds: 4)));
      expect(vehicleIds(tester), isEmpty);
      final asked = server.nearbyQueries.length;
      await act(() => advance(tester, const Duration(seconds: 11)));
      expect(server.nearbyQueries.length, asked);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
