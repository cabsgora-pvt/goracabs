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
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/location_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/ride_ui/ride_actions.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Taxi booking, items 4 and 5:
//  4  the estimate's "not available" / "service off" / error / no answer are
//     said, with Retry — no placeholder rows priced "—" to choose and book;
//     Choose / Book stay off until a real, priced list for this pickup;
//  5  no pickup (GPS off and none chosen) is "Set your pickup", never a ride
//     priced from the map's starting point (New Delhi).
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

/// What /fare/estimate does in a test.
late Future<http.Response> Function(http.Request req) estimate;
final requests = <http.Request>[];
List<http.Request> estimates() => requests.where((r) => r.url.path.endsWith('/fare/estimate')).toList();

http.Response _priced() => _json({
      'available': true, 'distance': 6.2, 'duration': 14,
      'vehicles': [{'name': 'Bike', 'fare': 120, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q1'}],
    });

final _api = MockClient((req) async {
  requests.add(req);
  final p = req.url.path;
  if (p.endsWith('/fare/estimate')) return estimate(req);
  if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
  return _json({});
});

Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => _api);

Widget _app({bool withPickup = true}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: withPickup
            ? const TaxiBookingScreen(
                fromLocation: 'Navrangpura', toLocation: 'Bodakdev',
                initialPickupLat: 23.0225, initialPickupLng: 72.5714,
                hideLocationInputs: true, preselectedVehicle: 'Bike')
            : const TaxiBookingScreen(
                fromLocation: 'Current Location', toLocation: 'Bodakdev',
                hideLocationInputs: true, preselectedVehicle: 'Bike'),
      ),
    );

Future<void> advance(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> open(WidgetTester tester, {bool withPickup = true}) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  await act(() async {
    await tester.pumpWidget(_app(withPickup: withPickup));
    await advance(tester, 1200);
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await advance(tester, 300);
  });
}

/// The bottom button (Choose / Book).
PrimaryCtaBar cta(WidgetTester tester) => tester.widget<PrimaryCtaBar>(find.byType(PrimaryCtaBar));

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
  while (tester.takeException() != null) {}
}

void main() {
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);
  setUp(() {
    requests.clear();
    estimate = (_) async => _priced();
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    // GPS off; the "turn on location" explanation is answered "Not now".
    LocationService.explain = (_) async => false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });

  group('4 · fares', () {
    testWidgets('a priced list: Choose is on, and the estimate was asked with the token', (tester) async {
      await open(tester);
      expect(find.byKey(const ValueKey('fare-problem')), findsNothing);
      expect(cta(tester).label, 'Choose Bike');
      expect(cta(tester).onPressed, isNotNull);
      expect(estimates().first.headers['Authorization'], 'Bearer t');
      await teardown(tester);
    });

    testWidgets('service off: the server says why, nothing to choose; Retry brings the list back', (tester) async {
      estimate = (_) async => _json({
            'available': false, 'code': 'SERVICE_OFF',
            'message': 'This service is not available right now. Please try another service.',
          });
      await open(tester);
      expect(find.byKey(const ValueKey('fare-problem')), findsOneWidget);
      expect(find.text('This service is not available right now. Please try another service.'), findsOneWidget);
      expect(find.text('Choose Bike'), findsOneWidget);
      expect(cta(tester).onPressed, isNull, reason: 'no ride priced "—" to book');
      expect(find.textContaining('₹120'), findsNothing);

      estimate = (_) async => _priced();
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('fare-retry')));
        await advance(tester, 800);
      });
      expect(find.byKey(const ValueKey('fare-problem')), findsNothing);
      expect(cta(tester).onPressed, isNotNull);
      await teardown(tester);
    });

    testWidgets('no answer before any list: offline, with Retry; Choose stays off', (tester) async {
      estimate = (req) async => throw http.ClientException('Connection failed', req.url);
      await open(tester);
      expect(find.byKey(const ValueKey('fare-problem')), findsOneWidget);
      expect(find.text(ApiService.offlineMessage), findsOneWidget);
      expect(cta(tester).onPressed, isNull);
      expect(find.byKey(const ValueKey('fares-loading')), findsNothing, reason: 'not "Getting fares…" for good');

      estimate = (_) async => _priced();
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('fare-retry')));
        await advance(tester, 800);
      });
      expect(cta(tester).onPressed, isNotNull);
      await teardown(tester);
    });

    testWidgets('an error answer (429) or an empty list is said, not shown as rows', (tester) async {
      estimate = (_) async => _json({'error': 'Too many requests, please slow down', 'code': 'RATE_LIMITED'}, 429);
      await open(tester);
      expect(find.byKey(const ValueKey('fare-problem')), findsOneWidget);
      expect(cta(tester).onPressed, isNull);
      await tester.pumpWidget(const SizedBox.shrink());

      estimate = (_) async => _json({'available': true, 'vehicles': []});
      await open(tester);
      expect(find.text('No rides are available here right now.'), findsOneWidget);
      expect(cta(tester).onPressed, isNull);
      await teardown(tester);
    });

    testWidgets('while the first estimate is on its way: "Getting fares…" and Choose is off', (tester) async {
      estimate = (_) async {
        await Future<void>.delayed(const Duration(seconds: 3));
        return _priced();
      };
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
      await act(() async {
        await tester.pumpWidget(_app());
        await advance(tester, 600);
      });
      expect(find.byKey(const ValueKey('fares-loading')), findsOneWidget);
      expect(cta(tester).onPressed, isNull);
      await act(() => advance(tester, 3500));
      expect(find.byKey(const ValueKey('fares-loading')), findsNothing);
      expect(cta(tester).onPressed, isNotNull);
      await teardown(tester);
    });
  });

  group('5 · no pickup', () {
    testWidgets('GPS off and none chosen: "Set your pickup", no fares from the map start', (tester) async {
      await open(tester, withPickup: false);
      expect(find.byKey(const ValueKey('set-pickup')), findsOneWidget);
      expect(find.text('Set your pickup'), findsOneWidget);
      expect(estimates(), isEmpty, reason: 'nothing priced from New Delhi');
      expect(cta(tester).onPressed, isNull);
      await teardown(tester);
    });

    testWidgets('"Use current location" with GPS back on prices from the real fix', (tester) async {
      await open(tester, withPickup: false);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
        switch (call.method) {
          case 'isLocationServiceEnabled': return true;
          case 'checkPermission':
          case 'requestPermission': return 3;
          case 'getCurrentPosition':
          case 'getLastKnownPosition':
            return <String, dynamic>{
              'latitude': 22.3039, 'longitude': 70.8022, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
              'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch,
              'is_mocked': false,
            };
        }
        return null;
      });
      await act(() async {
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
        await tester.ensureVisible(find.byKey(const ValueKey('set-pickup-gps')));
        await advance(tester, 300);
        await tester.tap(find.byKey(const ValueKey('set-pickup-gps')));
        await advance(tester, 1500);
      });
      expect(find.byKey(const ValueKey('set-pickup')), findsNothing);
      expect(estimates(), isNotEmpty);
      final body = jsonDecode(estimates().last.body) as Map;
      expect(body['pickupLat'], closeTo(22.3039, 1e-6));
      expect(body['pickupLng'], closeTo(70.8022, 1e-6));
      await teardown(tester);
    });
  });
}
