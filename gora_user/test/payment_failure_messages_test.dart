import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/services/payment_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 25 (review 2026-12-22): on a weak network the online payment closed
// with no word. Three ways it did:
//  • the order request got no answer and threw — the outstation prepayment
//    let the throw escape, so nothing at all was shown;
//  • Razorpay's error came back empty (or as raw JSON), shown as an empty bar;
//  • Razorpay's open() failing inside the plugin was never caught, so the
//    payment never ended (a spinner / a dead Pay button).
// Each now ends with a clear message — cancelled, the connection, or refused —
// and the rider can try again.
// ─────────────────────────────────────────────────────────────────────────────

const _rzp = MethodChannel('razorpay_flutter');

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

/// The order request: answered, or no answer at all.
bool orderUnreachable = false;
final paths = <String>[];

MockClient api() => MockClient((req) async {
      paths.add(req.url.path);
      if (req.url.path.endsWith('/payment/razorpay/order')) {
        if (orderUnreachable) throw http.ClientException('Connection timed out');
        return _json({'orderId': 'order_1', 'keyId': 'rzp_test_x', 'amount': 50000, 'currency': 'INR'});
      }
      if (req.url.path.endsWith('/payment/razorpay/verify')) return _json({'success': true, 'balance': 500});
      return _json({});
    });

