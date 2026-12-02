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
import 'package:customer_app/screens/hire_driver_screen.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/screens/split_requests_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/home_services.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/popular_places.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Home v17 (client list): the moved map pin is the pickup everywhere; a tapped
// destination goes straight to the vehicles; no menu button (its entries on
// the Account tab); no "Book again"; popular places three to a row, two rows
// on home, and never malls; service tiles from the admin; "Offers for you" + the #GoGora footer;
// recent rows with a save action and Home / Work shortcuts.
// ─────────────────────────────────────────────────────────────────────────────

// The phone's GPS fix, and where the rider drags the pin to (both Jodhpur).
const _gps = LatLng(26.2389, 73.0243);
const _pin = LatLng(26.2700, 73.0100);
const _gpsAddr = 'Ratanada, Jodhpur';
const _pinAddr = 'Sardarpura, Jodhpur';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

/// Canned server for the home screen and the taxi booking it opens.
class _Server {
  Map<String, dynamic> config = {};
  List<Map<String, dynamic>> pageBanners = [];
  List<Map<String, dynamic>> rides = [];
  List<Map<String, dynamic>> popular = [];
  // GET / PUT /auth/user/saved-places; null answers {} (as an older server
  // without the route would — nothing to apply).
  Map<String, dynamic>? savedPlaces;
  final requests = <http.Request>[];

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        final q = req.url.queryParameters;
        if (p.endsWith('/app-config')) return _json({'config': config});
        if (p.endsWith('/banners/active')) return _json({'banners': pageBanners});
        if (p.endsWith('/rides/user')) return _json({'rides': rides});
        if (p.endsWith('/rides/active')) return _json({'ride': null});
        if (p.endsWith('/places/popular')) return _json({'places': popular});
        if (p.endsWith('/places/reverse')) {
          final lat = double.tryParse(q['lat'] ?? '') ?? 0;
          return _json({'address': lat > 26.26 ? _pinAddr : _gpsAddr});
        }
        if (p.endsWith('/fare/estimate')) {
          return _json({
            'available': true, 'distance': 4.1, 'duration': 12,
            'vehicles': [
              {'name': 'Bike', 'fare': 60, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q1'},
            ],
          });
        }
        if (p.endsWith('/places/autocomplete')) {
          if ((q['q'] ?? '').startsWith('Sard')) {
            return _json({'predictions': [
              {'placeId': 'sard', 'description': 'Sardarpura, Jodhpur', 'mainText': 'Sardarpura', 'secondaryText': 'Jodhpur'},
            ]});
          }
          return _json({'predictions': [
            {'placeId': 'fort', 'description': 'Mehrangarh Fort, Jodhpur', 'mainText': 'Mehrangarh Fort', 'secondaryText': 'Jodhpur'},
          ]});
        }
        if (p.endsWith('/places/details')) {
          if (q['placeId'] == 'sard') return _json({'lat': 26.2700, 'lng': 73.0100, 'address': 'Sardarpura, Jodhpur'});
          return _json({'lat': 26.2978, 'lng': 73.0185, 'address': 'Mehrangarh Fort, Jodhpur'});
        }
        // Refused, so the test reads the body and stays on this screen.
        if (p.endsWith('/rides/book')) return _json({'error': 'Pickup is outside our service area'}, 400);
        if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
        if (p.endsWith('/auth/user/saved-places')) {
          if (savedPlaces == null) return _json({});
          if (req.method == 'PUT') savedPlaces = {...savedPlaces!, ...(jsonDecode(req.body) as Map<String, dynamic>)};
          return _json({'places': savedPlaces});
        }
        return _json({});
      });

  List<Map<String, dynamic>> bodies(String suffix) => requests
      .where((r) => r.url.path.endsWith(suffix))
      .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
      .toList();
}

late _Server server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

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
        return <String, dynamic>{
          'latitude': _gps.latitude, 'longitude': _gps.longitude, 'accuracy': 5.0, 'altitude': 0.0,
          'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

void _gpsOff() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
}

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

