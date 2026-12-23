import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/foreground_push.dart';
import 'package:customer_app/services/push_open.dart';
import 'package:customer_app/utils/rating_prompt.dart';
import 'package:customer_app/utils/ride_payable.dart';

import 'active_ride_screen_test.dart' show kCommon, pumpRide, rideJson, teardown;
import 'an3_1223_scheduled_ticket_push_wallet_test.dart' show acceptedFor;
import 'home_session_fixes_test.dart' as home;

// ─────────────────────────────────────────────────────────────────────────────
// Live test, 2026-12-23 (rider 1.8.8+32):
//  1  A cash ride the captain closed with "Collect Fare" (the server marks it
//     paid) said "Please pay ₹90 in cash to your driver." on the rating
//     screen — right after the rider had paid, now that the "Trip completed"
//     push opens the ride screen. paymentOutcome now says "Paid ₹90 in cash
//     to your driver." for a paid cash ride (nothing when ₹0 was due); an
//     unpaid one still asks, and a wallet ride switched to cash is unchanged.
//     Home's "rate your last trip" says the same for a paid cash trip.
//  2  A ride accepted days ahead read "Pickup at Tomorrow, 5:19 PM": it is now
//     "Pickup: Tomorrow, 5:19 PM", in all six languages.
// ─────────────────────────────────────────────────────────────────────────────

