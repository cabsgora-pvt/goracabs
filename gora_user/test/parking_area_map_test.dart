import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/parking_areas.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The airport / station the trip starts or ends in, outlined on the booking
// map (as other ride apps outline a station), with a note in the sheet naming
// the place and the parking charge already in the fare. From the estimate's
// `parkingAreas` (server lib/parking parkingAreasFrom). Only areas that charge
// on this trip are shown.
// ─────────────────────────────────────────────────────────────────────────────

const _pickup = LatLng(23.0734, 72.6266);   // Ahmedabad airport, roughly
const _drop = LatLng(23.0225, 72.5714);

List<Map<String, double>> _square(LatLng c, [double d = 0.004]) => [
      {'lat': c.latitude - d, 'lng': c.longitude - d},
      {'lat': c.latitude - d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude - d},
    ];

Map<String, dynamic> _estimate({bool withArea = true, bool charged = true}) => {
      'available': true,
      'distance': 8.1,
      'duration': 22,
      'vehicles': [
        {'name': 'Bike', 'fare': 220, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q-bike',
          'parking': charged ? 100 : 0,
          'parkingLines': charged ? [{'name': 'Ahmedabad Airport', 'side': 'pickup', 'fee': 100}] : []},
        {'name': 'Auto', 'fare': 310, 'etaMin': 4, 'capacity': 3, 'quoteToken': 'q-auto',
          'parking': charged ? 150 : 0,
          'parkingLines': charged ? [{'name': 'Ahmedabad Airport', 'side': 'pickup', 'fee': 150}] : []},
      ],
      if (withArea)
        'parkingAreas': [
          {'name': 'Ahmedabad Airport', 'kind': 'airport', 'side': 'pickup', 'path': _square(_pickup)},
        ],
    };

class Server {
  Map<String, dynamic> estimate = _estimate();
  MockClient get client => MockClient((req) async {
        final p = req.url.path;
        http.Response json(Object o) => http.Response(jsonEncode(o), 200);
        if (p.endsWith('/fare/estimate')) return json(estimate);
        if (p.endsWith('/payment/config')) return json({'razorpay': {'enabled': true}, 'cashEnabled': true, 'walletEnabled': true});
        if (p.endsWith('/wallet')) return json({'balance': 1000});
        if (p.endsWith('/rides/nearby-drivers')) return json({'drivers': []});
        if (p.endsWith('/places/reverse')) return json({'address': 'Ahmedabad Airport'});
        if (p.endsWith('/directions')) return json({'polyline': '_p~iF~ps|U_ulLnnqC', 'durationMin': 20, 'distanceKm': 8});
        return json({});
      });
}

late Server server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

Future<void> advance(WidgetTester tester, Duration d) async {
  for (var i = 0; i < d.inMilliseconds ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme, home: home),
    );

TaxiBookingScreen _trip({String? vehicle = 'Bike'}) => TaxiBookingScreen(
      fromLocation: 'Terminal 1, Ahmedabad Airport', toLocation: 'Navrangpura, Ahmedabad',
      initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude,
      initialDropLat: _drop.latitude, initialDropLng: _drop.longitude,
      preselectedVehicle: vehicle,
    );

Future<List<String>> open(WidgetTester tester, {Size size = const Size(400, 860), bool dark = false, String? vehicle = 'Bike'}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  final overflows = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed')) {
      overflows.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  addTearDown(() => FlutterError.onError = previous);
  await act(() async {
    await tester.pumpWidget(_app(_trip(vehicle: vehicle), dark: dark));
    await advance(tester, const Duration(seconds: 1));
  });
  return overflows;
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
  while (tester.takeException() != null) {}
}

Set<Polygon> mapPolygons(WidgetTester tester) => tester.widget<GoogleMap>(find.byType(GoogleMap)).polygons;

