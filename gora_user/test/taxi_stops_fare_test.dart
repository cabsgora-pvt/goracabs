import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/ride_booking.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

import 'taxi_ride_flow_test.dart' show FakeServer, advance;

// ─────────────────────────────────────────────────────────────────────────────
// Item 11 (review 2026-12-22): a taxi with an added stop was listed at its
// stop-less price (₹150) and then booked, silently, at the price with the stop
// (₹230). The list is now priced WITH the stops, so the list, the confirm step
// and the booking agree; and a fresh quote that differs from the price on
// screen is put to the rider ("₹X → ₹Y") before anything is booked.
// ─────────────────────────────────────────────────────────────────────────────

late FakeServer server;

/// /fare/estimate: ₹150 without stops, [withStops] with them. Everything else
/// is the shared fake server.
num withStops = 230;
final estimates = <Map<String, dynamic>>[];

MockClient client() {
  final base = server.client;
  return MockClient((req) async {
    if (req.url.path.endsWith('/fare/estimate')) {
      server.requests.add(req);
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      estimates.add(body);
      final stops = body['stops'];
      final has = stops is List && stops.isNotEmpty;
      return http.Response(jsonEncode({
        'available': true,
        'distance': has ? 9.4 : 6.2,
        'duration': has ? 28 : 14,
        'vehicles': [
          {'name': 'Bike', 'fare': has ? withStops : 150, 'etaMin': 3, 'capacity': 1,
            'quoteToken': has ? 'q-stops-$withStops' : 'q-nostops'},
        ],
      }), 200);
    }
    final copy = http.Request(req.method, req.url)
      ..headers.addAll(req.headers)
      ..bodyBytes = req.bodyBytes;
    return base.send(copy).then(http.Response.fromStream);
  });
}

Future<void> act(Future<void> Function() body) => http.runWithClient(body, client);

Widget screen() => MultiProvider(
  providers: [
    ChangeNotifierProvider(create: (_) => UserProvider()),
    ChangeNotifierProvider(create: (_) => ThemeProvider()),
  ],
  child: MaterialApp(
    theme: AppTheme.lightTheme,
    home: const TaxiBookingScreen(
        fromLocation: 'Current Location', hideLocationInputs: false, preselectedVehicle: 'Bike',
        initialPickupLat: 22.30, initialPickupLng: 70.80),
  ),
);

Finder stopField() =>
    find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Add stop 1 (address)');

/// Opens the screen, adds a stop (picked from the suggestions) and the drop,
/// and leaves the rider on the vehicle list.
Future<void> toListWithStop(WidgetTester tester) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  await act(() async {
    await tester.pumpWidget(screen());
    await advance(tester, const Duration(seconds: 1));
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await advance(tester, const Duration(milliseconds: 300));
    await tester.tap(find.text('Add stop'));
    await advance(tester, const Duration(milliseconds: 300));
    await tester.enterText(stopField(), 'Kalavad');
    await advance(tester, const Duration(milliseconds: 600));
    await tester.tap(find.text('Kalavad Road'));
    await advance(tester, const Duration(milliseconds: 600));
    await tester.enterText(find.widgetWithText(TextField, 'Where to?'), 'Race');
    await advance(tester, const Duration(milliseconds: 600));
    await tester.tap(find.text('Race Course'));
    await advance(tester, const Duration(milliseconds: 600));
    if (find.text('Confirm Location').evaluate().isNotEmpty) {
      await tester.tap(find.text('Confirm Location'));
    }
    await advance(tester, const Duration(seconds: 1));
  });
}

Future<void> bookFromList(WidgetTester tester) async {
  await act(() async {
    await tester.tap(find.text('Choose Bike'));
    await advance(tester, const Duration(milliseconds: 600));
    await tester.tap(find.text('Book Bike'));
    await advance(tester, const Duration(seconds: 1));
  });
}

Iterable<http.Request> books() => server.requests.where((r) => r.url.path.endsWith('/rides/book'));

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
  while (tester.takeException() != null) {}
}

