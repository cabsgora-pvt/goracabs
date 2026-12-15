import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/services/payment_service.dart';

import 'active_ride_screen_test.dart' show ApiCall, act, kCommon, mockApi, pumpRide, rideJson, teardown;

// ─────────────────────────────────────────────────────────────────────────────
// Fix round s2 (rider 1.8.0), the live ride screen:
//  2   Razorpay took the money but Gora's confirmation got no answer
//      ("confirming later"): no Pay button (a second tap charged twice), a
//      "Confirming your payment…" panel, and the proof sent again every 10 s
//      while the screen is open.
//  3   the shared trip text carries the driver's phone, never the ride OTP.
//  C2  a ride booked for later is shown as scheduled whichever start field
//      its service uses (scheduledAt / departureAt / hireStartAt).
//  C5  the captain cancelled after accepting: back to the search, the old
//      driver gone from the sheet and the map, and one word about it.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> _pumpFor(WidgetTester tester, Duration d) => act(() async {
      for (var i = 0; i < d.inMilliseconds ~/ 500; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
    });

Set<Marker> _markers(WidgetTester tester) => tester.widget<GoogleMap>(find.byType(GoogleMap)).markers;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'token': 'test'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async => true);
  });

  // ── 2 · confirming later ──
  group('2 · a payment Razorpay took, Gora not yet confirmed', () {
    Map<String, dynamic> ended() => rideJson(status: 'completed', uiPhase: 'completed')
      ..addAll({'paymentMode': 'online', 'paymentStatus': 'pending', 'awaitingPayment': true,
        'fare': 900, 'totalFare': 900, 'couponDiscount': 50, 'amountDue': 850});

    final opened = <Map<String, dynamic>>[];
    setUp(() {
      opened.clear();
      PaymentService.openCheckout = (o) async {
        opened.add(o);
        return const CheckoutOutcome.paid(paymentId: 'pay_1', orderId: 'order_1', signature: 'sig_1');
      };
    });

    /// Verify answers [verify] in turn (the last repeats); a 200 marks the ride
    /// paid, as the server does.
    Future<http.Response?> Function(http.Request) payApi(Map<String, dynamic> ride, List<int> verify) {
      var n = 0;
      return (req) async {
        final p = req.url.path;
        if (p.endsWith('/payment/razorpay/order')) {
          return _json({'orderId': 'order_1', 'keyId': 'rzp_test', 'amount': 85000, 'currency': 'INR'});
        }
        if (p.endsWith('/payment/razorpay/verify')) {
          final status = verify[n < verify.length ? n : verify.length - 1];
          n++;
          if (status == 200) {
            ride.addAll({'paymentStatus': 'paid', 'awaitingPayment': false});
            return _json({'success': true});
          }
          return _json({'error': 'Bad gateway'}, status);
        }
        return null;
      };
    }

    testWidgets('no Pay button, "Confirming your payment…", the proof sent again every 10 s, then closed',
        (tester) async {
      final log = <ApiCall>[];
      final ride = ended();
      await pumpRide(tester, ride, kCommon, rideId: 's2-pay-1', log: log, override: payApi(ride, [502, 502, 200]));
      expect(find.text('Pay ₹850'), findsOneWidget);
      await act(() async {
        await tester.tap(find.text('Pay ₹850'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      });
      List<ApiCall> verifies() => log.where((c) => c.url.path.endsWith('/payment/razorpay/verify')).toList();
      expect(verifies(), hasLength(1));
      expect(find.byKey(const ValueKey('pay-confirming')), findsOneWidget);
      expect(find.text('Confirming your payment…'), findsOneWidget);
      expect(find.text('Pay ₹850'), findsNothing, reason: 'a second tap charged the rider twice');
      expect(find.byKey(const ValueKey('pay-error')), findsNothing);
      expect(find.byType(RatingScreen), findsNothing);

      await _pumpFor(tester, const Duration(seconds: 10));
      expect(verifies(), hasLength(2), reason: 'sent again after 10 s');
      expect(find.byKey(const ValueKey('pay-confirming')), findsOneWidget);
      expect(find.text('Pay ₹850'), findsNothing);

      await _pumpFor(tester, const Duration(seconds: 10));
      expect(verifies(), hasLength(3));
      expect(verifies().map((c) => (jsonDecode(c.body) as Map)['paymentId']).toSet(), {'pay_1'},
          reason: 'the same payment, never a new one');
      await _pumpFor(tester, const Duration(seconds: 4));
      expect(opened, hasLength(1), reason: 'one checkout');
      expect(find.byType(RatingScreen), findsOneWidget, reason: 'confirmed: the paid ride closes');
      expect(await PendingPaymentProofs.load(), isEmpty);
      await _pumpFor(tester, const Duration(seconds: 12));
      expect(verifies(), hasLength(3), reason: 'nothing is retried once it settled');
      await teardown(tester);
    });

    testWidgets('a proof for this ride still waiting when the screen opens: no Pay, it is confirmed from here',
        (tester) async {
      await PendingPaymentProofs.add(
          {'orderId': 'order_w', 'paymentId': 'pay_w', 'signature': 'sig_w', 'purpose': 'ride', 'rideId': 's2-pay-2'});
      final log = <ApiCall>[];
      final ride = ended();
      await pumpRide(tester, ride, kCommon, rideId: 's2-pay-2', log: log, override: payApi(ride, [200]));
      expect(find.byKey(const ValueKey('pay-confirming')), findsOneWidget);
      expect(find.text('Pay ₹850'), findsNothing);
      await _pumpFor(tester, const Duration(seconds: 11));
      final v = log.where((c) => c.url.path.endsWith('/payment/razorpay/verify')).toList();
      expect(v, hasLength(1));
      expect((jsonDecode(v.single.body) as Map)['paymentId'], 'pay_w');
      await _pumpFor(tester, const Duration(seconds: 4));
      expect(find.byType(RatingScreen), findsOneWidget);
      expect(opened, isEmpty);
      await teardown(tester);
    });

    testWidgets("another ride's waiting proof does not hide this ride's Pay", (tester) async {
      await PendingPaymentProofs.add(
          {'orderId': 'order_o', 'paymentId': 'pay_o', 'signature': 'sig_o', 'purpose': 'ride', 'rideId': 'other'});
      final ride = ended();
      await pumpRide(tester, ride, kCommon, rideId: 's2-pay-3', override: payApi(ride, [502]));
      expect(find.text('Pay ₹850'), findsOneWidget);
      expect(find.byKey(const ValueKey('pay-confirming')), findsNothing);
      await teardown(tester);
    });

    testWidgets('leaving the screen stops the retries', (tester) async {
      final log = <ApiCall>[];
      final ride = ended();
      await pumpRide(tester, ride, kCommon, rideId: 's2-pay-4', log: log, override: payApi(ride, [502]));
      await act(() async {
        await tester.tap(find.text('Pay ₹850'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      });
      await teardown(tester);
      final before = log.where((c) => c.url.path.endsWith('/verify')).length;
      await _pumpFor(tester, const Duration(seconds: 25));
      expect(log.where((c) => c.url.path.endsWith('/verify')).length, before);
    });
  });

  // ── 3 · share ──
  testWidgets('3 · the shared trip has the driver phone, never the OTP', (tester) async {
    final shared = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/share'), (call) async {
      shared.add(call);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
    for (final phase in [('accepted', 'assigned'), ('arrived', 'arrived'), ('ongoing', 'ongoing')]) {
      shared.clear();
      final ride = rideJson(status: phase.$1, uiPhase: phase.$2);
      await pumpRide(tester, ride, kCommon);
      await http.runWithClient(() async {
        await tester.tap(find.byTooltip('Share trip'));
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }, () => mockApi(ride));
      final text = (shared.single.arguments as Map)['text'] as String;
      expect(text, isNot(contains('4821')), reason: phase.$1);
      expect(text.toUpperCase(), isNot(contains('OTP')), reason: phase.$1);
      expect(text, contains('Driver phone: +91 98765 43210'), reason: phase.$1);
      expect(text, contains('/track/tok_ride123'));
      await teardown(tester);
    }
  });

  // ── C2 · scheduled, whichever field ──
  group('C2 · booked for later', () {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 9, 30);
    for (final (service, field) in [('outstation', 'departureAt'), ('hire_driver', 'hireStartAt'), ('taxi', 'scheduledAt')]) {
      testWidgets('$service with $field tomorrow: "Ride scheduled", not searching', (tester) async {
        final ride = rideJson(status: 'pending', uiPhase: 'finding', uiPhaseLabel: 'Finding a driver', service: service)
          ..addAll({field: tomorrow.toUtc().toIso8601String(), 'driver': null, 'upcoming': true});
        await pumpRide(tester, ride, kCommon);
        expect(find.text('Ride scheduled'), findsOneWidget);
        expect(find.text('Tomorrow, 9:30 AM'), findsOneWidget);
        await teardown(tester);
      });
    }

    testWidgets('an empty scheduledAt does not hide the departureAt behind it', (tester) async {
      final ride = rideJson(status: 'pending', uiPhase: 'finding', service: 'outstation')
        ..addAll({'scheduledAt': '', 'departureAt': tomorrow.toUtc().toIso8601String(), 'driver': null});
      await pumpRide(tester, ride, kCommon);
      expect(find.text('Ride scheduled'), findsOneWidget);
      await teardown(tester);
    });
  });

  // ── C5 · the captain cancelled ──
  group('C5 · reassigned', () {
    testWidgets('accepted → pending: back to the search, the driver gone, the word said once', (tester) async {
      final ride = rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way');
      await pumpRide(tester, ride, kCommon, rideId: 's2-re-1', settle: const Duration(seconds: 6));
      expect(find.byKey(const ValueKey('driver_full_name')), findsOneWidget);
      expect(_markers(tester).any((m) => m.markerId == const MarkerId('drv')), isTrue,
          reason: 'control: the driver is on the map');
      expect(find.byKey(const ValueKey('reassigned-notice')), findsNothing);

      // The server takes the captain off and finds another.
      ride
        ..['status'] = 'pending'
        ..['uiPhase'] = 'finding'
        ..['uiPhaseLabel'] = 'Finding a driver'
        ..['driver'] = null
        ..remove('driverPhone')
        ..['reassigned'] = true;
      await _pumpFor(tester, const Duration(seconds: 4));
      expect(find.byKey(const ValueKey('reassigned-notice')), findsOneWidget);
      expect(find.text('Your captain cancelled. Finding you another captain.'), findsOneWidget);
      expect(find.text('Looking for nearby drivers'), findsOneWidget);
      expect(find.byKey(const ValueKey('driver_full_name')), findsNothing);
      expect(_markers(tester).any((m) => m.markerId == const MarkerId('drv')), isFalse,
          reason: "the old captain's car is not left on the map");

      // Polls go on: said once, not every 3 s.
      await _pumpFor(tester, const Duration(seconds: 12));
      expect(find.byKey(const ValueKey('reassigned-notice')), findsNothing);
      expect(_markers(tester).any((m) => m.markerId == const MarkerId('drv')), isFalse);
      await teardown(tester);
    });

    testWidgets('opened on a ride already reassigned: the word once, not again on the next open', (tester) async {
      final ride = rideJson(status: 'pending', uiPhase: 'finding', uiPhaseLabel: 'Finding a driver')
        ..['driver'] = null
        ..['reassigned'] = true;
      await pumpRide(tester, ride, kCommon, rideId: 's2-re-2');
      expect(find.byKey(const ValueKey('reassigned-notice')), findsOneWidget);
      await teardown(tester);
      await pumpRide(tester, ride, kCommon, rideId: 's2-re-2');
      expect(find.byKey(const ValueKey('reassigned-notice')), findsNothing);
      await teardown(tester);
    });

    testWidgets('a first search (no reassigned flag): no such word', (tester) async {
      final ride = rideJson(status: 'pending', uiPhase: 'finding', uiPhaseLabel: 'Finding a driver')..['driver'] = null;
      await pumpRide(tester, ride, kCommon, rideId: 's2-re-3');
      expect(find.byKey(const ValueKey('reassigned-notice')), findsNothing);
      expect(find.text('Looking for nearby drivers'), findsOneWidget);
      await teardown(tester);
    });
  });
}
