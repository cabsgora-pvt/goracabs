import 'dart:convert';
import 'dart:io';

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
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/ride_booking.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Fix round s2 (rider 1.8.0), booking:
//  1   an outstation trip paid before booking is never paid twice: when the
//      booking got no answer (and the rider tapped Cancel), the next Confirm
//      books with the SAME payment and the same clientRequestId; the
//      no-answer path says "payment taken, do not pay again". An online
//      prepayment whose verify call got no answer goes on to the booking.
//  C4  409 UNPAID_RIDE from /rides/book, in every booking flow (all book
//      through bookAndTrack): the amount, and "Pay now" opens that ride.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

void _size(WidgetTester tester, [Size s = const Size(412, 900)]) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
  while (tester.takeException() != null) {}
}

void _gps() {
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
          'latitude': 28.4950, 'longitude': 77.0895, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
          'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

/// A completed online ride still to pay (what "Pay now" opens).
Map<String, dynamic> _unpaidRide(String id) => {
      '_id': id, 'status': 'completed', 'uiPhase': 'completed', 'service': 'taxi', 'vehicleType': 'Cab',
      'paymentMode': 'online', 'paymentStatus': 'pending', 'awaitingPayment': true,
      'fare': 850, 'totalFare': 850, 'amountDue': 850,
      'pickupAddress': 'Navrangpura', 'dropAddress': 'Bodakdev',
      'pickupLat': 23.02, 'pickupLng': 72.57, 'dropLat': 23.07, 'dropLng': 72.62,
      'driver': {'name': 'Ravi', 'phone': '+919876543210', 'vehicleNumber': 'GJ01AB1234'},
    };

const _unpaidAnswer = {
  'error': 'Please pay ₹850 for your last ride before booking a new one.',
  'code': 'UNPAID_RIDE', 'rideId': 'r-unpaid', 'amountDue': 850,
};

/// A stand-in booking screen: one button that books through bookAndTrack.
class _Form extends StatelessWidget {
  final RideBooker book;
  final String? clientRequestId;
  final String Function(String)? failureMessage;
  const _Form({required this.book, this.clientRequestId, this.failureMessage});

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => bookAndTrack(context, book: book, clientRequestId: clientRequestId,
                failureMessage: failureMessage),
            child: const Text('Confirm Booking'),
          ),
        ),
      );
}

MockClient _rides() => MockClient((req) async {
      if (req.url.path.endsWith('/rides/r-unpaid')) return _json(_unpaidRide('r-unpaid'));
      if (req.url.path.contains('/rides/')) {
        return _json({'_id': 'new-ride', 'status': 'pending', 'uiPhase': 'finding', 'service': 'taxi',
          'pickupLat': 23.02, 'pickupLng': 72.57, 'dropLat': 23.07, 'dropLng': 72.62, 'fare': 600});
      }
      return _json({});
    });

// ── Outstation, from the where-to form to Confirm Booking ──
const _pickup = 'DLF Cyber City, Sector 24, Gurugram, Haryana 122002';
const _drop = 'Hawa Mahal Road, Badi Choupad, Jaipur, Rajasthan 302002';

class _Outstation {
  final requests = <http.Request>[];
  bool razorpay = false;

