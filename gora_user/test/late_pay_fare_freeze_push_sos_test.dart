import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/emergency_actions_screen.dart';
import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/services/foreground_push.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/push_open.dart';
import 'package:customer_app/services/push_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/ride_booking.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/ride_ui/chat_ui.dart' show ChatRecorder;

import 'active_ride_screen_test.dart' show mockApi, rideJson;
import 'taxi_ride_flow_test.dart' show FakeServer, advance, app, kPhone;

// ─────────────────────────────────────────────────────────────────────────────
// Review 2026-12-22, round 3 (rider):
//  7   iOS: the Razorpay checkout runs inside Gora, so back from a UPI app (or
//      the notification shade) Gora "resumed" with the checkout still open; a
//      15 s watchdog gave up and dropped the real success that came after it.
//      No watchdog on iOS now; and on Android a success that comes after the
//      give-up is still verified (purpose / ride kept) and the rider told.
//  8   Taxi: the 20 s fare refresh ran under "Fare updated ₹X → ₹Y" and the
//      booking spinner and replaced the list; Continue booked the refreshed
//      price and quote. The refresh is frozen while a booking is out, the
//      booking goes out with the quote the rider accepted, and an accepted
//      quote that went stale meanwhile is asked again.
//  10  Tapping a push opened nothing but for ride_reminder / lost_item /
//      trip_share. RideCheck (ride_check), a support reply (support_reply) and
//      a driver's chat message (ride_message) now open their screens, from the
//      in-app banner and from the system notification alike.
//  12b SOS "Record Audio": a double tap started the recorder twice; leaving
//      SOS while it started threw (setState after dispose) and left it running.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status,
    headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> pumpFor(WidgetTester tester, Duration d, {Duration step = const Duration(milliseconds: 500)}) async {
  var left = d;
  while (left > Duration.zero) {
    final s = left < step ? left : step;
    await tester.pump(s);
    left -= s;
  }
}

void lifecycle(WidgetTester tester, List<AppLifecycleState> states) {
  for (final s in states) {
    tester.binding.handleAppLifecycleStateChanged(s);
  }
}

// ── 7 · Razorpay ────────────────────────────────────────────────────────────

const _rzp = MethodChannel('razorpay_flutter');

/// The checkout: its answer comes when [answer] completes (the plugin's open
/// call returns when the checkout closes, on both platforms).
void mockCheckout(Completer<Map<String, dynamic>> answer) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_rzp, (call) async {
    if (call.method == 'open') return answer.future;
    return null; // resync: nothing kept
  });
}

/// The checkout closes with [result]. [answer] must be made inside the test
/// body (the fake clock's zone), or its completion waits for the real loop.
Future<void> checkoutAnswers(WidgetTester tester, Completer<Map<String, dynamic>> answer, Map<String, dynamic> result) async {
  answer.complete(result);
  await pumpFor(tester, const Duration(seconds: 1), step: const Duration(milliseconds: 50));
}

Map<String, dynamic> paid(String orderId) => {
      'type': 0,
      'data': {'razorpay_payment_id': 'pay_9', 'razorpay_order_id': orderId, 'razorpay_signature': 'sig_9'},
    };

// ── 8 · Taxi ────────────────────────────────────────────────────────────────

late FakeServer taxi;
num taxiFare = 120;
String tokenTag = '';
var clock = DateTime(2026, 12, 22, 10);