void main() {
  final realCheckout = PaymentService.openCheckout;
  final opened = <Map<String, dynamic>>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    orderUnreachable = false;
    paths.clear();
    opened.clear();
  });
  tearDown(() {
    PaymentService.openCheckout = realCheckout;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_rzp, null);
  });

  group('Razorpay\'s error, read', () {
    test('a network error, even with no message, says it was the connection', () {
      for (final m in [null, '', 'undefined']) {
        final o = checkoutFailureOf(Razorpay.NETWORK_ERROR, m);
        expect(o.failure, CheckoutFailure.network);
        expect(o.message, startsWith('Payment interrupted: the connection is weak.'));
      }
      expect(checkoutFailureOf(Razorpay.UNKNOWN_ERROR, 'Network error, please try again').failure, CheckoutFailure.network);
    });

    test('a cancel in Razorpay\'s JSON says cancelled, not the JSON', () {
      final o = checkoutFailureOf(Razorpay.PAYMENT_CANCELLED,
          '{"error":{"code":"BAD_REQUEST_ERROR","description":"Payment processing cancelled by user","source":"customer","reason":"payment_cancelled"}}');
      expect(o.failure, CheckoutFailure.cancelled);
      expect(o.message, 'Payment cancelled. You can try again when you are ready.');
      expect(o.message, isNot(contains('{')));
    });

    test('a refusal gives its reason; with none, a plain sentence (never empty)', () {
      final o = checkoutFailureOf(Razorpay.UNKNOWN_ERROR, '{"error":{"description":"Your payment was declined by the bank"}}');
      expect(o.failure, CheckoutFailure.failed);
      expect(o.message, 'Payment failed: Your payment was declined by the bank');
      expect(checkoutFailureOf(Razorpay.UNKNOWN_ERROR, '').message, 'Payment failed. Please try again or choose another way to pay.');
      expect(checkoutFailureOf(Razorpay.UNKNOWN_ERROR, '{}').message, 'Payment failed. Please try again or choose another way to pay.');
    });
  });

  group('the order request gets no answer', () {
    test('wallet top-up: a clear message, no throw, no checkout', () async {
      orderUnreachable = true;
      PaymentService.openCheckout = (o) async {
        opened.add(o);
        return const CheckoutOutcome.paid(paymentId: 'p', orderId: 'o', signature: 's');
      };
      final r = await http.runWithClient(() => PaymentService.topUpWallet(amount: 500), api);
      expect(r.success, isFalse);
      expect(r.error, PaymentService.kPaymentStartUnreachable);
      expect(opened, isEmpty);
    });

    test('paying a ride: says so, Pay can be tried again', () async {
      orderUnreachable = true;
      final r = await http.runWithClient(() => PaymentService.payRide(rideId: 'r1', amountDue: 500), api);
      expect(r.success, isFalse);
      expect(r.error, PaymentService.kPaymentStartUnreachable);
    });

    testWidgets('outstation prepayment: the rider is told (it used to throw and show nothing)', (tester) async {
      orderUnreachable = true;
      PaymentResult? result;
      Object? thrown;
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
              onPressed: () => PaymentService.prepayOutstation(context, method: 'online', amount: 500)
                  .then((r) => result = r, onError: (Object e) => thrown = e),
              child: const Text('Pay'),
            )))));
        await tester.tap(find.text('Pay'));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, api);
      expect(thrown, isNull);
      expect(result?.success, isFalse);
      expect(find.text(PaymentService.kPaymentStartUnreachable), findsOneWidget);
    });
  });

  group('the checkout itself', () {
    testWidgets('the weak network closes the checkout: top-up says so, nothing is verified', (tester) async {
      PaymentService.openCheckout = (o) async => checkoutFailureOf(Razorpay.NETWORK_ERROR, '');
      final r = await http.runWithClient(() => PaymentService.topUpWallet(amount: 500), api);
      expect(r.success, isFalse);
      expect(r.failure, CheckoutFailure.network);
      expect(r.error, startsWith('Payment interrupted: the connection is weak.'));
      expect(paths.where((p) => p.endsWith('/verify')), isEmpty);
    });

    testWidgets('the ride payment knows a cancel from the connection', (tester) async {
      PaymentService.openCheckout = (o) async => checkoutFailureOf(Razorpay.NETWORK_ERROR, null);
      final net = await http.runWithClient(() => PaymentService.payRide(rideId: 'r1', amountDue: 500), api);
      expect((net.cancelled, net.failure), (true, CheckoutFailure.network));
      expect(net.error, startsWith('Payment interrupted'));
      PaymentService.openCheckout = (o) async => checkoutFailureOf(Razorpay.PAYMENT_CANCELLED, null);
      final cancel = await http.runWithClient(() => PaymentService.payRide(rideId: 'r1', amountDue: 500), api);
      expect(cancel.failure, CheckoutFailure.cancelled);
    });

    test('the real checkout: Razorpay\'s empty network error becomes the network message', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_rzp, (call) async {
        if (call.method == 'open') return {'type': 1, 'data': {'code': Razorpay.NETWORK_ERROR, 'message': ''}};
        return null; // resync: nothing kept
      });
      final o = await realCheckout({'key': 'rzp_test_x', 'order_id': 'order_1', 'amount': 50000});
      expect(o.success, isFalse);
      expect(o.failure, CheckoutFailure.network);
      expect(o.message, isNotEmpty);
    });

    test('the real checkout: the plugin failing to open ends the payment with a message (it used to hang)', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_rzp, (call) async {
        if (call.method == 'open') throw PlatformException(code: 'NO_ACTIVITY', message: 'no activity');
        return null;
      });
      final o = await realCheckout({'key': 'rzp_test_x', 'order_id': 'order_1', 'amount': 50000})
          .timeout(const Duration(seconds: 5));
      expect(o.success, isFalse);
      expect(o.message, contains('Could not open payment'));
    });
  });

  group('CheckoutWatchdog', () {
    testWidgets('back from the checkout with no answer: asks the plugin again, then ends the payment', (tester) async {
      var resyncs = 0, giveUps = 0;
      final w = CheckoutWatchdog(resync: () => resyncs++, giveUp: () => giveUps++)..start();
      // Resumed without having left (the checkout did not cover the app): nothing.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 20));
      expect((resyncs, giveUps), (0, 0));
      // To the checkout and back, no answer.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 30));
      expect((resyncs, giveUps), (0, 0), reason: 'still in the checkout / a UPI app');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 4));
      expect((resyncs, giveUps), (1, 0));
      await tester.pump(const Duration(seconds: 12));
      expect((resyncs, giveUps), (1, 1));
      w.stop();
    });

    testWidgets('an answer in time stops it', (tester) async {
      var giveUps = 0;
      final w = CheckoutWatchdog(resync: () {}, giveUp: () => giveUps++)..start();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
      w.stop(); // the answer arrived
      await tester.pump(const Duration(seconds: 30));
      expect(giveUps, 0);
    });
  });
}
