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
import 'package:customer_app/screens/rental_screen.dart';
import 'package:customer_app/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Rental: "Now" (default) books for the current time — no date or time to
// pick, and no departureAt is sent (the server prices and dispatches it now).
// "Schedule" shows the date + time pickers; both are required and the start
// must be at least kRentalScheduleLead ahead, else a friendly message and no
// booking.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);
final requests = <http.Request>[];

Future<http.Response> _handle(http.Request req) async {
  requests.add(req);
  final p = req.url.path;
  if (p.endsWith('/places/reverse')) return _json({'address': 'Sadar, Rajkot'});
  if (p.endsWith('/rental/packages')) {
    return _json({'available': true, 'packages': [
      {'vehicleTypeName': 'Cab', 'hours': 4, 'km': 40, 'basePrice': 848, 'capacity': 4,
        'extraHourRate': 180, 'extraKmRate': 14, 'imageUrl': ''},
    ]});
  }
  if (p.endsWith('/rides/book')) return _json({'ride': {'id': 'ride1', 'otp': '4821'}});
  if (p.endsWith('/rides/ride1')) {
    return _json({'_id': 'ride1', 'status': 'pending', 'service': 'rental', 'uiPhase': 'finding',
      'pickupLat': 28.495, 'pickupLng': 77.0895, 'dropLat': 28.495, 'dropLng': 77.0895, 'fare': 848});
  }
  if (p.endsWith('/payment/config')) return _json({'razorpay': {'enabled': false}, 'walletEnabled': true});
  return _json({});
}

Widget _app(Widget home) => MultiProvider(
  providers: [
    ChangeNotifierProvider(create: (_) => UserProvider()),
    ChangeNotifierProvider(create: (_) => ThemeProvider()),
  ],
  child: MaterialApp(theme: AppTheme.lightTheme, home: home),
);

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _gps() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled': return true;
      case 'checkPermission':
      case 'requestPermission': return 3;
      case 'getCurrentPosition':
      case 'getLastKnownPosition':
        return <String, dynamic>{
          'latitude': 28.4950, 'longitude': 77.0895, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
          'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
  while (tester.takeException() != null) {}
}

List<http.Request> _books() => requests.where((r) => r.url.path.endsWith('/rides/book')).toList();