  /// Answers /rides/book, in turn; the last one repeats. A null answer is a
  /// request that never gets one (a dropped connection).
  List<http.Response? Function()> bookAnswers = [];
  int _book = 0;
  List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/places/reverse')) return _json({'address': _pickup});
        if (p.endsWith('/places/autocomplete')) {
          return _json({'predictions': [
            {'placeId': 'hawa', 'description': _drop, 'mainText': 'Hawa Mahal', 'secondaryText': 'Badi Choupad, Jaipur'},
          ]});
        }
        if (p.endsWith('/places/details')) return _json({'lat': 26.9239, 'lng': 75.8267, 'address': _drop});
        if (p.endsWith('/payment/config')) {
          return _json({'razorpay': {'enabled': razorpay, 'keyId': 'rzp_test'}, 'walletEnabled': true});
        }
        if (p.endsWith('/fare/estimate')) {
          final rt = (jsonDecode(req.body) as Map)['tripType'] == 'round_trip';
          return _json({'available': true, 'oneWayKm': 268, 'oneWayMin': 310, 'vehicles': [
            {'name': 'SUV', 'capacity': 6, 'fare': rt ? 9800 : 5400, 'etaMin': 6, 'imageUrl': '',
              'quoteToken': rt ? 'q-SUV-rt' : 'q-SUV', 'breakdown': {'base': rt ? 9800 : 5400, 'days': 1}},
          ]});
        }
        if (p.endsWith('/wallet/pay')) return _json({'success': true, 'balance': 600});
        if (p.endsWith('/payment/razorpay/order')) {
          return _json({'orderId': 'order_${hits('/payment/razorpay/order').length}', 'keyId': 'rzp_test',
            'amount': 540000, 'currency': 'INR'});
        }
        if (p.endsWith('/payment/razorpay/verify')) return _json({'success': true});
        if (p.endsWith('/rides/book')) {
          final answer = bookAnswers[_book < bookAnswers.length ? _book : bookAnswers.length - 1]();
          _book++;
          if (answer == null) throw http.ClientException('Connection closed before full header was received', req.url);
          return answer;
        }
        if (p.endsWith('/rides/r-out-1')) {
          return _json({'_id': 'r-out-1', 'service': 'outstation', 'status': 'pending', 'uiPhase': 'finding',
            'pickupAddress': _pickup, 'dropAddress': _drop, 'fare': 5400, 'paymentMode': 'wallet',
            'pickupLat': 28.4950, 'pickupLng': 77.0895, 'dropLat': 26.9239, 'dropLng': 75.8267});
        }
        if (p.endsWith('/rides/r-unpaid')) return _json(_unpaidRide('r-unpaid'));
        return _json({});
      });
}

/// From the where-to form to the confirm sheet, paying by [pay] ('Gora Wallet' / 'Online').
Future<void> _toConfirm(WidgetTester tester, {String pay = 'Gora Wallet'}) async {
  await tester.enterText(find.byType(TextField).at(1), 'Hawa Mahal');
  await wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal'));
  await wait(tester, 400);
  await tester.tap(find.text('Confirm Location'));
  await wait(tester, 1500);
  final sheet = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
  await tester.drag(sheet, const Offset(0, -600), warnIfMissed: false);
  await wait(tester, 400);
  await tester.scrollUntilVisible(find.text('₹5400'), 150, scrollable: sheet);
  await wait(tester, 300);
  await tester.tap(find.text('₹5400').first);
  await wait(tester, 500);
  await tester.tap(find.text('Book Trip'));
  await wait(tester, 800);
  await tester.tap(find.text('Cash').last);
  await wait(tester, 500);
  await tester.tap(find.text(pay));
  await wait(tester, 500);
}

/// Confirm → the booking gets no answer → "Cancel" on the retry dialog.
Future<void> _confirmNoAnswerCancel(WidgetTester tester) async {
  await tester.tap(find.text('Confirm Booking'));
  await wait(tester, 1500);
  expect(find.text('Could not confirm your booking'), findsOneWidget);
  await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
  await wait(tester, 600);
}

/// The trip sheet again (Book Trip), then Confirm.
Future<void> _confirmAgain(WidgetTester tester) async {
  tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
  await wait(tester, 300);
  await tester.tap(find.text('Book Trip'));
  await wait(tester, 800);
  await tester.tap(find.text('Confirm Booking'));
  await wait(tester, 2500);
}