Map<String, String> _json(String code) =>
    (jsonDecode(File('assets/l10n/$code.json').readAsStringSync()) as Map).map((k, v) => MapEntry('$k', '$v'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => L10n.debugSet('en'));

  // ── 1 · a paid cash ride is "Paid", not "Please pay" ───────────────────────
  group('1 · paymentOutcome: a cash ride the captain collected', () {
    test('cash, paid (Collect Fare): "Paid ₹90 in cash", never "Please pay"', () {
      final r = {'paymentMode': 'cash', 'paymentStatus': 'paid', 'amountDue': 90};
      expect(paymentOutcome(r), 'Paid ₹90 in cash to your driver.');
    });

    test('cash on delivery, paid: the same', () {
      expect(paymentOutcome({'paymentMode': 'cod', 'paymentStatus': 'paid', 'amountDue': 140}),
          'Paid ₹140 in cash to your driver.');
    });

    test('cash, paid, nothing was due (coupon / split covered it): nothing to say', () {
      expect(paymentOutcome({'paymentMode': 'cash', 'paymentStatus': 'paid', 'amountDue': 0}), isNull);
      expect(paymentOutcome({'paymentMode': 'cod', 'paymentStatus': 'paid', 'amountDue': 0}), isNull);
    });

    test('cash not yet paid: still "Please pay"', () {
      expect(paymentOutcome({'paymentMode': 'cash', 'paymentStatus': 'pending', 'amountDue': 90}),
          'Please pay ₹90 in cash to your driver.');
      expect(paymentOutcome({'paymentMode': 'cash', 'amountDue': 90}), 'Please pay ₹90 in cash to your driver.');
      expect(paymentOutcome({'paymentMode': 'cash', 'paymentStatus': 'pending', 'amountDue': 0}), isNull);
    });

    test('a wallet ride switched to cash is unchanged: told why until the cash is taken, then "Paid"', () {
      final r = {'paymentMode': 'cash', 'paymentSwitchedToCash': true, 'paymentStatus': 'paid', 'amountDue': 240};
      expect(paymentOutcome(r), contains('wallet balance was too low'));
      expect(paymentOutcome(r), contains('Please pay ₹240 to your driver'));
      expect(paymentOutcome({...r, 'cashCollectedAt': '2026-12-23T10:00:00Z'}), 'Paid ₹240 in cash to your driver.');
      expect(paymentOutcome({...r, 'cashCollectedAt': '2026-12-23T10:00:00Z', 'cashToCollect': 260}),
          'Paid ₹260 in cash to your driver.');
    });

    test('wallet and online rides are unchanged', () {
      expect(paymentOutcome({'paymentMode': 'wallet', 'riderWalletDebit': 240, 'paymentStatus': 'paid', 'amountDue': 240}),
          'Paid ₹240 from your Gora wallet.');
      expect(paymentOutcome({'paymentMode': 'online', 'paymentStatus': 'paid', 'amountDue': 300}), 'Paid ₹300 online.');
      expect(paymentOutcome({'paymentMode': 'online', 'paymentStatus': 'pending', 'amountDue': 300}), isNull);
    });

    test('"Paid {amount} in cash to your driver." is translated in all six languages', () {
      const key = 'Paid {amount} in cash to your driver.';
      L10n.debugSet('hi');
      expect(L10n.t(key), isNot(key));
      expect(L10n.t(key), contains('{amount}'));
      for (final c in ['gu', 'mr', 'pa', 'bn', 'raj']) {
        expect(_json(c)[key], isNotNull, reason: c);
        expect(_json(c)[key], contains('{amount}'), reason: c);
      }
    });
  });

  group('1 · the rating screen after a cash trip', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'token': 'test'});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async => true);
    });

    testWidgets('the ride screen (the "Trip completed" push opens it): "Paid ₹90 in cash"', (tester) async {
      final ride = rideJson(status: 'completed', uiPhase: 'completed')
        ..addAll({'paymentMode': 'cash', 'paymentStatus': 'paid', 'awaitingPayment': false, 'amountDue': 90});
      await pumpRide(tester, ride, kCommon, rideId: 'live-cash-paid');
      expect(find.byType(RatingScreen), findsOneWidget);
      expect(tester.widget<RatingScreen>(find.byType(RatingScreen)).paymentNote, 'Paid ₹90 in cash to your driver.');
      expect(find.text('Paid ₹90 in cash to your driver.'), findsOneWidget);
      expect(find.textContaining('Please pay'), findsNothing);
      await teardown(tester);
    });
  });

  group('1 · home: rating a cash trip that ended while the app was closed', () {
    Map<String, dynamic> done(String id, Map<String, dynamic> pay) => {
          '_id': id, 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab', 'fare': 90,
          'driverId': 'd1', 'driver': {'name': 'Ravi'}, 'driverRating': null,
          'completedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 40)).toIso8601String(),
          'createdAt': DateTime.now().toUtc().subtract(const Duration(minutes: 70)).toIso8601String(),
          ...pay,
        };

    setUp(() {
      home.requests.clear();
      home.profile = {'user': {'name': 'Asha', 'phone': '9000000001', 'hold': null}};
      home.profileStatus = 200;
      home.active = {'ride': null};
      home.history = [];
      SharedPreferences.setMockInitialValues({'user_token': 't'});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'),
          (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
      PushOpen.reset();
      ForegroundPush.reset();
      ApiService.serverClockOffset = null;
    });

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
      while (tester.takeException() != null) {}
    }

    testWidgets('paid cash: "Paid ₹90 in cash"', (tester) async {
      home.history = [done('live-h1', {'paymentMode': 'cash', 'paymentStatus': 'paid', 'amountDue': 90})];
      await home.openHome(tester);
      expect(find.byType(RatingScreen), findsOneWidget);
      expect(find.text('Paid ₹90 in cash to your driver.'), findsOneWidget);
      expect(find.textContaining('Please pay'), findsNothing);
      expect(await RatingPrompts.asked('live-h1'), isTrue);
      await close(tester);
    });

    testWidgets('a long-over cash trip never says "Please pay": unpaid, or switched to cash and not marked taken',
        (tester) async {
      for (final pay in [
        {'paymentMode': 'cash', 'paymentStatus': 'pending', 'amountDue': 90},
        {'paymentMode': 'cash', 'paymentSwitchedToCash': true, 'paymentStatus': 'paid', 'amountDue': 90},
      ]) {
        final id = 'live-h-${pay.length}';
        home.history = [done(id, pay)];
        await home.openHome(tester);
        expect(find.byType(RatingScreen), findsOneWidget, reason: '$pay');
        expect(tester.widget<RatingScreen>(find.byType(RatingScreen)).paymentNote, isNull, reason: '$pay');
        expect(find.textContaining('Please pay'), findsNothing, reason: '$pay');
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await close(tester);
    });
  });

  // ── 2 · "Pickup: Tomorrow, 5:19 PM" ───────────────────────────────────────
  group('2 · a ride accepted days ahead: "Pickup: <when>"', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'user_token': 't', 'token': 't'});
      PushOpen.reset();
      ForegroundPush.reset();
      ApiService.serverClockOffset = null;
    });
    tearDown(() => ApiService.serverClockOffset = null);

    testWidgets('tomorrow at 5:19 PM reads "Pickup: Tomorrow, 5:19 PM"', (tester) async {
      final n = DateTime.now();
      final at = DateTime(n.year, n.month, n.day + 1, 17, 19);
      final overflows = await pumpRide(tester, acceptedFor(at), const Size(400, 860));
      expect(overflows, isEmpty);
      expect(find.text('Captain assigned'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('scheduled-pickup-at'))).data, 'Pickup: Tomorrow, 5:19 PM');
      expect(find.textContaining('Pickup at'), findsNothing);
      await teardown(tester);
    });

    testWidgets('in Hindi: "पिकअप: कल, …"', (tester) async {
      L10n.debugSet('hi');
      final n = DateTime.now();
      final at = DateTime(n.year, n.month, n.day + 1, 17, 19);
      await pumpRide(tester, acceptedFor(at), const Size(400, 860));
      final text = tester.widget<Text>(find.byKey(const ValueKey('scheduled-pickup-at'))).data!;
      expect(text, startsWith('पिकअप: '));
      expect(text, endsWith('5:19 PM'));
      await teardown(tester);
    });

    test('the new string is in all six languages and the old one is gone', () {
      L10n.debugSet('hi');
      expect(L10n.f('Pickup: {time}', {'time': 'X'}), 'पिकअप: X');
      expect(hiStrings.containsKey('Pickup at {time}'), isFalse);
      for (final c in ['gu', 'mr', 'pa', 'bn', 'raj']) {
        final m = _json(c);
        expect(m['Pickup: {time}'], isNotNull, reason: c);
        expect(m['Pickup: {time}'], contains('{time}'), reason: c);
        expect(m.containsKey('Pickup at {time}'), isFalse, reason: c);
      }
      expect(File('lib/screens/active_ride_screen.dart').readAsStringSync(), isNot(contains("'Pickup at {time}'")));
    });
  });
}