void main() {
  setUp(() {
    server = FakeServer();
    withStops = 230;
    estimates.clear();
    SharedPreferences.setMockInitialValues({'token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });

  testWidgets('with a stop the list shows the stop-inclusive price, and that price is the one booked', (tester) async {
    await toListWithStop(tester);
    // The estimate behind the list was asked with the stop.
    final listed = estimates.last;
    expect((listed['stops'] as List).single, {'lat': 22.28, 'lng': 70.76});
    expect(find.text('₹230'), findsWidgets, reason: 'the price with the stop');
    expect(find.text('₹150'), findsNothing, reason: 'never the stop-less price');

    await bookFromList(tester);
    expect(find.byKey(const ValueKey('fare-changed-dialog')), findsNothing, reason: 'the price on screen is the quote');
    final body = jsonDecode(books().single.body) as Map<String, dynamic>;
    expect(body['fare'], 230);
    expect(body['quoteToken'], 'q-stops-230', reason: 'the quote signed with the stop');
    expect((body['stops'] as List).single['lat'], 22.28);
    expect(find.byType(ActiveRideScreen), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('"Try again" whose fresh quote is higher asks "₹230 → ₹260" first; Cancel books nothing', (tester) async {
    await toListWithStop(tester);
    await bookFromList(tester);
    expect(books(), hasLength(1));
    final ride = tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen));
    expect(ride.rebook, isNotNull);

    // The same trip, booked again later: the price has moved meanwhile.
    withStops = 260;
    final ctx = tester.element(find.byType(ActiveRideScreen));
    String? id = 'unset';
    await act(() async {
      bookAndTrack(ctx, book: ride.rebook!, freshQuote: true).then((v) => id = v);
      await advance(tester, const Duration(seconds: 1));
    });
    expect(find.byKey(const ValueKey('fare-changed-dialog')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('fare-changed-amounts'))).data, '₹230 → ₹260');
    expect(books(), hasLength(1), reason: 'nothing booked while the rider decides');

    await act(() async {
      await tester.tap(find.byKey(const ValueKey('fare-changed-cancel')));
      await advance(tester, const Duration(milliseconds: 600));
    });
    expect(id, isNull);
    expect(books(), hasLength(1), reason: 'Cancel books nothing');
    await teardown(tester);
  });

  testWidgets('Continue on the new fare books at exactly the new quote', (tester) async {
    await toListWithStop(tester);
    await bookFromList(tester);
    final ride = tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen));
    withStops = 260;
    final ctx = tester.element(find.byType(ActiveRideScreen));
    await act(() async {
      bookAndTrack(ctx, book: ride.rebook!, freshQuote: true);
      await advance(tester, const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey('fare-changed-continue')));
      await advance(tester, const Duration(seconds: 1));
    });
    expect(books(), hasLength(2));
    final body = jsonDecode(books().last.body) as Map<String, dynamic>;
    expect(body['fare'], 260);
    expect(body['quoteToken'], 'q-stops-260');
    await teardown(tester);
  });

  testWidgets('a fresh quote at the same price books straight away (no question)', (tester) async {
    await toListWithStop(tester);
    await bookFromList(tester);
    final ride = tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen));
    final ctx = tester.element(find.byType(ActiveRideScreen));
    await act(() async {
      bookAndTrack(ctx, book: ride.rebook!, freshQuote: true);
      await advance(tester, const Duration(seconds: 1));
    });
    expect(find.byKey(const ValueKey('fare-changed-dialog')), findsNothing);
    expect(books(), hasLength(2));
    expect((jsonDecode(books().last.body) as Map)['fare'], 230);
    await teardown(tester);
  });

  test('stopsQuoteKey: same points give the same key, any change another', () {
    final a = [{'lat': 22.28, 'lng': 70.76}];
    expect(stopsQuoteKey(a), stopsQuoteKey([{'lat': 22.28, 'lng': 70.76, 'address': 'x'}]));
    expect(stopsQuoteKey(const []), '');
    expect(stopsQuoteKey(a), isNot(stopsQuoteKey([{'lat': 22.29, 'lng': 70.76}])));
    expect(stopsQuoteKey([...a, {'lat': 22.3, 'lng': 70.7}]), isNot(stopsQuoteKey(a)));
  });
}