MockClient taxiClient() {
  final base = taxi.client;
  return MockClient((req) async {
    if (req.url.path.endsWith('/fare/estimate')) {
      taxi.requests.add(req);
      return _json({
        'available': true,
        'distance': 6.2,
        'duration': 14,
        'vehicles': [
          {'name': 'Bike', 'fare': taxiFare, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q-$taxiFare$tokenTag'},
        ],
      });
    }
    final copy = http.Request(req.method, req.url)
      ..headers.addAll(req.headers)
      ..bodyBytes = req.bodyBytes;
    return base.send(copy).then(http.Response.fromStream);
  });
}

Future<void> taxiAct(Future<void> Function() body) => http.runWithClient(body, taxiClient);
int estimates() => taxi.requests.where((r) => r.url.path.endsWith('/fare/estimate')).length;
List<Map<String, dynamic>> books() => [
      for (final r in taxi.requests.where((r) => r.url.path.endsWith('/rides/book')))
        jsonDecode(r.body) as Map<String, dynamic>,
    ];
String? fareDialogText(WidgetTester tester) {
  final f = find.byKey(const ValueKey('fare-changed-amounts'));
  return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
}

/// The Bike's confirm step, priced ₹[taxiFare] at [clock].
Future<void> toConfirmStep(WidgetTester tester) async {
  tester.view.physicalSize = kPhone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  await taxiAct(() async {
    await tester.pumpWidget(app());
    await advance(tester, const Duration(seconds: 1));
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
    await advance(tester, const Duration(milliseconds: 300));
    await tester.tap(find.text('Choose Bike'));
    await advance(tester, const Duration(milliseconds: 600));
  });
}

/// Book with a quote 16 minutes old whose fresh price is ₹150: "₹120 → ₹150".
Future<void> bookIntoFareDialog(WidgetTester tester) async {
  clock = clock.add(const Duration(minutes: 16));
  taxiFare = 150;
  await taxiAct(() async {
    await tester.tap(find.text('Book Bike'));
    await advance(tester, const Duration(seconds: 1));
  });
  expect(fareDialogText(tester), '₹120 → ₹150');
  expect(books(), isEmpty);
}

Future<void> tapAndSettle(WidgetTester tester, String key) => taxiAct(() async {
      await tester.tap(find.byKey(ValueKey(key)));
      await advance(tester, const Duration(seconds: 1));
    });

Future<void> taxiTeardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
  while (tester.takeException() != null) {}
}

// ── 10 · Push taps ──────────────────────────────────────────────────────────

const _driver = 'Chandrashekhar Balasubramanian';

Map<String, dynamic> ongoingWithCheck() =>
    rideJson(status: 'ongoing', uiPhase: 'ongoing', uiPhaseLabel: 'On trip')
      ..['rideCheck'] = {'id': 'c1', 'kind': 'long_stop'};

Widget pushApp() => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        navigatorKey: SessionGuard.navigatorKey,
        home: const Scaffold(body: Center(child: Text('Home'))),
      ),
    );

RemoteMessage push(String title, String body, Map<String, String> data) =>
    RemoteMessage(notification: RemoteNotification(title: title, body: body), data: data);

const _checkData = {'type': 'ride_check', 'rideId': 'ride123', 'checkId': 'c1', 'kind': 'long_stop'};

Future<void> tapBanner(WidgetTester tester) async {
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('foreground-push-tap')));
  await pumpFor(tester, const Duration(milliseconds: 1600), step: const Duration(milliseconds: 200));
}

Future<void> pushTeardown(WidgetTester tester) async {
  ForegroundPush.dismiss();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 12));
  while (tester.takeException() != null) {}
}

// ── 12b · SOS recorder ──────────────────────────────────────────────────────

class FakeRecorder implements ChatRecorder {
  int starts = 0, stops = 0;
  bool recording = false, disposed = false;
  Completer<void>? startGate;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start(String path) async {
    starts++;
    final g = startGate;
    if (g != null) await g.future;
    recording = true;
  }

  @override
  Future<String?> stop() async {
    stops++;
    recording = false;
    return '/tmp/sos.m4a';
  }

  @override
  Future<void> cancel() async => recording = false;
  @override
  Future<void> dispose() async => disposed = true;
}

final _sosApi = MockClient((req) async {
  if (req.url.path.endsWith('/user/sos-contacts')) return _json({'contacts': [], 'max': 5});
  return _json({});
});

Widget sosApp() => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: const EmergencyActionsScreen(rideId: 'r9')),
    );

