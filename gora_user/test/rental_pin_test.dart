import 'dart:convert';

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
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/rental_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The home "Rental" tile takes the moved map pin, like outstation / parcel /
// hire: the pin is the rental's pickup — its packages are for that point, the
// booking is for that point, and GPS does not replace it. Without a moved pin
// the rental reads GPS as before.
// ─────────────────────────────────────────────────────────────────────────────

const _gps = LatLng(26.2389, 73.0243);
const _pin = LatLng(26.2700, 73.0100);
const _gpsAddr = 'Ratanada, Jodhpur';
const _pinAddr = 'Sardarpura, Jodhpur';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

final _requests = <http.Request>[];
// Position reads (GPS) the screens made.
final _gpsReads = <String>[];

MockClient get _client => MockClient((req) async {
      _requests.add(req);
      final p = req.url.path;
      final q = req.url.queryParameters;
      if (p.endsWith('/app-config')) return _json({'config': {}});
      if (p.endsWith('/banners/active')) return _json({'banners': []});
      if (p.endsWith('/rides/user')) return _json({'rides': []});
      if (p.endsWith('/rides/active')) return _json({'ride': null});
      if (p.endsWith('/places/popular')) return _json({'places': []});
      if (p.endsWith('/places/reverse')) {
        final lat = double.tryParse(q['lat'] ?? '') ?? 0;
        return _json({'address': lat > 26.26 ? _pinAddr : _gpsAddr});
      }
      if (p.endsWith('/rental/packages')) {
        return _json({'available': true, 'packages': [
          {'vehicleTypeName': 'Cab', 'hours': 4, 'km': 40, 'basePrice': 848, 'capacity': 4,
            'extraHourRate': 180, 'extraKmRate': 14, 'imageUrl': ''},
        ]});
      }
      // Refused, so the test reads the body and stays on the screen.
      if (p.endsWith('/rides/book')) return _json({'error': 'Pickup is outside our service area'}, 400);
      if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
      return _json({});
    });

Future<void> _act(Future<void> Function() body) => http.runWithClient(body, () => _client);