String _id(http.Request r) => (jsonDecode(r.body) as Map)['clientRequestId'] as String;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't'});
  });

  // ── 1 · bookAndTrack ──
  group('1 · bookAndTrack', () {
    testWidgets('no answer, rider taps Cancel: the paid-upfront message, not just "could not reach"', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_Form(
          book: (_, _) async => throw const SocketException('offline'),
          failureMessage: (e) => 'PAID ALREADY ($e). Do not pay again.',
        )));
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 300);
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
        await wait(tester, 300);
      }, _rides);
      final bar = tester.widget<SnackBar>(find.byKey(const ValueKey('booking-no-answer')));
      expect((bar.content as Text).data, startsWith('PAID ALREADY (Could not reach Gora'));
      expect((bar.content as Text).data, endsWith('Do not pay again.'));
      await _teardown(tester);
    });

    testWidgets('no answer without a payment: the plain "could not reach" text, as before', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_Form(book: (_, _) async => throw const SocketException('offline'))));
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 300);
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
        await wait(tester, 300);
      }, _rides);
      expect(find.text('Could not reach Gora. Check your connection and try again.'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('a given clientRequestId is the one booked with (and kept on Retry)', (tester) async {
      final ids = <String>[];
      var n = 0;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_Form(
          clientRequestId: 'kept-id-1',
          book: (id, _) async {
            ids.add(id);
            if (n++ == 0) throw const SocketException('offline');
            return {'success': true, 'ride': {'id': 'new-ride'}};
          },
        )));
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 300);
        await tester.tap(find.text('Retry'));
        await wait(tester, 800);
      }, _rides);
      expect(ids, ['kept-id-1', 'kept-id-1']);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ── 1 · outstation: never a second payment ──
  group('1 · outstation prepaid', () {
    testWidgets('wallet: no answer → Cancel → Confirm again: ONE wallet payment, same clientRequestId, booked',
        (tester) async {
      _size(tester, const Size(412, 2600));
      _gps();
      final server = _Outstation()
        ..bookAnswers = [() => null, () => _json({'ride': {'id': 'r-out-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toConfirm(tester);
        await _confirmNoAnswerCancel(tester);
        expect(find.textContaining('Your payment went through'), findsOneWidget);
        expect(find.textContaining('Do not pay again'), findsOneWidget);
        final kept = tester.state<State<OutstationScreen>>(find.byType(OutstationScreen));
        expect((kept as dynamic).keptPrepayment, isNotNull, reason: 'the wallet debit is kept for the next Confirm');
        await _confirmAgain(tester);
      }, () => server.client);
      expect(server.hits('/wallet/pay'), hasLength(1), reason: 'never a second wallet payment for one trip');
      final books = server.hits('/rides/book');
      expect(books, hasLength(2));
      expect(_id(books[1]), _id(books[0]), reason: 'a booking that reached the server comes back as that ride');
      expect((jsonDecode(books[1].body) as Map)['paymentMode'], 'wallet');
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('online: no answer → Cancel → Confirm again: ONE Razorpay payment, the same proof sent again',
        (tester) async {
      _size(tester, const Size(412, 2600));
      _gps();
      final opened = <Map<String, dynamic>>[];
      final real = PaymentService.openCheckout;
      PaymentService.openCheckout = (o) async {
        opened.add(o);
        return CheckoutOutcome.paid(paymentId: 'pay_${opened.length}', orderId: '${o['order_id']}', signature: 'sig');
      };
      addTearDown(() => PaymentService.openCheckout = real);
      final server = _Outstation()
        ..razorpay = true
        ..bookAnswers = [() => null, () => _json({'ride': {'id': 'r-out-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toConfirm(tester, pay: 'Online');
        await _confirmNoAnswerCancel(tester);
        await _confirmAgain(tester);
      }, () => server.client);
      expect(opened, hasLength(1), reason: 'one checkout');
      expect(server.hits('/payment/razorpay/order'), hasLength(1));
      final books = server.hits('/rides/book');
      expect(books, hasLength(2));
      final first = jsonDecode(books[0].body) as Map, second = jsonDecode(books[1].body) as Map;
      expect(second['prepaid'], {'orderId': 'order_1', 'paymentId': 'pay_1', 'signature': 'sig'});
      expect(second['prepaid'], first['prepaid']);
      expect(second['clientRequestId'], first['clientRequestId']);
      expect(second['paymentMode'], 'online');
      await _teardown(tester);
    });

    testWidgets('refused AND refunded to the wallet: the kept payment is dropped, the next Confirm pays again',
        (tester) async {
      _size(tester, const Size(412, 2600));
      _gps();
      final server = _Outstation()
        ..bookAnswers = [
          () => _json({'error': 'Quote expired', 'refunded': 5400, 'refundedTo': 'wallet'}, 400),
          () => _json({'ride': {'id': 'r-out-1', 'otp': '4821'}}),
        ];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toConfirm(tester);
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 1500);
        expect(find.textContaining('has been returned to your Gora wallet'), findsOneWidget);
        await _confirmAgain(tester);
      }, () => server.client);
      expect(server.hits('/wallet/pay'), hasLength(2), reason: 'the first payment is back in the wallet');
      final books = server.hits('/rides/book');
      expect(_id(books[1]), isNot(_id(books[0])));
      await _teardown(tester);
    });

    testWidgets('online: Razorpay took it but verify got no answer → the booking goes on with the proof', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      final ctx = tester.element(find.byType(SizedBox));
      final real = PaymentService.openCheckout;
      PaymentService.openCheckout = (o) async =>
          CheckoutOutcome.paid(paymentId: 'pay_9', orderId: '${o['order_id']}', signature: 'sig_9');
      addTearDown(() => PaymentService.openCheckout = real);
      PaymentResult? r;
      await http.runWithClient(() async {
        r = await PaymentService.prepayOutstation(ctx, method: 'online', amount: 5400);
      }, () => MockClient((req) async {
            if (req.url.path.endsWith('/order')) {
              return _json({'orderId': 'order_9', 'keyId': 'k', 'amount': 540000, 'currency': 'INR'});
            }
            if (req.url.path.endsWith('/verify')) return _json({'error': 'Bad gateway'}, 502);
            return _json({});
          }));
      expect(r!.success, isTrue, reason: 'not "pay again": the booking checks the proof with Razorpay itself');
      expect(r!.bookingProof, {'orderId': 'order_9', 'paymentId': 'pay_9', 'signature': 'sig_9'});
      expect(await PendingPaymentProofs.load(), hasLength(1), reason: 'and the verify is sent again later');
    });

    testWidgets('online: a FINAL verify refusal (bad signature) still stops before booking', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      final ctx = tester.element(find.byType(SizedBox));
      final real = PaymentService.openCheckout;
      PaymentService.openCheckout = (o) async =>
          CheckoutOutcome.paid(paymentId: 'pay_9', orderId: '${o['order_id']}', signature: 'bad');
      addTearDown(() => PaymentService.openCheckout = real);
      PaymentResult? r;
      await http.runWithClient(() async {
        r = await PaymentService.prepayOutstation(ctx, method: 'online', amount: 5400);
      }, () => MockClient((req) async {
            if (req.url.path.endsWith('/order')) {
              return _json({'orderId': 'order_9', 'keyId': 'k', 'amount': 540000, 'currency': 'INR'});
            }
            if (req.url.path.endsWith('/verify')) return _json({'error': 'Payment verification failed'}, 400);
            return _json({});
          }));
      await tester.pump();
      expect(r!.success, isFalse);
    });
  });

  // ── C4 · UNPAID_RIDE ──
  group('C4 · an unpaid online ride blocks the next booking', () {
    testWidgets('the amount, and "Pay now" opens that ride on top of the booking screen', (tester) async {
      _size(tester, const Size(400, 860));
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_Form(book: (_, _) async => Map<String, dynamic>.from(_unpaidAnswer)
          ..['httpStatus'] = 409)));
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 300);
        expect(find.byKey(const ValueKey('unpaid-ride-dialog')), findsOneWidget);
        expect(find.text('Please pay ₹850 for your last ride before booking a new one.'), findsOneWidget);
        expect(find.text('Last ride not paid'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('unpaid-pay-now')));
        await wait(tester, 1500);
      }, _rides);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'r-unpaid');
      expect(find.text('Pay ₹850'), findsOneWidget, reason: "that ride's own Pay panel");
      expect(find.text('Confirm Booking', skipOffstage: false), findsOneWidget, reason: 'pushed, not replacing the form');
      expect(find.textContaining('Booking failed'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('"Not now" stays on the booking screen', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_Form(book: (_, _) async => Map<String, dynamic>.from(_unpaidAnswer))));
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 300);
        await tester.tap(find.text('Not now'));
        await wait(tester, 500);
      }, _rides);
      expect(find.byType(ActiveRideScreen), findsNothing);
      expect(find.text('Confirm Booking'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('taxi, end to end: the dialog, then Pay now', (tester) async {
      _size(tester, const Size(400, 860));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'),
          (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
      await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
      final books = <http.Request>[];
      final api = MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/fare/estimate')) {
          return _json({'available': true, 'distance': 6.2, 'duration': 14,
            'vehicles': [{'name': 'Bike', 'fare': 120, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q1'}]});
        }
        if (p.endsWith('/rides/book')) {
          books.add(req);
          return _json(_unpaidAnswer, 409);
        }
        if (p.endsWith('/rides/r-unpaid')) return _json(_unpaidRide('r-unpaid'));
        if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const TaxiBookingScreen(
            fromLocation: 'Navrangpura', toLocation: 'Bodakdev',
            initialPickupLat: 23.0225, initialPickupLng: 72.5714,
            hideLocationInputs: true, preselectedVehicle: 'Bike')));
        await wait(tester, 1000);
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
        await wait(tester, 300);
        await tester.tap(find.text('Choose Bike'));
        await wait(tester, 600);
        await tester.tap(find.text('Book Bike'));
        await wait(tester, 1000);
        expect(find.byKey(const ValueKey('unpaid-ride-dialog')), findsOneWidget);
        expect(find.textContaining('₹850'), findsWidgets);
        await tester.tap(find.byKey(const ValueKey('unpaid-pay-now')));
        await wait(tester, 1500);
      }, () => api);
      expect(books, hasLength(1));
      expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'r-unpaid');
      await _teardown(tester);
    });

    testWidgets('outstation: the dialog also says the prepayment went back to the wallet; it is not kept',
        (tester) async {
      _size(tester, const Size(412, 2600));
      _gps();
      final server = _Outstation()
        ..bookAnswers = [
          () => _json({..._unpaidAnswer, 'refunded': 5400, 'refundedTo': 'wallet'}, 409),
        ];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toConfirm(tester);
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 1500);
        expect(find.byKey(const ValueKey('unpaid-ride-dialog')), findsOneWidget);
        expect(find.textContaining('Please pay ₹850 for your last ride'), findsOneWidget);
        expect(find.textContaining('₹5400 has been returned to your Gora wallet'), findsOneWidget);
        final st = tester.state<State<OutstationScreen>>(find.byType(OutstationScreen));
        expect((st as dynamic).keptPrepayment, isNull);
        await tester.tap(find.text('Not now'));
        await wait(tester, 500);
      }, () => server.client);
      await _teardown(tester);
    });

    test('every booking flow books through bookAndTrack (which handles UNPAID_RIDE)', () {
      const flows = {
        'taxi': 'lib/screens/taxi_booking_screen.dart',
        'outstation': 'lib/screens/outstation_screen.dart',
        'rental': 'lib/screens/rental_screen.dart',
        'hire': 'lib/screens/hire_driver_screen.dart',
        'parcel': 'lib/screens/parcel_booking_screen.dart',
      };
      for (final e in flows.entries) {
        expect(File(e.value).readAsStringSync(), contains('bookAndTrack('), reason: e.key);
      }
      // No booking anywhere else, around it.
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final path = f.path.replaceAll(r'\', '/');
        if (path.endsWith('services/api_service.dart')) continue;
        if (f.readAsStringSync().contains('ApiService.bookRide(')) {
          expect(flows.values, contains(path), reason: '$path books a ride outside the five flows');
        }
      }
    });
  });
}