void main() {
  final realCheckout = PaymentService.openCheckout;
  final realTell = PaymentService.tellRider;
  final realRecorder = EmergencyActionsScreen.recorder;
  final realPath = EmergencyActionsScreen.newRecordingPath;

  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't', 'token': 't'});
    PushOpen.reset();
    ForegroundPush.reset();
    RideChatScreen.open.clear();
  });
  tearDown(() {
    PaymentService.openCheckout = realCheckout;
    PaymentService.tellRider = realTell;
    PaymentService.debugPlatform = null;
    EmergencyActionsScreen.recorder = realRecorder;
    EmergencyActionsScreen.newRecordingPath = realPath;
    quoteClock = DateTime.now;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_rzp, null);
  });

  group('7 · a Razorpay success after the app resumed is never lost', () {
    test('only iOS runs the checkout inside the app', () {
      expect(checkoutRunsInApp(TargetPlatform.iOS), isTrue);
      expect(checkoutRunsInApp(TargetPlatform.android), isFalse);
    });

    test('what the rider is told about a late success', () {
      expect(lateSuccessMessage('wallet', null, {'success': true}), kLatePaymentConfirmed);
      expect(lateSuccessMessage('ride', 'r1', {'alreadyProcessed': true}), kLatePaymentConfirmed);
      expect(lateSuccessMessage('ride', 'r1', {'error': 'no answer'}), PaymentService.confirmingLater,
          reason: 'not confirmed yet: retried by itself, do not pay again');
      expect(lateSuccessMessage('outstation_prepay', null, {'success': true}), kLatePrepayRefund);
      expect(lateSuccessMessage('ride', 'r1', {'error': 'This payment is not for this ride', 'httpStatus': 400}),
          'This payment is not for this ride');
    });

    testWidgets('iOS: back from a UPI app with the checkout still open — no give-up, its success comes through',
        (tester) async {
      PaymentService.debugPlatform = TargetPlatform.iOS;
      final answer = Completer<Map<String, dynamic>>();
      mockCheckout(answer);
      CheckoutOutcome? out;
      realCheckout({'key': 'rzp_test_x', 'order_id': 'order_1', 'amount': 50000}).then((o) => out = o);
      await tester.pump();
      // To the UPI app (or the notification shade for a card OTP) and back.
      lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      await pumpFor(tester, const Duration(seconds: 10), step: const Duration(seconds: 1));
      lifecycle(tester, [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await pumpFor(tester, const Duration(seconds: 60), step: const Duration(seconds: 1));
      expect(out, isNull, reason: 'the checkout is still verifying: nothing may end the payment');

      await checkoutAnswers(tester, answer, paid('order_1'));
      expect(out?.success, isTrue);
      expect(out?.paymentId, 'pay_9');
      expect(out?.signature, 'sig_9');
    });

    group('Android: the watchdog gave up, then the checkout answered', () {
      late List<Map<String, dynamic>> verified;
      late List<String> told;
      late Completer<Map<String, dynamic>> answer;
      MockClient api() => MockClient((req) async {
            if (req.url.path.endsWith('/payment/razorpay/order')) {
              return _json({'orderId': 'order_9', 'keyId': 'rzp_test_x', 'amount': 50000, 'currency': 'INR'});
            }
            if (req.url.path.endsWith('/payment/razorpay/verify')) {
              verified.add(jsonDecode(req.body) as Map<String, dynamic>);
              return _json({'success': true, 'paymentStatus': 'paid', 'amountPaid': 500, 'amountDue': 0});
            }
            return _json({});
          });

      setUp(() {
        verified = [];
        told = [];
        PaymentService.debugPlatform = TargetPlatform.android;
        PaymentService.tellRider = told.add;
      });

      /// Pays ride r1; back in Gora with no answer for 16 s: the payment ends
      /// as "unknown" with the message it always had.
      Future<void> payAndGiveUp(WidgetTester tester) async {
        answer = Completer<Map<String, dynamic>>();
        mockCheckout(answer);
        RidePaymentResult? r;
        PaymentService.payRide(rideId: 'r1', amountDue: 500).then((v) => r = v);
        await pumpFor(tester, const Duration(milliseconds: 500), step: const Duration(milliseconds: 50));
        lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
        await pumpFor(tester, const Duration(seconds: 5), step: const Duration(seconds: 1));
        lifecycle(tester, [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
        await pumpFor(tester, const Duration(seconds: 16), step: const Duration(seconds: 1));
        expect(r, isNotNull, reason: 'Android keeps its watchdog');
        expect(r!.failure, CheckoutFailure.unknown);
        expect(r!.error, startsWith("We couldn't confirm the payment."));
        expect(verified, isEmpty);
      }

      testWidgets('a late success is verified for that ride and the rider told; the proof is settled',
          (tester) async {
        await http.runWithClient(() async {
          await payAndGiveUp(tester);
          await checkoutAnswers(tester, answer, paid('order_9'));
          expect(verified, hasLength(1), reason: 'the late success is not dropped');
          expect(verified.single['purpose'], 'ride');
          expect(verified.single['rideId'], 'r1');
          expect(verified.single['paymentId'], 'pay_9');
          expect(verified.single['orderId'], 'order_9');
          expect(told, [kLatePaymentConfirmed]);
          List<Map<String, dynamic>>? left;
          PendingPaymentProofs.load().then((v) => left = v);
          await pumpFor(tester, const Duration(milliseconds: 300), step: const Duration(milliseconds: 50));
          expect(left, isEmpty, reason: 'verified: nothing left to retry');
        }, api);
      });

      testWidgets('a late cancel verifies nothing and says nothing more', (tester) async {
        await http.runWithClient(() async {
          await payAndGiveUp(tester);
          await checkoutAnswers(tester, answer, {'type': 1, 'data': {'code': Razorpay.PAYMENT_CANCELLED, 'message': ''}});
          expect(verified, isEmpty);
          expect(told, isEmpty);
        }, api);
      });
    });
  });

  group('8 · taxi: the price the rider accepted is the price booked', () {
    setUp(() {
      taxi = FakeServer();
      taxiFare = 120;
      tokenTag = '';
      clock = DateTime(2026, 12, 22, 10);
      quoteClock = () => clock;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
      );
    });

    testWidgets('no refresh while "Fare updated" is open; Continue books exactly the quote it showed',
        (tester) async {
      await toConfirmStep(tester);
      await bookIntoFareDialog(tester);
      final asked = estimates();
      // Surge moves while the rider reads the dialog.
      taxiFare = 240;
      await taxiAct(() async {
        await pumpFor(tester, const Duration(seconds: 45), step: const Duration(seconds: 1));
        // Out of the app and back: the resume refresh is held too.
        lifecycle(tester, [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
        await tester.pump(const Duration(seconds: 1));
        lifecycle(tester, [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
        await pumpFor(tester, const Duration(seconds: 2));
      });
      expect(estimates(), asked, reason: 'the fare refresh is frozen while the booking is out');
      expect(fareDialogText(tester), '₹120 → ₹150');

      await tapAndSettle(tester, 'fare-changed-continue');
      expect(books(), hasLength(1));
      expect(books().single['fare'], 150, reason: 'the price the rider accepted, not the refreshed ₹240');
      expect(books().single['quoteToken'], 'q-150');
      expect(books().single['vehicleType'], 'Bike');
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await taxiTeardown(tester);
    });

    testWidgets('the accepted quote went stale in the dialog and the price moved: asked again before booking',
        (tester) async {
      await toConfirmStep(tester);
      await bookIntoFareDialog(tester);
      clock = clock.add(const Duration(minutes: 16));
      taxiFare = 175;
      await tapAndSettle(tester, 'fare-changed-continue');
      expect(fareDialogText(tester), '₹150 → ₹175');
      expect(books(), isEmpty, reason: 'never a price the rider has not seen');
      await tapAndSettle(tester, 'fare-changed-continue');
      expect(books().single['fare'], 175);
      expect(books().single['quoteToken'], 'q-175');
      await taxiTeardown(tester);
    });

    testWidgets('a stale accepted quote at the same price books at once with the new quote', (tester) async {
      await toConfirmStep(tester);
      await bookIntoFareDialog(tester);
      clock = clock.add(const Duration(minutes: 16));
      tokenTag = '-new';
      await tapAndSettle(tester, 'fare-changed-continue');
      expect(fareDialogText(tester), isNull);
      expect(books().single['fare'], 150);
      expect(books().single['quoteToken'], 'q-150-new', reason: '/rides/book would refuse the old one');
      await taxiTeardown(tester);
    });

    testWidgets('Cancel: the refresh skipped meanwhile runs, and the list shows the new price', (tester) async {
      await toConfirmStep(tester);
      await bookIntoFareDialog(tester);
      final asked = estimates();
      taxiFare = 240;
      await taxiAct(() => pumpFor(tester, const Duration(seconds: 25), step: const Duration(seconds: 1)));
      expect(estimates(), asked);
      await tapAndSettle(tester, 'fare-changed-cancel');
      expect(books(), isEmpty);
      expect(estimates(), asked + 1, reason: 'the skipped refresh, once');
      expect(find.text('₹240'), findsWidgets);
      await taxiTeardown(tester);
    });
  });

  group('10 · a tapped push opens its screen', () {
    test('the push types the server sends to riders', () {
      expect(pushTargetFor({'type': 'ride_check', 'rideId': 'r1', 'checkId': 'c1', 'kind': 'deviation'}),
          const PushTarget('ride_check', 'r1'));
      expect(pushTargetFor({'type': 'ride_message', 'rideId': 'r1', 'sender': 'driver'}), const PushTarget('chat', 'r1'));
      expect(pushTargetFor({'type': 'support_reply', 'ticketId': 't3'}), const PushTarget('ticket', 't3'));
      expect(pushTargetFor({'type': 'lost_item', 'rideId': 'r1', 'ticketId': 't3'}), const PushTarget('ticket', 't3'));
      for (final t in kRidePushTypes) {
        expect(pushTargetFor({'type': t, 'rideId': 'r1'}), const PushTarget('ride', 'r1'), reason: t);
      }
      // Unknown, or nothing to open: just the app.
      for (final d in <Map<String, dynamic>>[
        {'type': 'broadcast', 'id': 'n1'},
        // ride_completed opens its bill now (an3_1223 test, item 3).
        {'type': 'ride_cancelled', 'rideId': 'r1'},
        {'type': 'wallet_refund', 'rideId': 'r1'},
        {'type': 'something_new', 'rideId': 'r1'},
        {'type': 'ride_check'},
        {'type': 'support_reply'},
        {'type': 'ride_message', 'rideId': ' '},
        {},
      ]) {
        expect(pushTargetFor(d), isNull, reason: '$d');
      }
    });

    testWidgets('RideCheck banner: the ride opens with "Is everything OK?" to answer', (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        PushService.showForeground(push('Is everything OK?',
            'Your ride has been stopped for a while. Tap to tell us you are OK, or get help.', _checkData));
        await tapBanner(tester);
        expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'ride123');
        expect(find.byKey(const ValueKey('ride-check-card')), findsOneWidget);
        await pushTeardown(tester);
      }, () => mockApi(ongoingWithCheck()));
    });

    testWidgets('RideCheck with the ride open under another page: the ride comes to the front, never a second copy',
        (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        final nav = SessionGuard.navigatorKey.currentState!;
        nav.push(MaterialPageRoute(builder: (_) => const ActiveRideScreen(rideId: 'ride123')));
        await pumpFor(tester, const Duration(milliseconds: 1600), step: const Duration(milliseconds: 200));
        nav.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Center(child: Text('Page over the ride')))));
        await pumpFor(tester, const Duration(milliseconds: 600), step: const Duration(milliseconds: 200));
        expect(find.text('Page over the ride'), findsOneWidget);

        // The system notification, tapped with the app in the background:
        // the same router as the banner.
        await PushService.openFromTap(_checkData);
        await pumpFor(tester, const Duration(milliseconds: 1200), step: const Duration(milliseconds: 200));
        expect(find.text('Page over the ride', skipOffstage: false), findsNothing, reason: 'closed');
        expect(find.byType(ActiveRideScreen, skipOffstage: false), findsOneWidget);
        expect(find.byKey(const ValueKey('ride-check-card')), findsOneWidget);
        await pushTeardown(tester);
      }, () => mockApi(ongoingWithCheck()));
    });

    testWidgets('a driver\'s chat message: the ride and its chat open, with the driver\'s name and call button',
        (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        PushService.showForeground(push('Chandrashekhar', 'I am at the gate',
            {'type': 'ride_message', 'rideId': 'ride123', 'sender': 'driver'}));
        await tapBanner(tester);
        final chat = tester.widget<RideChatScreen>(find.byType(RideChatScreen));
        expect(chat.rideId, 'ride123');
        expect(chat.otherName, _driver);
        expect(chat.phone, '+91 98765 43210');
        expect(find.byType(ActiveRideScreen, skipOffstage: false), findsOneWidget, reason: 'back from the chat is the ride');
        await pushTeardown(tester);
      }, () => mockApi(ongoingWithCheck()));
    });

    testWidgets('a chat message with the ride already open: its chat opens over it, no second ride screen',
        (tester) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        SessionGuard.navigatorKey.currentState!
            .push(MaterialPageRoute(builder: (_) => const ActiveRideScreen(rideId: 'ride123')));
        await pumpFor(tester, const Duration(milliseconds: 1600), step: const Duration(milliseconds: 200));
        await PushService.openFromTap({'type': 'ride_message', 'rideId': 'ride123', 'sender': 'driver'});
        await pumpFor(tester, const Duration(milliseconds: 1200), step: const Duration(milliseconds: 200));
        expect(tester.widget<RideChatScreen>(find.byType(RideChatScreen)).otherName, _driver);
        expect(find.byType(ActiveRideScreen, skipOffstage: false), findsOneWidget);
        await pushTeardown(tester);
      }, () => mockApi(ongoingWithCheck()));
    });

    testWidgets('a support reply opens that ticket', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        PushService.showForeground(push('Support replied to your ticket', 'Fare issue: We have refunded ₹40',
            {'type': 'support_reply', 'ticketId': 't3'}));
        await tapBanner(tester);
        expect(tester.widget<TicketDetailScreen>(find.byType(TicketDetailScreen)).ticketId, 't3');
        await pushTeardown(tester);
      }, () => MockClient((req) async => _json({})));
    });

    testWidgets('an unknown push still opens nothing', (tester) async {
      await tester.pumpWidget(pushApp());
      PushOpen.homeReady();
      PushService.showForeground(push('Diwali offer', '20% off', {'type': 'broadcast', 'id': 'n1'}));
      await tapBanner(tester);
      expect(find.text('Home'), findsOneWidget);
      expect(find.byType(ActiveRideScreen), findsNothing);
      await pushTeardown(tester);
    });
  });

  group('12b · SOS audio recording', () {
    late FakeRecorder rec;
    setUp(() {
      rec = FakeRecorder();
      EmergencyActionsScreen.recorder = () => rec;
      EmergencyActionsScreen.newRecordingPath = () async => '/tmp/sos.m4a';
    });

    Future<void> openSos(WidgetTester tester) async {
      // The microphone starts only when the test says (made in the test's zone).
      rec.startGate = Completer<void>();
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(sosApp());
      await tester.pump();
    }

    testWidgets('a double tap starts the recorder once, and the time counts once', (tester) async {
      await http.runWithClient(() async {
        await openSos(tester);
        await tester.tap(find.text('Record Audio').first);
        await tester.pump();
        await tester.tap(find.text('Record Audio').first);
        await tester.pump();
        rec.startGate!.complete();
        await tester.pump();
        expect(rec.starts, 1);
        await pumpFor(tester, const Duration(seconds: 3), step: const Duration(seconds: 1));
        expect(find.text('Stop (00:03)'), findsOneWidget);
        await tester.tap(find.text('Stop (00:03)'));
        await tester.pump();
        expect(rec.stops, 1);
        expect(rec.recording, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      }, () => _sosApi);
    });

    testWidgets('leaving SOS while the recorder starts: no error, and it is stopped and released', (tester) async {
      await http.runWithClient(() async {
        await openSos(tester);
        await tester.tap(find.text('Record Audio').first);
        await tester.pump();
        expect(rec.starts, 1);
        // The rider leaves SOS before the microphone has started.
        await tester.pumpWidget(const SizedBox.shrink());
        rec.startGate!.complete();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
        expect(rec.recording, isFalse, reason: 'nothing on screen could stop it');
        expect(rec.stops, 1);
        expect(rec.disposed, isTrue);
        await tester.pump(const Duration(seconds: 6));
      }, () => _sosApi);
    });
  });
}