void main() {
  group('reading the estimate', () {
    test('an area charged on this trip: name, side and border', () {
      final a = ParkingArea.fromEstimate(_estimate());
      expect(a, hasLength(1));
      expect(a.single.name, 'Ahmedabad Airport');
      expect(a.single.kind, 'airport');
      expect(a.single.side, 'pickup');
      expect(a.single.path, hasLength(4));
      expect(a.single.path.first, LatLng(_pickup.latitude - 0.004, _pickup.longitude - 0.004));
    });

    test('an area that charges nothing on this trip (a free drop) is not shown', () {
      expect(ParkingArea.fromEstimate(_estimate(charged: false)), isEmpty);
    });

    test('no areas, an old server, or junk: nothing, no crash', () {
      expect(ParkingArea.fromEstimate(_estimate(withArea: false)), isEmpty);
      expect(ParkingArea.fromEstimate(null), isEmpty);
      expect(ParkingArea.fromEstimate({'parkingAreas': 'x', 'vehicles': 3}), isEmpty);
      final bad = _estimate();
      (bad['parkingAreas'] as List).add({'name': 'Ahmedabad Airport', 'path': [{'lat': 1, 'lng': 2}]});
      (bad['parkingAreas'] as List).add({'name': 'Ahmedabad Airport', 'side': 'weird', 'path': _square(_drop)});
      final a = ParkingArea.fromEstimate(bad);
      expect(a, hasLength(2), reason: 'a border of under 3 corners is dropped');
      expect(a.last.side, 'pickup', reason: 'an unknown side reads as pickup');
    });

    test('sides read as the rider would say them', () {
      ParkingArea of(String side) => ParkingArea(name: 'Jodhpur Junction', kind: 'railway', side: side, path: const []);
      expect(of('pickup').title, 'Pickup inside Jodhpur Junction');
      expect(of('drop').title, 'Drop inside Jodhpur Junction');
      expect(of('both').title, 'Trip inside Jodhpur Junction');
    });

    test('the fee of one area in a vehicle\'s lines', () {
      final lines = [
        {'name': 'Jaipur Airport', 'side': 'pickup', 'fee': 100},
        {'name': 'Jaipur Junction', 'side': 'drop', 'fee': 20},
      ];
      expect(parkingFeeIn('Jaipur Airport', lines), 100);
      expect(parkingFeeIn('Jaipur Junction', lines), 20);
      expect(parkingFeeIn('Elsewhere', lines), 0);
      expect(parkingFeeIn('Jaipur Airport', null), 0);
    });

    test('one outlined polygon per area, the border\'s own corners', () {
      final p = parkingPolygons(ParkingArea.fromEstimate(_estimate()));
      expect(p, hasLength(1));
      expect(p.single.points, hasLength(4));
      expect(p.single.strokeWidth, 2);
      expect(p.single.consumeTapEvents, isFalse, reason: 'taps still reach the map');
      expect(parkingPolygons(const []), isEmpty);
    });

    test('Hindi for every new line', () {
      for (final k in ['Pickup inside {place}', 'Drop inside {place}', 'Trip inside {place}',
        '₹{n} parking charge included in the fare', 'Airport / station parking area']) {
        expect(hiStrings[k], isNotNull, reason: k);
        expect(RegExp('[ऀ-ॿ]').hasMatch(hiStrings[k]!), isTrue, reason: k);
      }
    });
  });

  group('taxi booking', () {
    setUp(() {
      server = Server();
      SharedPreferences.setMockInitialValues({'token': 't'});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
      );
    });

    testWidgets('the airport is outlined on the map, and the sheet says the pickup is inside it', (tester) async {
      await open(tester);
      final polys = mapPolygons(tester);
      expect(polys, hasLength(1));
      expect(polys.single.points, hasLength(4));
      final note = find.byKey(const ValueKey('parking-area-note'));
      expect(note, findsOneWidget);
      expect(find.descendant(of: note, matching: find.text('Pickup inside Ahmedabad Airport')), findsOneWidget);
      expect(find.descendant(of: note, matching: find.text('₹100 parking charge included in the fare')), findsOneWidget,
          reason: 'the chosen ride\'s (Bike) parking');
      await teardown(tester);
    });

    testWidgets('each ride\'s own parking: before choosing, on choosing Auto, and on the confirm step', (tester) async {
      await open(tester, vehicle: null);
      final note = find.byKey(const ValueKey('parking-area-note'));
      expect(find.descendant(of: note, matching: find.text('₹100 parking charge included in the fare')), findsOneWidget,
          reason: 'nothing chosen yet: the first ride that has parking');
      await act(() async {
        // The sheet up: Auto is below the fold at its resting height.
        await tester.drag(find.text('Choose a ride'), const Offset(0, -500));
        await advance(tester, const Duration(milliseconds: 400));
        await tester.tap(find.text('Auto'));
        await advance(tester, const Duration(milliseconds: 300));
      });
      expect(find.descendant(of: note, matching: find.text('₹150 parking charge included in the fare')), findsOneWidget);
      await act(() async {
        await tester.tap(find.text('Choose Auto'));
        await advance(tester, const Duration(milliseconds: 600));
      });
      expect(find.text('Confirm pickup'), findsOneWidget);
      expect(find.descendant(of: note, matching: find.text('₹150 parking charge included in the fare')), findsOneWidget);
      expect(mapPolygons(tester), hasLength(1), reason: 'the border stays on the confirm step');
      await teardown(tester);
    });

    testWidgets('the pickup dragged out of the area: border and note go with the new estimate', (tester) async {
      await open(tester);
      expect(mapPolygons(tester), hasLength(1));
      server.estimate = _estimate(withArea: false, charged: false);
      final pin = tester.widget<GoogleMap>(find.byType(GoogleMap)).markers.firstWhere((m) => m.markerId.value == 'pickup');
      await act(() async {
        pin.onDragEnd!(LatLng(_pickup.latitude + 0.02, _pickup.longitude));
        await advance(tester, const Duration(milliseconds: 600));
      });
      expect(mapPolygons(tester), isEmpty);
      expect(find.byKey(const ValueKey('parking-area-note')), findsNothing);
      await teardown(tester);
    });

    testWidgets('no parking on the trip: no border, no note', (tester) async {
      server.estimate = _estimate(withArea: false, charged: false);
      await open(tester);
      expect(mapPolygons(tester), isEmpty);
      expect(find.byKey(const ValueKey('parking-area-note')), findsNothing);
      await teardown(tester);
    });

    for (final dark in [false, true]) {
      testWidgets('fits 320 px in Hindi (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        addTearDown(() => L10n.debugSet('en'));
        final overflows = await open(tester, size: const Size(320, 568), dark: dark);
        final note = find.byKey(const ValueKey('parking-area-note'));
        expect(find.descendant(of: note, matching: find.text('{place} के अंदर पिकअप'.replaceFirst('{place}', 'Ahmedabad Airport'))), findsOneWidget);
        expect(find.descendant(of: note, matching: find.text('किराए में ₹100 पार्किंग शुल्क शामिल है')), findsOneWidget);
        expect(overflows, isEmpty);
        await teardown(tester);
      });
    }
  });

  group('parcel', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'token': 't'});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
      );
    });

    Future<void> openParcel(WidgetTester tester, Map<String, dynamic> estimate) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = MockClient((req) async {
        final p = req.url.path;
        http.Response json(Object o) => http.Response(jsonEncode(o), 200);
        if (p.endsWith('/fare/estimate')) return json(estimate);
        if (p.endsWith('/places/autocomplete')) {
          return json({'predictions': [
            {'placeId': 'jp', 'description': 'Jaipur Junction, Jaipur', 'mainText': 'Jaipur Junction', 'secondaryText': 'Jaipur'},
          ]});
        }
        if (p.endsWith('/places/details')) return json({'lat': 26.9196, 'lng': 75.7878, 'address': 'Jaipur Junction, Jaipur'});
        if (p.endsWith('/places/reverse')) return json({'address': 'C-Scheme, Jaipur'});
        return json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()..setUser({'name': 'QA Rider', 'phone': '9000000000'})),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(theme: AppTheme.lightTheme, home: const ParcelBookingScreen(
            initialPickupAddress: 'C-Scheme, Jaipur', initialPickupLat: 26.9124, initialPickupLng: 75.7873)),
        ));
        await advance(tester, const Duration(seconds: 1));
        await tester.enterText(find.byType(TextField).at(1), 'Jaipur Junction');
        await advance(tester, const Duration(milliseconds: 800));
        await tester.tap(find.widgetWithText(ListTile, 'Jaipur Junction'));
        await advance(tester, const Duration(milliseconds: 800));
      }, () => api);
    }

    Map<String, dynamic> parcelEstimate({bool withArea = true}) => {
          'available': true,
          'vehicles': [
            {'name': 'Bike', 'fare': 90, 'etaMin': 5, 'quoteToken': 'q-b', 'parking': withArea ? 20 : 0,
              'parkingLines': withArea ? [{'name': 'Jaipur Junction', 'side': 'drop', 'fee': 20}] : []},
          ],
          if (withArea)
            'parkingAreas': [
              {'name': 'Jaipur Junction', 'kind': 'railway', 'side': 'drop', 'path': _square(const LatLng(26.9196, 75.7878), 0.002)},
            ],
        };

    testWidgets('a drop at the station: the note above the vehicles names it and its charge', (tester) async {
      await openParcel(tester, parcelEstimate());
      final note = find.byKey(const ValueKey('parking-area-note'), skipOffstage: false);
      expect(note, findsOneWidget);
      expect(find.descendant(of: note, matching: find.text('Drop inside Jaipur Junction', skipOffstage: false)), findsOneWidget);
      expect(find.descendant(of: note, matching: find.text('₹20 parking charge included in the fare', skipOffstage: false)), findsOneWidget);
      // The route view's map outlines the station too.
      final map = tester.widget<GoogleMap>(find.byKey(const ValueKey('parcel-route-map')));
      expect(map.polygons, hasLength(1));
      expect(map.polygons.single.points, hasLength(4));
      expect(map.polygons.single.strokeColor, kParkingAreaColor);
      await teardown(tester);
    });

    testWidgets('no parking: no note', (tester) async {
      await openParcel(tester, parcelEstimate(withArea: false));
      expect(find.text('Bike', skipOffstage: false), findsWidgets, reason: 'the vehicles did load');
      expect(find.byKey(const ValueKey('parking-area-note'), skipOffstage: false), findsNothing);
      expect(tester.widget<GoogleMap>(find.byKey(const ValueKey('parcel-route-map'))).polygons, isEmpty);
      await teardown(tester);
    });
  });
}