void _gpsOn() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled':
        return true;
      case 'checkPermission':
      case 'requestPermission':
        return 3;
      case 'getCurrentPosition':
      case 'getLastKnownPosition':
        _gpsReads.add(call.method);
        return <String, dynamic>{
          'latitude': _gps.latitude, 'longitude': _gps.longitude, 'accuracy': 5.0, 'altitude': 0.0,
          'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

Future<void> _advance(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _open(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  await _act(() async {
    await tester.pumpWidget(_app(home));
    await _advance(tester, 1200);
  });
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
  while (tester.takeException() != null) {}
}

Future<void> _dragPin(WidgetTester tester, LatLng to) async {
  await _act(() async {
    await tester.tapAt(const Offset(200, 170));
    final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
    map.onCameraMove!(CameraPosition(target: to, zoom: 16));
    map.onCameraIdle!();
    await _advance(tester, 800);
  });
}

Future<void> _tapRentalTile(WidgetTester tester) async {
  await _act(() async {
    await tester.ensureVisible(find.byKey(const ValueKey('service-rental')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('service-rental')));
    await _advance(tester, 1200);
  });
}

/// Picks the Cab package and books it (the server refuses; the body is kept).
Future<void> _book(WidgetTester tester) async {
  await _act(() async {
    await tester.scrollUntilVisible(find.text('Cab'), 200, scrollable: find.byType(Scrollable).first);
    await _advance(tester, 200);
    await tester.tap(find.text('Cab'));
    await _advance(tester, 200);
    await tester.tap(find.text('Book Package · ₹848'));
    await _advance(tester, 600);
    await tester.ensureVisible(find.text('Confirm Booking'));
    await tester.tap(find.text('Confirm Booking'));
    await _advance(tester, 1200);
  });
}

List<Map<String, String>> _packageQueries() => _requests
    .where((r) => r.url.path.endsWith('/rental/packages'))
    .map((r) => r.url.queryParameters)
    .toList();

Map<String, dynamic> _bookBody() =>
    jsonDecode(_requests.where((r) => r.url.path.endsWith('/rides/book')).single.body) as Map<String, dynamic>;

void main() {
  setUp(() {
    _requests.clear();
    _gpsReads.clear();
    SharedPreferences.setMockInitialValues({'token': 't', 'user_token': 't'});
    _gpsOn();
  });

  testWidgets('home: a moved pin is handed to the rental tile', (tester) async {
    await _open(tester, const HomeScreen());
    await _dragPin(tester, _pin);
    await _tapRentalTile(tester);
    final r = tester.widget<RentalScreen>(find.byType(RentalScreen));
    expect((r.initialPickupAddress, r.initialPickupLat, r.initialPickupLng), (_pinAddr, _pin.latitude, _pin.longitude));
    // …and the rental opens on it: the pin's address, packages for the pin.
    expect(find.widgetWithText(TextField, _pinAddr), findsOneWidget);
    expect(find.widgetWithText(TextField, _gpsAddr), findsNothing);
    final q = _packageQueries().last;
    expect((double.parse(q['pickupLat']!), double.parse(q['pickupLng']!)), (_pin.latitude, _pin.longitude));
    await _teardown(tester);
  });

  testWidgets('home: without a moved pin the rental tile passes nothing (GPS as before)', (tester) async {
    await _open(tester, const HomeScreen());
    await _tapRentalTile(tester);
    final r = tester.widget<RentalScreen>(find.byType(RentalScreen));
    expect((r.initialPickupAddress, r.initialPickupLat, r.initialPickupLng), (null, null, null));
    expect(find.widgetWithText(TextField, _gpsAddr), findsOneWidget, reason: 'GPS read and named');
    final q = _packageQueries().last;
    expect((double.parse(q['pickupLat']!), double.parse(q['pickupLng']!)), (_gps.latitude, _gps.longitude));
    await _teardown(tester);
  });

  testWidgets('a pinned rental prices and books at the pin; GPS never replaces it', (tester) async {
    await _open(tester, const RentalScreen(
        initialPickupAddress: _pinAddr, initialPickupLat: 26.27, initialPickupLng: 73.01));
    final quotes = _packageQueries();
    expect(quotes, isNotEmpty);
    expect(quotes.every((q) => q['pickupLat'] == '26.27' && q['pickupLng'] == '73.01'), isTrue,
        reason: 'every package load is for the pin');
    expect(find.widgetWithText(TextField, _pinAddr), findsOneWidget);
    expect(find.widgetWithText(TextField, _gpsAddr), findsNothing);
    await _book(tester);
    final body = _bookBody();
    expect(body['service'], 'rental');
    expect((body['pickupLat'], body['pickupLng']), (26.27, 73.01));
    expect((body['dropLat'], body['dropLng']), (26.27, 73.01), reason: 'a rental drops where it picks up');
    expect(body['pickupAddress'], _pinAddr);
    await _teardown(tester);
  });

  testWidgets('an unnamed pin is looked up, and still not replaced by GPS', (tester) async {
    await _open(tester, const RentalScreen(initialPickupAddress: '', initialPickupLat: 26.27, initialPickupLng: 73.01));
    expect(find.widgetWithText(TextField, _pinAddr), findsOneWidget, reason: 'reverse-geocoded pin');
    final reverse = _requests.where((r) => r.url.path.endsWith('/places/reverse')).toList();
    expect(reverse.every((r) => r.url.queryParameters['lat'] == '26.27'), isTrue,
        reason: 'only the pin is looked up — not the GPS fix');
    expect(_packageQueries().every((q) => q['pickupLat'] == '26.27'), isTrue);
    expect(_gpsReads, isEmpty, reason: 'a pinned rental never reads GPS');
    await _teardown(tester);
  });

  testWidgets('no pin: GPS pickup, unchanged', (tester) async {
    await _open(tester, const RentalScreen());
    expect(find.widgetWithText(TextField, _gpsAddr), findsOneWidget);
    await _book(tester);
    final body = _bookBody();
    expect((body['pickupLat'], body['pickupLng']), (_gps.latitude, _gps.longitude));
    expect(body['pickupAddress'], _gpsAddr);
    await _teardown(tester);
  });
}
