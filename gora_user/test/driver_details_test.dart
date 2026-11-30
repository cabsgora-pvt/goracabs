import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/trip_detail_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

import 'active_ride_screen_test.dart' as ar;

// Item 15: the driver's full details on the live ride (booked, coming to
// pickup, on the trip) and in Trip details, with a tap-to-open sheet.

Widget _app(Widget child) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: child),
    );

void _size(WidgetTester tester, [Size size = const Size(400, 1600)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Map<String, dynamic> _withFullDriver(Map<String, dynamic> ride) {
  final d = Map<String, dynamic>.from(ride['driver'] as Map)
    ..['rating'] = 4.8
    ..['totalRides'] = 1240
    ..['joinedAt'] = '2025-03-10T08:00:00.000Z'
    ..['vehicleYear'] = 2022;
  return {...ride, 'driver': d};
}

void main() {
  group('DriverDetails', () {
    test('from the API: trips, since, model with year, plate', () {
      final d = DriverDetails.fromApi({
        'name': ' Ramesh Kumar ', 'rating': 4.6, 'totalRides': 12, 'joinedAt': '2025-03-10T08:00:00.000Z',
        'vehicleTypeName': 'Prime SUV', 'vehicleModel': 'Innova Crysta', 'vehicleYear': 2021, 'vehicleNumber': 'RJ19 UB 7788',
      });
      expect(d.name, 'Ramesh Kumar');
      expect(d.trips, 12);
      expect(d.onGoraSince, 'On Gora since Mar 2025');
      expect(d.modelLine, 'Innova Crysta · 2021');
      expect(d.vehicleType, 'Prime SUV');
      expect(d.plate, 'RJ19 UB 7788');
      expect(d.drivesYourCar, isFalse);
    });

    test('old server: years fallback, never "0 years"; hire hides the vehicle', () {
      expect(DriverDetails.fromApi({'name': 'A', 'yearsActive': 2}).onGoraSince, '2 years on Gora');
      expect(DriverDetails.fromApi({'name': 'A', 'yearsActive': 0}).onGoraSince, '');
      final hire = DriverDetails.fromApi({'name': 'A', 'vehicleModel': 'Dzire', 'vehicleNumber': 'X1'}, ride: {'service': 'hire_driver'});
      expect(hire.drivesYourCar, isTrue);
      expect(hire.plate, '');
      expect(hire.modelLine, '');
      expect(DriverDetails.fromApi(null, ride: {'driverName': 'Suresh'}).name, 'Suresh');
    });
  });

  group('live ride: the full card in every phase', () {
    setUp(() => SharedPreferences.setMockInitialValues({'token': 'test'}));

    for (final phase in const ['assigned', 'arrived', 'ongoing']) {
      testWidgets('$phase: plate, trips, details link; tap opens the sheet with call + message', (tester) async {
        final status = phase == 'assigned' ? 'accepted' : phase;
        final ride = _withFullDriver(ar.rideJson(status: status, uiPhase: phase));
        final overflows = await ar.pumpRide(tester, ride, ar.kSmall);
        expect(overflows, isEmpty);
        // The sheet is a lazy list: bring the driver card into view first.
        await tester.scrollUntilVisible(find.byKey(const ValueKey('driver_card_tap')), 200,
            scrollable: find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first);
        await tester.pump(const Duration(milliseconds: 300));
        // Full card (also while the trip is under way): the plate box, not a
        // plate folded into the model line.
        expect(find.byType(PlateBox), findsWidgets);
        expect(find.textContaining('1,240 trips'), findsOneWidget);
        expect(find.byKey(const ValueKey('driver_details_link')), findsOneWidget);
        await ar.act(() async {
          await tester.ensureVisible(find.byKey(const ValueKey('driver_card_tap')));
          await tester.tap(find.byKey(const ValueKey('driver_card_tap')));
          await tester.pump(const Duration(milliseconds: 600));
        });
        expect(find.byKey(const ValueKey('driver-details-name')), findsOneWidget);
        expect(find.text('1,240'), findsOneWidget);
        expect(find.text('Mahindra XUV700 AX7 Luxury · 2022'), findsWidgets);
        expect(find.text('On Gora since Mar 2025'), findsWidgets);
        expect(find.byTooltip('Call driver'), findsWidgets);
        expect(find.byTooltip('Message driver'), findsWidgets);
        await ar.teardown(tester);
      });
    }
  });

  group('trip details', () {
    setUp(() => SharedPreferences.setMockInitialValues({'user_token': 'rider-token'}));

    testWidgets('full driver card; tap opens details without call/message', (tester) async {
      _size(tester);
      await tester.pumpWidget(_app(const TripDetailScreen(ride: {
        'id': 'r-1', 'service': 'taxi', 'status': 'Completed', 'paymentStatus': 'paid', 'paymentMode': 'cash',
        'from': 'Paota, Jodhpur', 'to': 'Station Rd, Jodhpur', 'baseFare': 200, 'tip': 0, 'total': 200,
        'pickupLat': 26.29, 'pickupLng': 73.02, 'dropLat': 26.28, 'dropLng': 73.03,
        'driver': 'Ramesh Kumar', 'driverRatingVal': 4.6, 'vehicleType': 'Prime Sedan',
        'driverInfo': {
          'name': 'Ramesh Kumar', 'rating': 4.6, 'totalRides': 12, 'joinedAt': '2025-03-10T08:00:00.000Z',
          'vehicleTypeName': 'Prime Sedan', 'vehicleModel': 'Hyundai Aura', 'vehicleYear': 2022, 'vehicleNumber': 'RJ19 AB 1234',
        },
      })));
      await tester.pump();
      expect(find.byKey(const ValueKey('trip-driver-card')), findsOneWidget);
      expect(find.text('RJ19 AB 1234'), findsOneWidget);
      expect(find.textContaining('12 trips'), findsOneWidget);
      expect(find.text('Prime Sedan · Hyundai Aura · 2022'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('driver_card_tap')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('driver-details-name')), findsOneWidget);
      expect(find.byKey(const ValueKey('driver-details-model')), findsOneWidget);
      expect(find.text('On Gora since Mar 2025'), findsWidgets);
      expect(find.byTooltip('Call driver'), findsNothing, reason: 'a past trip has no call');
      expect(find.byTooltip('Message driver'), findsNothing);
    });

    testWidgets('older history row (no driverInfo) still shows the card', (tester) async {
      _size(tester);
      await tester.pumpWidget(_app(const TripDetailScreen(ride: {
        'id': 'r-2', 'service': 'taxi', 'status': 'Completed', 'paymentStatus': 'paid',
        'from': 'A', 'to': 'B', 'baseFare': 120, 'total': 120,
        'pickupLat': 26.29, 'pickupLng': 73.02, 'dropLat': 26.28, 'dropLng': 73.03,
        'driver': 'Suresh', 'driverVehicleModel': 'Dzire', 'driverVehicleNumber': 'GJ03 AB 1', 'driverRatingVal': 4.2,
      })));
      await tester.pump();
      expect(find.text('Suresh'), findsOneWidget);
      expect(find.text('GJ03 AB 1'), findsOneWidget);
    });
  });
}
