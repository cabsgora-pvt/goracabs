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
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/outstation_confirm.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 12 (review 2026-12-22): the round trip's "Schedule" sheet wrote each
// picked date onto the trip at once, while the prices stayed those of the old
// dates (only Confirm re-priced). Swiped down, a 3-day round trip was booked
// on a 1-day quote and the other days' km billed as extra km.
//
// Now the sheet edits copies: only Confirm sets the dates (and prices them);
// a dismissal changes nothing. A round trip is never paid or booked on dates
// other than its quote's, and the summary says how many days it is.
// ─────────────────────────────────────────────────────────────────────────────

const _pickup = 'DLF Cyber City, Sector 24, Gurugram, Haryana 122002';
const _drop = 'Hawa Mahal Road, Badi Choupad, Jaipur, Rajasthan 302002';

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

/// The server's day count (goraadmin lib/round-trip), written out again here.
int? serverDays(String? dep, String? ret) {
  if (dep == null || ret == null) return null;
  final a = DateTime.parse(dep), b = DateTime.parse(ret);
  if (!b.isAfter(a)) return null;
  int day(DateTime d) => (d.millisecondsSinceEpoch + 330 * 60 * 1000) ~/ (24 * 3600 * 1000);
  return day(b) - day(a) + 1;
}

final estimates = <Map<String, dynamic>>[];
final booked = <Map<String, dynamic>>[];

/// A round trip costs ₹4000 a day (1 day without dates); one-way ₹5400.
MockClient server() => MockClient((req) async {
      final p = req.url.path;
      if (p.endsWith('/places/reverse')) return _json({'address': _pickup});
      if (p.endsWith('/places/autocomplete')) {
        return _json({'predictions': [
          {'placeId': 'hawa', 'description': _drop, 'mainText': 'Hawa Mahal', 'secondaryText': 'Badi Choupad, Jaipur, Rajasthan'},
        ]});
      }
      if (p.endsWith('/places/details')) return _json({'lat': 26.9239, 'lng': 75.8267, 'address': _drop});
      if (p.endsWith('/payment/config')) return _json({'razorpay': {'enabled': false}, 'walletEnabled': true});
      if (p.endsWith('/fare/estimate')) {
        final b = jsonDecode(req.body) as Map<String, dynamic>;
        estimates.add(b);
        final rt = b['tripType'] == 'round_trip';
        final days = rt ? (serverDays(b['departureAt'] as String?, b['returnAt'] as String?) ?? 1) : 1;
        final fare = rt ? 4000 * days : 5400;
        return _json({'available': true, 'oneWayKm': 268, 'oneWayMin': 310, 'vehicles': [
          {'name': 'SUV', 'capacity': 6, 'fare': fare, 'etaMin': 6, 'imageUrl': '',
            'quoteToken': rt ? 'q-SUV-rt-${days}d' : 'q-SUV', 'kmLimitPerDay': 300 * days,
            'breakdown': {'base': fare, 'days': days, 'kmLimit': 300 * days, 'extraKmRate': 13}},
        ]});
      }
      if (p.endsWith('/rides/book')) {
        booked.add(jsonDecode(req.body) as Map<String, dynamic>);
        return _json({'ride': {'id': 'r-rt-1', 'otp': '4821'}});
      }
      if (p.endsWith('/rides/r-rt-1')) {
        return _json({'_id': 'r-rt-1', 'service': 'outstation', 'status': 'pending', 'uiPhase': 'finding',
          'pickupAddress': _pickup, 'dropAddress': _drop, 'fare': 12000, 'paymentMode': 'cash',
          'pickupLat': 28.4950, 'pickupLng': 77.0895, 'dropLat': 26.9239, 'dropLng': 75.8267});
      }
      return _json({});
    });

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// Leave two days from now at noon, back two days later at noon: 3 days
// (noon, so the count is the same in any time zone within 12 h of India).
final now = DateTime.now();
final leave = DateTime(now.year, now.month, now.day + 2, 12);
final back = DateTime(now.year, now.month, now.day + 4, 12);

/// The date pickers, answered in turn from [picks].
List<DateTime?> picks = [];

Finder sheetList() => find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;

String pillText(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byKey(const ValueKey('booking-for-row')), matching: find.byType(Text)))
    .map((t) => t.data)
    .join(' | ');