void main() {
  setUp(() {
    requests.clear();
    SharedPreferences.setMockInitialValues({'token': 't'});
    _gps();
  });

  group('rentalScheduleProblem', () {
    final now = DateTime(2026, 11, 27, 14, 0);
    test('both are required', () {
      expect(rentalScheduleProblem(null, null, now), contains('Choose a date and a time'));
      expect(rentalScheduleProblem(DateTime(2026, 11, 27), null, now), 'Choose a time for your rental.');
      expect(rentalScheduleProblem(null, const TimeOfDay(hour: 18, minute: 0), now), 'Choose a date for your rental.');
    });
    test('a time that has passed, or is too soon, is refused with a reason', () {
      expect(rentalScheduleProblem(DateTime(2026, 11, 27), const TimeOfDay(hour: 13, minute: 30), now), contains('already passed'));
      expect(rentalScheduleProblem(DateTime(2026, 11, 27), const TimeOfDay(hour: 14, minute: 0), now), contains('already passed'));
      expect(rentalScheduleProblem(DateTime(2026, 11, 27), const TimeOfDay(hour: 14, minute: 10), now),
          'Schedule at least 15 minutes ahead, or choose Now to start right away.');
    });
    test('far enough ahead (also across midnight) is fine', () {
      expect(rentalScheduleProblem(DateTime(2026, 11, 27), const TimeOfDay(hour: 14, minute: 15), now), isNull);
      expect(rentalScheduleProblem(DateTime(2026, 11, 28), const TimeOfDay(hour: 0, minute: 5), DateTime(2026, 11, 27, 23, 40)), isNull);
      expect(rentalScheduleProblem(DateTime(2026, 11, 28), const TimeOfDay(hour: 9, minute: 0), now), isNull);
    });
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(392, 850);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(const RentalScreen()));
    await wait(tester, 1000);
  }

  Future<void> pickCab(WidgetTester tester) async {
    await tester.scrollUntilVisible(find.text('Cab'), 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Cab'));
    await wait(tester, 200);
    await tester.tap(find.text('Cab'));
    await wait(tester, 200);
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.text('Book Package · ₹848'));
    await wait(tester, 600);
    await tester.ensureVisible(find.text('Confirm Booking'));
    await tester.tap(find.text('Confirm Booking'));
    await wait(tester, 1000);
  }

  testWidgets('Now is the default: no date/time pickers, and no departureAt is sent', (tester) async {
    await http.runWithClient(() async {
      await open(tester);
      expect(find.text('Now'), findsOneWidget);
      expect(find.text('Schedule'), findsOneWidget);
      expect(find.byKey(const ValueKey('rental-date')), findsNothing);
      expect(find.byKey(const ValueKey('rental-time')), findsNothing);
      await pickCab(tester);
      // No admin picture for the type: Gora's own cab, in the row and the summary.
      List<String> cabs() => tester
          .widgetList<Image>(find.byType(Image))
          .map((i) => i.image)
          .whereType<AssetImage>()
          .map((a) => a.assetName)
          .where((n) => n == 'assets/images/vehicles/cab.webp')
          .toList();
      expect(cabs(), hasLength(1));
      await tester.tap(find.text('Book Package · ₹848'));
      await wait(tester, 600);
      expect(find.text('Starting now'), findsOneWidget);
      expect(cabs(), hasLength(2), reason: 'the booking summary shows it too');
      await tester.ensureVisible(find.text('Confirm Booking'));
      await tester.tap(find.text('Confirm Booking'));
      await wait(tester, 1000);
    }, () => MockClient(_handle));
    final body = jsonDecode(_books().single.body) as Map<String, dynamic>;
    expect(body['service'], 'rental');
    expect(body.containsKey('departureAt'), isFalse, reason: 'Now: the server takes the current time');
    await _teardown(tester);
  });

  testWidgets('Schedule without a date and time: says so, nothing is booked', (tester) async {
    await http.runWithClient(() async {
      await open(tester);
      await tester.tap(find.text('Schedule'));
      await wait(tester, 200);
      expect(find.byKey(const ValueKey('rental-date')), findsOneWidget);
      expect(find.byKey(const ValueKey('rental-time')), findsOneWidget);
      expect(find.text('At least 15 minutes from now'), findsOneWidget);
      await pickCab(tester);
      await tester.tap(find.text('Book Package · ₹848'));
      await wait(tester, 400);
    }, () => MockClient(_handle));
    expect(find.text('Confirm your rental'), findsNothing, reason: 'the confirm sheet does not open');
    expect(find.textContaining('Choose a date and a time for your rental'), findsWidgets);
    expect(_books(), isEmpty);
    await _teardown(tester);
  });

  testWidgets('Schedule: date + time picked → departureAt is that local time in UTC; back to Now sends none', (tester) async {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    await http.runWithClient(() async {
      await open(tester);
      await tester.tap(find.text('Schedule'));
      await wait(tester, 200);
      // Date: tomorrow, typed in the picker's input mode (no month paging).
      await tester.tap(find.byKey(const ValueKey('rental-date')));
      await wait(tester, 400);
      await tester.tap(find.byIcon(Icons.edit_outlined));
      await wait(tester, 300);
      final mm = tomorrow.month.toString().padLeft(2, '0'), dd = tomorrow.day.toString().padLeft(2, '0');
      await tester.enterText(find.byType(TextField).last, '$mm/$dd/${tomorrow.year}');
      await tester.tap(find.text('OK'));
      await wait(tester, 400);
      // Time: the picker's suggestion (comfortably ahead).
      await tester.tap(find.byKey(const ValueKey('rental-time')));
      await wait(tester, 400);
      await tester.tap(find.text('OK'));
      await wait(tester, 400);
      expect(find.byKey(const ValueKey('rental-schedule-error')), findsNothing);
      await pickCab(tester);
      await tester.tap(find.text('Book Package · ₹848'));
      await wait(tester, 600);
      expect(find.text('Starting now'), findsNothing);
      await tester.ensureVisible(find.text('Confirm Booking'));
      await tester.tap(find.text('Confirm Booking'));
      await wait(tester, 1000);
    }, () => MockClient(_handle));
    final body = jsonDecode(_books().single.body) as Map<String, dynamic>;
    final at = DateTime.parse(body['departureAt'] as String);
    expect(at.isUtc, isTrue);
    final local = at.toLocal();
    expect(DateTime(local.year, local.month, local.day), tomorrow);
    expect(local.difference(DateTime.now()) > kRentalScheduleLead, isTrue);
    await _teardown(tester);
  });

  testWidgets('a picked schedule switched back to Now is not sent', (tester) async {
    await http.runWithClient(() async {
      await open(tester);
      await tester.tap(find.text('Schedule'));
      await wait(tester, 200);
      await tester.tap(find.byKey(const ValueKey('rental-time')));
      await wait(tester, 400);
      await tester.tap(find.text('OK'));
      await wait(tester, 300);
      await tester.tap(find.text('Now'));
      await wait(tester, 200);
      expect(find.byKey(const ValueKey('rental-time')), findsNothing);
      await pickCab(tester);
      await confirm(tester);
    }, () => MockClient(_handle));
    final body = jsonDecode(_books().single.body) as Map<String, dynamic>;
    expect(body.containsKey('departureAt'), isFalse);
    await _teardown(tester);
  });
}