Future<void> advance(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens [home] at [size]. A tall view builds the whole home sheet (its list
/// is lazy), down to the ads and the footer.
Future<void> open(WidgetTester tester, {Widget home = const HomeScreen(), Size size = const Size(400, 860)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  await act(() async {
    await tester.pumpWidget(_app(home));
    await advance(tester, 1200);
  });
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
  while (tester.takeException() != null) {}
}

/// The rider drags the home map so the pin sits on [to].
Future<void> dragPin(WidgetTester tester, LatLng to) async {
  await act(() async {
    // A finger on the map…
    await tester.tapAt(const Offset(200, 170));
    // …and the camera follows it (the test map has no platform side).
    final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
    map.onCameraMove!(CameraPosition(target: to, zoom: 16));
    map.onCameraIdle!();
    await advance(tester, 800);
  });
}

List<String> networkUrls(WidgetTester tester) => tester
    .widgetList<Image>(find.byType(Image))
    .map((i) => i.image)
    .whereType<NetworkImage>()
    .map((n) => n.url)
    .toList();

Map<String, dynamic> _ride(String drop, double lat, double lng) => {
      '_id': drop, 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Bike',
      'pickupAddress': 'Somewhere, Jodhpur', 'pickupLat': 26.2, 'pickupLng': 73.0,
      'dropAddress': drop, 'dropLat': lat, 'dropLng': lng,
    };

void main() {
  setUp(() {
    server = _Server();
    SharedPreferences.setMockInitialValues({'token': 't', 'user_token': 't'});
    _gpsOn();
  });

  group('1 · the moved pin is the pickup', () {
    testWidgets('drag the pin, search, tap a drop: booked from the pin, not GPS', (tester) async {
      await open(tester);
      expect(find.text(_gpsAddr), findsOneWidget, reason: 'home names the GPS fix first');
      await dragPin(tester, _pin);
      expect(find.text(_pinAddr), findsOneWidget, reason: 'the pill follows the pin');

      await act(() async {
        await tester.tap(find.text('Where to?'));
        await advance(tester, 1000);
      });
      final screen = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect(screen.initialPickupLat, _pin.latitude);
      expect(screen.initialPickupLng, _pin.longitude);
      expect(screen.fromLocation, _pinAddr);
      expect(find.widgetWithText(TextField, _pinAddr), findsOneWidget, reason: 'pickup field shows the pin');

      await act(() async {
        await tester.enterText(find.widgetWithText(TextField, 'Where to?'), 'Mehr');
        await advance(tester, 700);
        await tester.tap(find.text('Mehrangarh Fort'));
        await advance(tester, 1000);
        // Straight on to the vehicles (item 2).
        expect(find.text('Confirm Location'), findsNothing);
        expect(find.text('Choose a ride'), findsOneWidget);
        await tester.tap(find.text('Bike').first);
        await advance(tester, 400);
        await tester.tap(find.text('Choose Bike'));
        await advance(tester, 700);
        // One confirm step: pickup, payment and Book together.
        await tester.tap(find.text('Book Bike'));
        await advance(tester, 1200);
      });
      final book = server.bodies('/rides/book').single;
      expect(book['pickupLat'], _pin.latitude);
      expect(book['pickupLng'], _pin.longitude);
      expect(book['pickupAddress'], _pinAddr);
      expect(book['dropLat'], 26.2978);
      expect(book['dropAddress'], 'Mehrangarh Fort, Jodhpur');
      // Every fare quote was for the pin too.
      final quotes = server.bodies('/fare/estimate');
      expect(quotes, isNotEmpty);
      expect(quotes.every((b) => b['pickupLat'] == _pin.latitude && b['pickupLng'] == _pin.longitude), isTrue);
      await teardown(tester);
    });

    testWidgets('a pin left on the GPS fix keeps the GPS behaviour (no pickup passed)', (tester) async {
      await open(tester);
      await act(() async {
        await tester.tap(find.text('Where to?'));
        await advance(tester, 1000);
      });
      final screen = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect(screen.initialPickupLat, isNull);
      expect(screen.initialPickupLng, isNull);
      expect(screen.fromLocation, 'Current Location');
      // Booking read GPS and named it.
      expect(find.widgetWithText(TextField, _gpsAddr), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('a service tile and a recent drop also start from the pin', (tester) async {
      server.rides = [_ride('Clock Tower, Sardar Market, Jodhpur', 26.2934, 73.0240)];
      await open(tester);
      await dragPin(tester, _pin);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('service-bike')));
        await advance(tester, 1000);
      });
      var screen = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect(screen.preselectedVehicle, 'Bike');
      expect((screen.initialPickupLat, screen.initialPickupLng), (_pin.latitude, _pin.longitude));
      await act(() async {
        Navigator.of(tester.element(find.byType(TaxiBookingScreen))).pop();
        await advance(tester, 600);
        await tester.tap(find.byKey(const ValueKey('recent-0')));
        await advance(tester, 1000);
      });
      screen = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect((screen.initialPickupLat, screen.initialPickupLng), (_pin.latitude, _pin.longitude));
      expect(screen.toLocation, 'Clock Tower, Sardar Market, Jodhpur');
      expect(find.text('Choose a ride'), findsOneWidget, reason: 'a recent drop opens the vehicles');
      await teardown(tester);
    });
  });

  group('1b · outstation, parcel and hire take the pin too', () {
    testWidgets('home tiles pass the moved pin to outstation, parcel and hire driver', (tester) async {
      await open(tester);
      await dragPin(tester, _pin);
      for (final key in ['outstation', 'parcel', 'hire_driver']) {
        await act(() async {
          await tester.ensureVisible(find.byKey(ValueKey('service-$key')));
          await tester.pump();
          await tester.tap(find.byKey(ValueKey('service-$key')));
          await advance(tester, 800);
        });
        final w = tester.widget(find.byWidgetPredicate((w) =>
            w is OutstationScreen || w is ParcelBookingScreen || w is HireDriverScreen));
        final (addr, lat, lng) = switch (w) {
          OutstationScreen o => (o.initialPickupAddress, o.initialPickupLat, o.initialPickupLng),
          ParcelBookingScreen p => (p.initialPickupAddress, p.initialPickupLat, p.initialPickupLng),
          HireDriverScreen h => (h.initialPickupAddress, h.initialPickupLat, h.initialPickupLng),
          _ => (null, null, null),
        };
        expect((addr, lat, lng), (_pinAddr, _pin.latitude, _pin.longitude), reason: key);
        await act(() async {
          Navigator.of(tester.element(find.byWidget(w))).pop();
          await advance(tester, 600);
        });
      }
      await teardown(tester);
    });

    testWidgets('without a moved pin the tiles pass nothing (GPS as before)', (tester) async {
      await open(tester);
      await act(() async {
        await tester.ensureVisible(find.byKey(const ValueKey('service-parcel')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('service-parcel')));
        await advance(tester, 800);
      });
      final p = tester.widget<ParcelBookingScreen>(find.byType(ParcelBookingScreen));
      expect((p.initialPickupLat, p.initialPickupLng), (null, null));
      await teardown(tester);
    });

    testWidgets('parcel prices from the pin and GPS does not replace it', (tester) async {
      await open(tester, home: const ParcelBookingScreen(
          initialPickupAddress: _pinAddr, initialPickupLat: 26.27, initialPickupLng: 73.01));
      final quotes = server.bodies('/fare/estimate');
      expect(quotes, isNotEmpty);
      expect(quotes.every((b) => b['pickupLat'] == 26.27 && b['pickupLng'] == 73.01), isTrue);
      expect(find.widgetWithText(TextField, _pinAddr), findsOneWidget);
      expect(find.widgetWithText(TextField, _gpsAddr), findsNothing);
      await teardown(tester);
    });

    testWidgets('hire driver prices from the pin; an unnamed pin is looked up', (tester) async {
      final start = DateTime.now().add(const Duration(hours: 2));
      await open(tester, home: HireDriverScreen(
          initialStartAt: start, initialEndAt: start.add(const Duration(hours: 4)),
          initialPickupAddress: '', initialPickupLat: 26.27, initialPickupLng: 73.01));
      final quotes = server.bodies('/fare/estimate');
      expect(quotes, isNotEmpty);
      expect(quotes.every((b) => b['pickupLat'] == 26.27 && b['pickupLng'] == 73.01), isTrue);
      expect(find.widgetWithText(TextField, _pinAddr), findsOneWidget, reason: 'reverse-geocoded pin');
      await teardown(tester);
    });

    testWidgets('outstation starts From the pin and prices from it', (tester) async {
      await open(tester, home: const OutstationScreen(
          initialTo: 'Jaipur, Rajasthan', initialToLat: 26.9124, initialToLng: 75.7873,
          initialPickupAddress: _pinAddr, initialPickupLat: 26.27, initialPickupLng: 73.01));
      final quotes = server.bodies('/fare/estimate');
      expect(quotes, isNotEmpty);
      expect(quotes.every((b) => b['pickupLat'] == 26.27 && b['pickupLng'] == 73.01), isTrue);
      expect(find.textContaining(_pinAddr), findsWidgets);
      expect(find.textContaining(_gpsAddr), findsNothing);
      await teardown(tester);
    });
  });

  group('2 · a tapped destination opens the vehicles', () {
    Widget booking() => const TaxiBookingScreen(fromLocation: 'Current Location', hideLocationInputs: false);

    Future<void> pickFort(WidgetTester tester) async {
      await tester.enterText(find.widgetWithText(TextField, 'Where to?'), 'Mehr');
      await advance(tester, 700);
      await tester.tap(find.text('Mehrangarh Fort'));
      await advance(tester, 1000);
    }

    testWidgets('with a GPS pickup: no Confirm Location tap needed', (tester) async {
      await open(tester, home: booking());
      await act(() => pickFort(tester));
      expect(find.text('Plan your ride'), findsNothing);
      expect(find.text('Confirm Location'), findsNothing);
      expect(find.text('Choose a ride'), findsOneWidget);
      expect(find.textContaining('Mehrangarh Fort'), findsWidgets);
      await teardown(tester);
    });

    testWidgets('a typed pickup not picked yet: stays, and Confirm Location resolves it', (tester) async {
      await open(tester, home: booking());
      await act(() async {
        await tester.enterText(find.byType(TextField).first, 'Sard');
        await advance(tester, 700);
        await pickFort(tester);
      });
      expect(find.text('Plan your ride'), findsOneWidget);
      expect(find.text('Confirm Location'), findsOneWidget);
      await act(() async {
        await tester.tap(find.text('Confirm Location'));
        await advance(tester, 1200);
      });
      expect(find.text('Choose a ride'), findsOneWidget);
      final quote = server.bodies('/fare/estimate').last;
      expect(quote['pickupLat'], 26.27, reason: 'the typed pickup was resolved on Confirm');
      await teardown(tester);
    });

    testWidgets('no pickup fix (GPS off): stays on the plan step', (tester) async {
      _gpsOff();
      await open(tester, home: booking());
      await act(() async {
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
        await advance(tester, 300);
        await pickFort(tester);
      });
      expect(find.text('Confirm Location'), findsOneWidget);
      expect(find.text('Choose a ride'), findsNothing);
      await teardown(tester);
    });
  });

  group('6 · no menu button; the former menu entries on Account', () {
    testWidgets('top bar has no menu; Account lists the former menu entries (not Split Requests)', (tester) async {
      await open(tester);
      expect(find.byTooltip('Menu'), findsNothing);
      expect(find.byIcon(Icons.menu_rounded), findsNothing);
      expect(find.byTooltip('Save as favourite'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byIcon(Icons.person_rounded));
        await advance(tester, 600);
      });
      // Menu had Profile, My Rides, Split Requests, Wallet, Offers,
      // Notifications, Support, Settings. Split Requests is gone from the
      // profile too (client ask, Dec 2026 — see home_finish_test).
      for (final t in ['Edit Profile', 'Trip Details', 'Wallet', 'Offers & Promos',
          'Notifications', 'Help & Support', 'Settings']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.text('Split Requests'), findsNothing);
      expect(find.byType(SplitRequestsScreen), findsNothing);
      await teardown(tester);
    });
  });

  group('7 · no Book again', () {
    testWidgets('a completed ride shows as a recent drop, never as a Book again card', (tester) async {
      server.rides = [_ride('Clock Tower, Sardar Market, Jodhpur', 26.2934, 73.0240)];
      await open(tester);
      expect(find.text('Clock Tower'), findsOneWidget);
      expect(find.textContaining('Book again'), findsNothing);
      expect(find.text('Book This Ride Again'), findsNothing);
      expect(find.textContaining('Return to'), findsNothing);
      await teardown(tester);
    });
  });

  group('8 · popular places', () {
    Map<String, dynamic> place(String id, String name, String cat, String type, {double dLat = 0}) => {
          'id': id, 'name': name, 'category': cat, 'type': type, 'address': 'Jodhpur',
          'lat': 26.29 + dLat, 'lng': 73.01, 'rating': 4.6, 'distanceKm': 3.2, 'photoUrl': null,
        };
    Widget host(void Function(PopularPlace) onTap) => MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: PopularPlacesSection(at: const LatLng(26.24, 73.02), onTap: onTap))));

    Future<void> show(WidgetTester tester, List<Map<String, dynamic>> places) async {
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(host((_) {}));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }, () => MockClient((req) async => _json({'places': places})));
    }

    testWidgets('three to a row, photo on top, name below in two lines at most', (tester) async {
      await show(tester, [
        for (var i = 0; i < 5; i++) place('p$i', 'Place number $i with a rather long name to wrap', 'Tourist place', 'tourist_attraction', dLat: i * 0.01),
      ]);
      Rect r(int i) => tester.getRect(find.byKey(ValueKey('popular-p$i')));
      expect(r(0).top, r(1).top);
      expect(r(1).top, r(2).top);
      expect(r(3).top, greaterThan(r(0).bottom - 1), reason: 'the 4th starts row two');
      expect(r(3).left, closeTo(r(0).left, 0.5));
      expect(r(0).width, closeTo((400 - 32 - 20) / 3, 1.0));
      final name = tester.widget<Text>(find.text('Place number 0 with a rather long name to wrap'));
      expect(name.maxLines, 2);
      // The name sits under the photo.
      final photo = find.descendant(of: find.byKey(const ValueKey('popular-p0')), matching: find.byType(ClipRRect));
      expect(tester.getRect(find.text('Place number 0 with a rather long name to wrap')).top,
          greaterThanOrEqualTo(tester.getRect(photo).bottom));
    });

    testWidgets('malls never show — by type, by category or by name; Mall Road and temples stay', (tester) async {
      await show(tester, [
        place('fort', 'Mehrangarh Fort', 'Tourist place', 'tourist_attraction'),
        place('m1', 'Royal Mall', 'Mall', 'shopping_mall', dLat: 0.01),
        place('m2', 'Phoenix Marketcity', 'Tourist place', 'tourist_attraction', dLat: 0.02),
        place('m3', 'City Shopping Centre', 'Tourist place', 'tourist_attraction', dLat: 0.03),
        place('road', 'Mall Road', 'Tourist place', 'tourist_attraction', dLat: 0.04),
        place('temple', 'Mallikarjuna Temple', 'Tourist place', 'tourist_attraction', dLat: 0.05),
        place('stn', 'Jodhpur Junction', 'Station', 'train_station', dLat: 0.06),
      ]);
      for (final id in ['fort', 'road', 'temple', 'stn']) {
        expect(find.byKey(ValueKey('popular-$id')), findsOneWidget, reason: id);
      }
      for (final id in ['m1', 'm2', 'm3']) {
        expect(find.byKey(ValueKey('popular-$id')), findsNothing, reason: id);
      }
    });

    testWidgets('at most two rows on home; "View more" for the rest', (tester) async {
      await show(tester, [
        for (var i = 0; i < 12; i++) place('p$i', 'Place $i', 'Tourist place', 'tourist_attraction', dLat: i * 0.01),
      ]);
      expect(find.byKey(const ValueKey('popular-p5')), findsOneWidget);
      expect(find.byKey(const ValueKey('popular-p6')), findsNothing);
      expect(find.byKey(const ValueKey('popular-view-more')), findsOneWidget);
    });
  });

  group('9 · service tiles from the admin', () {
    test('label, image, hidden, admin order; unknown keys skipped; missing field = built-in set', () {
      final tiles = homeServicesFrom([
        {'key': 'cab', 'label': 'Cab Prime', 'imageUrl': '/uploads/cab.png'},
        {'key': 'bike', 'label': '  ', 'imageUrl': 'https://cdn.example.com/bike.png'},
        {'key': 'auto', 'active': false},
        {'key': 'helicopter', 'label': 'Heli'},
        {'key': 'cab', 'label': 'Again'},
      ]);
      expect(tiles.map((t) => t['key']),
          ['cab', 'bike', 'rental', 'outstation', 'parcel', 'hire_driver', 'inquiry']);
      expect(tiles[0]['short'], 'Cab Prime');
      expect(tiles[0]['imageUrl'], 'https://goracabs.com/uploads/cab.png');
      expect(tiles[1]['short'], 'Bike', reason: 'a blank label keeps the built-in one');
      expect(tiles[1]['imageUrl'], 'https://cdn.example.com/bike.png');
      expect(tiles[2].containsKey('imageUrl'), isFalse);
      expect(homeServicesFrom(null), kHomeServices);
      expect(homeServicesFrom(const []), kHomeServices);
      expect(homeServicesFrom('nonsense'), kHomeServices);
    });

    testWidgets('home shows the admin label and image, hides an inactive tile, routes by key', (tester) async {
      server.config = {
        'services': [
          {'key': 'bike', 'label': 'Bike Taxi', 'imageUrl': '/uploads/services/bike.png'},
          {'key': 'auto', 'active': false},
          {'key': 'cab', 'label': 'Cab Prime'},
        ],
      };
      await open(tester);
      expect(find.text('Bike Taxi'), findsOneWidget);
      expect(find.text('Cab Prime'), findsOneWidget);
      expect(find.byKey(const ValueKey('service-auto')), findsNothing);
      expect(find.text('Auto'), findsNothing);
      expect(find.text('Rental'), findsOneWidget, reason: 'tiles the admin did not list stay');
      expect(networkUrls(tester), contains('https://goracabs.com/uploads/services/bike.png'));
      // The bundled art shows until the admin image has a frame (and stays
      // if it fails).
      final bikeTile = find.byKey(const ValueKey('service-bike'));
      expect(find.descendant(of: bikeTile, matching: find.byWidgetPredicate(
          (w) => w is Image && w.image is AssetImage && (w.image as AssetImage).assetName == 'assets/images/services/bike.png')),
          findsOneWidget);
      // A renamed tile still opens its own flow.
      await act(() async {
        await tester.tap(find.text('Bike Taxi'));
        await advance(tester, 1000);
      });
      expect(tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen)).preselectedVehicle, 'Bike');
      await teardown(tester);
    });

    testWidgets('an older server (no services field): today\'s tiles, in today\'s order', (tester) async {
      await open(tester);
      final keys = ['bike', 'auto', 'cab', 'rental', 'outstation', 'parcel', 'hire_driver', 'inquiry'];
      final rects = [for (final k in keys) tester.getRect(find.byKey(ValueKey('service-$k')))];
      for (var i = 1; i < rects.length; i++) {
        final before = rects[i - 1], now = rects[i];
        expect(now.top > before.top || (now.top == before.top && now.left > before.left), isTrue, reason: keys[i]);
      }
      for (final t in ['Bike', 'Auto', 'Cab', 'Rental', 'Outstation', 'Parcel', 'Hire driver', 'Inquiry']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      await teardown(tester);
    });
  });

  group('10/11 · Offers for you + footer', () {
    testWidgets('admin banners (config + Banners page) as a carousel, then the footer last', (tester) async {
      server.config = {
        'banners': [
          {'title': 'Diwali Dhamaka', 'subtitle': '20% off', 'imageUrl': '/uploads/diwali.png', 'isActive': true},
          {'title': 'Old offer', 'subtitle': 'gone', 'isActive': false},
        ],
      };
      server.pageBanners = [
        {'id': 'b1', 'title': 'Page Ad', 'imageUrl': 'https://cdn.example.com/page.png', 'color': '#123456'},
      ];
      await open(tester, size: const Size(400, 2600));
      expect(find.text('Offers for you'), findsOneWidget);
      expect(find.text('Diwali Dhamaka'), findsOneWidget);
      expect(find.text('Old offer'), findsNothing);
      expect(find.byKey(const ValueKey('home-ad-1')), findsOneWidget, reason: 'the Banners page ad is the 2nd card');
      expect(networkUrls(tester), containsAll(['https://goracabs.com/uploads/diwali.png', 'https://cdn.example.com/page.png']));
      expect(find.descendant(of: find.byKey(const ValueKey('home-ads')), matching: find.byType(PageView)), findsOneWidget);

      expect(find.text('#GoGora'), findsOneWidget);
      expect(find.text('Made for India'), findsOneWidget);
      expect(find.text('Crafted in Rajasthan'), findsOneWidget);
      expect(find.ancestor(of: find.text('#GoGora'), matching: find.byType(InkWell)), findsNothing, reason: 'not tappable');
      final adsTop = tester.getRect(find.byKey(const ValueKey('home-ads'))).top;
      final footer = tester.getRect(find.byKey(const ValueKey('home-footer')));
      final services = tester.getRect(find.byKey(const ValueKey('service-bike')));
      expect(footer.top, greaterThan(adsTop));
      expect(adsTop, greaterThan(services.top), reason: 'ads come after the services');
      // The footer is the sheet's last item.
      final list = tester.widget<ListView>(find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(ListView)).first);
      final kids = (list.childrenDelegate as SliverChildListDelegate).children;
      expect(kids.last.key, const ValueKey('home-footer'));
      await teardown(tester);
    });

    testWidgets('no banners: no section, the footer still closes the sheet', (tester) async {
      await open(tester, size: const Size(400, 2600));
      expect(find.text('Offers for you'), findsNothing);
      expect(find.byKey(const ValueKey('home-ads')), findsNothing);
      expect(find.text('#GoGora'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('dark theme: the footer tag is bright brand colours, never black or faded', (tester) async {
      tester.view.physicalSize = const Size(400, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await act(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(theme: AppTheme.darkTheme, home: const HomeScreen()),
        ));
        await advance(tester, 1200);
      });
      // Two-tone (#Go blue, Gora orange) since Dec 2026: bold, not a faded grey.
      final tag = tester.widget<Text>(find.text('#GoGora'));
      for (final s in (tag.textSpan! as TextSpan).children!.cast<TextSpan>()) {
        final c = s.style!.color!;
        expect(c.a, 1.0, reason: 'not faded: ${s.text}');
        expect(c.computeLuminance(), greaterThan(0.15), reason: 'reads on the dark sheet: ${s.text}');
      }
      await teardown(tester);
    });
  });

  group('12 · recents and saved places', () {
    testWidgets('recent rows are divided, and each can be saved as Home / Work / Office / Other', (tester) async {
      server.rides = [
        _ride('Clock Tower, Sardar Market, Jodhpur', 26.2934, 73.0240),
        _ride('Umaid Bhawan Palace, Circuit House Rd, Jodhpur', 26.2809, 73.0473),
      ];
      await open(tester);
      final recents = find.byKey(const ValueKey('home-recents'));
      expect(find.descendant(of: recents, matching: find.byType(RideDivider)), findsNWidgets(3),
          reason: 'a hairline above, between and below the rows');
      expect(find.byKey(const ValueKey('recent-save-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('recent-save-1')), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('recent-save-0')));
        await advance(tester, 600);
      });
      expect(find.text('Save as favourite'), findsOneWidget);
      expect(find.text('Clock Tower, Sardar Market, Jodhpur'), findsOneWidget, reason: 'the sheet names the recent place');
      for (final l in ['Home', 'Work', 'Office', 'Other']) {
        expect(find.byKey(ValueKey('save-fav-$l')), findsOneWidget, reason: l);
      }
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('save-fav-Office')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('save-fav-save')));
        await advance(tester, 600);
      });
      final prefs = await SharedPreferences.getInstance();
      final saved = FavouritePlace.decodeAll(prefs.getString('fav_locations'));
      expect(saved['Office']?.address, 'Clock Tower, Sardar Market, Jodhpur');
      expect(saved['Office']?.lat, 26.2934);
      expect(saved['Office']?.lng, 73.0240);
      expect(find.byKey(const ValueKey('fav-Office')), findsOneWidget);
      expect(find.byTooltip('Saved as Office'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('Home and Work are always there: "Add Home" / "Add Work" save the pin', (tester) async {
      await open(tester);
      expect(find.byKey(const ValueKey('fav-add-Home')), findsOneWidget);
      expect(find.byKey(const ValueKey('fav-add-Work')), findsOneWidget);
      expect(find.text('Add Home'), findsOneWidget);
      expect(find.text('Add Work'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('fav-add-Work')));
        await advance(tester, 600);
        // Opened on Work: Save keeps it.
        await tester.tap(find.byKey(const ValueKey('save-fav-save')));
        await advance(tester, 600);
      });
      final prefs = await SharedPreferences.getInstance();
      final saved = FavouritePlace.decodeAll(prefs.getString('fav_locations'));
      expect(saved.keys, ['Work']);
      expect(saved['Work']?.address, _gpsAddr);
      expect(saved['Work']?.lat, _gps.latitude);
      expect(find.byKey(const ValueKey('fav-Work')), findsOneWidget);
      expect(find.byKey(const ValueKey('fav-add-Work')), findsNothing);
      expect(find.byKey(const ValueKey('fav-add-Home')), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('a place saved as "Others" by an older build still shows', (tester) async {
      SharedPreferences.setMockInitialValues({
        'token': 't', 'user_token': 't',
        'fav_locations': jsonEncode({'Others': {'address': 'Old Favourite, Jodhpur', 'lat': 26.25, 'lng': 73.03}}),
      });
      await open(tester);
      expect(find.byKey(const ValueKey('fav-Others')), findsOneWidget);
      expect(find.text('Others'), findsOneWidget);
      expect(find.byKey(const ValueKey('fav-add-Home')), findsOneWidget);
      expect(find.byKey(const ValueKey('fav-add-Work')), findsOneWidget);
      await teardown(tester);
    });
  });
  group('12b · Home / Work kept on the server', () {
    Map<String, dynamic> prefsWith(Map<String, Object> favs) => {
          'token': 't', 'user_token': 't', 'saved_places_synced_v1': true,
          'fav_locations': jsonEncode(favs),
        };
    List<Object?> puts() => server.requests
        .where((r) => r.url.path.endsWith('/auth/user/saved-places') && r.method == 'PUT')
        .map((r) => jsonDecode(r.body))
        .toList();

    testWidgets("home open: the server's Home shows, its empty Work drops the phone's old one", (tester) async {
      SharedPreferences.setMockInitialValues(prefsWith({
        'Work': {'address': 'Old Work, Jodhpur', 'lat': 26.2, 'lng': 73.0},
        'Office': {'address': 'Office, Jodhpur', 'lat': 26.25, 'lng': 73.02},
      }).cast<String, Object>());
      server.savedPlaces = {'home': {'address': 'Server Home, Jodhpur', 'lat': 26.29, 'lng': 73.03}, 'work': null};
      await open(tester);
      expect(find.byKey(const ValueKey('fav-Home')), findsOneWidget);
      expect(find.byKey(const ValueKey('fav-add-Work')), findsOneWidget);
      expect(find.byKey(const ValueKey('fav-Office')), findsOneWidget, reason: 'Office stays on the phone');
      final saved = FavouritePlace.decodeAll((await SharedPreferences.getInstance()).getString('fav_locations'));
      expect(saved['Home']?.address, 'Server Home, Jodhpur', reason: 'the phone keeps a copy');
      expect(saved.containsKey('Work'), isFalse);
      expect(puts(), isEmpty);
      await teardown(tester);
    });

    testWidgets('saving Work sends it; a long press removes it, on the server too', (tester) async {
      SharedPreferences.setMockInitialValues(prefsWith({}).cast<String, Object>());
      server.savedPlaces = {'home': null, 'work': null};
      await open(tester);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('fav-add-Work')));
        await advance(tester, 600);
        await tester.tap(find.byKey(const ValueKey('save-fav-save')));
        await advance(tester, 600);
      });
      expect(puts(), [
        {'work': {'address': _gpsAddr, 'lat': _gps.latitude, 'lng': _gps.longitude}},
      ]);
      await act(() async {
        await tester.longPress(find.byKey(const ValueKey('fav-Work')));
        await advance(tester, 600);
      });
      expect(find.text('Remove saved Work?'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('fav-remove-confirm')));
        await advance(tester, 600);
      });
      expect(puts().last, {'work': null});
      expect(find.byKey(const ValueKey('fav-add-Work')), findsOneWidget);
      final saved = FavouritePlace.decodeAll((await SharedPreferences.getInstance()).getString('fav_locations'));
      expect(saved.containsKey('Work'), isFalse);
      await teardown(tester);
    });

    testWidgets("no answer from the server: the phone's places stay", (tester) async {
      SharedPreferences.setMockInitialValues(prefsWith({
        'Home': {'address': 'Paota Circle, Jodhpur', 'lat': 26.29, 'lng': 73.03},
      }).cast<String, Object>());
      server.savedPlaces = null; // {}: not a saved-places answer
      await open(tester);
      expect(find.byKey(const ValueKey('fav-Home')), findsOneWidget);
      await teardown(tester);
    });
  });
}