/// To the vehicle list with Round trip chosen and its Schedule sheet open,
/// leave and return picked in it (not confirmed yet).
Future<void> toScheduleWithDates(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).at(1), 'Hawa Mahal');
  await wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal'));
  await wait(tester, 400);
  await tester.tap(find.text('Confirm Location'));
  await wait(tester, 1500);
  await tester.drag(sheetList(), const Offset(0, -600), warnIfMissed: false);
  await wait(tester, 400);
  await tester.tap(find.text('Round trip'));
  await wait(tester, 800);
  expect(find.text('Schedule round trip'), findsOneWidget, reason: 'choosing the trip type opens the sheet');
  picks = [leave, back];
  await tester.tap(find.byKey(const ValueKey('schedule-leave')));
  await wait(tester, 300);
  await tester.tap(find.byKey(const ValueKey('schedule-return')));
  await wait(tester, 300);
}

/// Picks the SUV and opens its confirm step (a round trip's list shows the
/// rate per km; the confirm step shows the trip's total).
Future<void> openConfirm(WidgetTester tester) async {
  await tester.scrollUntilVisible(find.text('SUV'), 150, scrollable: sheetList());
  await wait(tester, 300);
  await tester.tap(find.text('SUV').first);
  await wait(tester, 500);
  await tester.tap(find.text('Book Trip'));
  await wait(tester, 800);
}

/// Books the SUV, its confirm step showing [price] (Book Trip → Confirm Booking).
Future<void> book(WidgetTester tester, String price) async {
  await openConfirm(tester);
  expect(find.text(price), findsWidgets, reason: 'the price the rider confirms');
  await tester.tap(find.byKey(const ValueKey('os-book')));
  await wait(tester, 1500);
}

Widget app() => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: const OutstationScreen()),
    );

Future<void> run(WidgetTester tester, Future<void> Function() body) async {
  tester.view.physicalSize = const Size(392, 850);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await http.runWithClient(() async {
    await tester.pumpWidget(app());
    await wait(tester, 800);
    await body();
    await tester.pumpWidget(const SizedBox.shrink());
    await wait(tester, 1000);
  }, server);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    estimates.clear();
    booked.clear();
    picks = [];
    OutstationScreen.pickDateTime = (context, initial, first) async => picks.isEmpty ? null : picks.removeAt(0);
    SharedPreferences.setMockInitialValues({'token': 'test'});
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
  });

  testWidgets('the sheet shows the days before Confirm; swiped away, the trip keeps its dates and price', (tester) async {
    await run(tester, () async {
      await toScheduleWithDates(tester);
      expect(tester.widget<NoticeRow>(find.byKey(const ValueKey('schedule-days'))).text, 'Round trip of 3 days');
      final asked = estimates.length;

      // Dismissed (swipe down / Back) instead of Confirm.
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await wait(tester, 800);
      expect(find.text('Schedule round trip'), findsNothing);
      expect(pillText(tester), contains('now'), reason: 'no date was confirmed');
      expect(estimates.length, asked, reason: 'nothing to price again');

      // Booked as quoted: the 1-day round trip, with no return date.
      await book(tester, '₹4000');
      expect(booked, hasLength(1));
      expect(booked.single['returnAt'], isNull, reason: 'never the unconfirmed date');
      expect(booked.single['quoteToken'], 'q-SUV-rt-1d');
      expect(booked.single['fare'], 4000);
    });
  });

  testWidgets('Confirm sets the dates, prices the trip on them, and books those dates at that price', (tester) async {
    await run(tester, () async {
      await toScheduleWithDates(tester);
      await tester.tap(find.byKey(const ValueKey('schedule-confirm')));
      await wait(tester, 1500);
      final rt = estimates.lastWhere((e) => e['tripType'] == 'round_trip');
      expect(rt['departureAt'], leave.toUtc().toIso8601String());
      expect(rt['returnAt'], back.toUtc().toIso8601String());
      expect(pillText(tester), contains('· 3 days'), reason: 'the summary says the days');

      await book(tester, '₹12000');
      expect(booked, hasLength(1));
      final b = booked.single;
      expect(b['tripType'], 'round_trip');
      expect(b['departureAt'], rt['departureAt']);
      expect(b['returnAt'], rt['returnAt'], reason: 'the dates the quote was priced on');
      expect(b['quoteToken'], 'q-SUV-rt-3d');
      expect(b['fare'], 12000);
    });
  });

  testWidgets('the confirm step shows the return with its days', (tester) async {
    await run(tester, () async {
      await toScheduleWithDates(tester);
      await tester.tap(find.byKey(const ValueKey('schedule-confirm')));
      await wait(tester, 1500);
      await openConfirm(tester);
      expect(find.text('₹12000'), findsWidgets);
      expect(tester.widget<ScheduleLine>(find.byKey(const ValueKey('os-return'))).subtitle, 'Round trip of 3 days');
    });
  });

  testWidgets('dates changed since the price (trip type switched back and forth): priced again, nothing paid or booked',
      (tester) async {
    await run(tester, () async {
      await toScheduleWithDates(tester);
      await tester.tap(find.byKey(const ValueKey('schedule-confirm')));
      await wait(tester, 1500);
      // One-way clears the return; back to Round trip, its sheet swiped away.
      await tester.tap(find.text('One-way'));
      await wait(tester, 800);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await wait(tester, 600);
      await tester.tap(find.text('Round trip'));
      await wait(tester, 800);
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await wait(tester, 600);
      final asked = estimates.length;

      // The list still shows the 3-day price, but the trip has no return now.
      await book(tester, '₹12000');
      expect(booked, isEmpty, reason: 'not booked on dates its price was not for');
      expect(find.byKey(const ValueKey('os-dates-repriced')), findsOneWidget);
      expect(estimates.length, greaterThan(asked), reason: 'priced again on the dates the trip has');
      expect(estimates.last['returnAt'], isNull);
      await wait(tester, 6000);
      // Confirmed again: the price for the trip as it is now, and booked at it.
      await book(tester, '₹4000');
      expect(booked.single['returnAt'], isNull);
      expect(booked.single['quoteToken'], 'q-SUV-rt-1d');
    });
  });

  testWidgets('a return before the departure is refused in the sheet; nothing changes', (tester) async {
    await run(tester, () async {
      await toScheduleWithDates(tester);
      picks = [leave.subtract(const Duration(days: 1))];
      await tester.tap(find.byKey(const ValueKey('schedule-return')));
      await wait(tester, 300);
      await tester.tap(find.byKey(const ValueKey('schedule-confirm')));
      await wait(tester, 500);
      expect(tester.widget<NoticeRow>(find.byKey(const ValueKey('schedule-problem'))).text,
          'The return must be after you leave');
      expect(find.text('Schedule round trip'), findsOneWidget, reason: 'the sheet stays open');
      expect(estimates.where((e) => e['returnAt'] != null), isEmpty);
    });
  });

  group('round trip days', () {
    DateTime ist(int y, int m, int d, int h, [int min = 0]) =>
        DateTime.utc(y, m, d, h, min).subtract(const Duration(minutes: 330));

    test('counted like the server: calendar days in India, both ends included', () {
      expect(roundTripDaysOf(ist(2026, 12, 24, 9), ist(2026, 12, 26, 18)), 3);
      expect(roundTripDaysOf(ist(2026, 12, 24, 9), ist(2026, 12, 24, 20)), 1);
      expect(roundTripDaysOf(ist(2026, 12, 24, 23, 30), ist(2026, 12, 25, 0, 30)), 2, reason: 'past midnight is a new day');
      expect(roundTripDaysOf(ist(2026, 12, 24, 9), ist(2026, 12, 24, 8)), isNull);
      expect(roundTripDaysOf(null, ist(2026, 12, 24, 8)), isNull);
      expect(roundTripDaysOf(ist(2026, 1, 1, 9), ist(2026, 3, 1, 9)), kMaxRoundTripDays);
      for (final (a, b) in [(ist(2026, 12, 24, 9), ist(2026, 12, 26, 18)), (ist(2026, 12, 31, 23, 50), ist(2027, 1, 1, 0, 10))]) {
        expect(roundTripDaysOf(a, b), serverDays(a.toIso8601String(), b.toIso8601String()));
      }
    });

    test('the schedule needs a departure with a return, after it, within 30 days', () {
      final a = ist(2026, 12, 24, 9);
      expect(scheduleProblem(a, ist(2026, 12, 26, 9), roundTrip: true), isNull);
      expect(scheduleProblem(null, ist(2026, 12, 26, 9), roundTrip: true), 'Choose when you leave as well');
      expect(scheduleProblem(a, a, roundTrip: true), 'The return must be after you leave');
      expect(scheduleProblem(a, ist(2027, 2, 24, 9), roundTrip: true), 'A round trip can be at most 30 days');
      expect(scheduleProblem(a, null, roundTrip: true), isNull);
      expect(scheduleProblem(null, ist(2026, 12, 26, 9), roundTrip: false), isNull);
      expect(roundTripDaysLine(1), 'Round trip of 1 day');
      expect(roundTripDaysLine(4), 'Round trip of 4 days');
    });
  });
}
