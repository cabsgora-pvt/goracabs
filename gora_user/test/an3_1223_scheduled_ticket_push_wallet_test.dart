import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/live_trip_details_screen.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/screens/trip_detail_screen.dart';
import 'package:customer_app/screens/wallet_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/foreground_push.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/push_open.dart';
import 'package:customer_app/services/push_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/rating_prompt.dart';

import 'active_ride_screen_test.dart' show ApiCall, act, mockApi, pumpRide, rideJson, scrollSheetToEnd, teardown;
import 'late_pay_fare_freeze_push_sos_test.dart' show pumpFor, push, pushApp, pushTeardown, tapBanner;

// ─────────────────────────────────────────────────────────────────────────────
// Analysis 3, 2026-12-23 (rider 1.8.7+31):
//  1  A ride booked for later that a captain accepted days ahead showed "Driver
//     on the way" with an ETA, and asked Google Directions (billed) every 30 s.
//     Until an hour before pickup it is now "Captain assigned · Pickup at …":
//     the captain, PIN, call / chat and cancel, no ETA, no Directions, no
//     driver-location polling. The live panel takes over by itself.
//  2  Support tickets opened from a trip were never tied to it: the ride id
//     now goes SupportScreen → CreateTicketScreen → POST /user/support/tickets
//     (rideId), and the form says "About your ride on 23 Dec 2026".
//  3  Tapping "Trip completed — Tap to see your bill" (ride_completed) opened
//     nothing. It opens the ride screen: the payment panel when the rider
//     still has to pay, else the bill and the rating screen.
//  4  Home's banner said "Active ride" / "Live" for a trip that was over and
//     unpaid: now "Payment due" / "Pay now", opening the payment.
//  5  The rating screen could only be left after a failed send: "Skip for
//     now" is always there; home does not ask about that ride again.
//  6  Pushes came only in English: the FCM token goes with the app's language
//     (POST /auth/user/fcm-token {token, platform, language}), and again when
//     the rider changes language.
//  8  After "Payment received, confirming" Add Money came back at once and a
//     second tap paid twice. Add stays off ("Confirming your payment…") until
//     the confirm call settles it, the wallet shows the credit, or a timeout.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Widget _app(Widget home, {UserProvider? user}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => user ?? (UserProvider()..setUser({'name': 'Asha', 'phone': '9000000001', 'email': 'asha@example.com'}))),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home, navigatorKey: SessionGuard.navigatorKey),
    );

void _size(WidgetTester tester, [Size size = const Size(400, 860)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _down(WidgetTester tester, [int seconds = 12]) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(Duration(seconds: seconds));
  while (tester.takeException() != null) {}
}

void _gps({bool on = true}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled':
        return on;
      case 'checkPermission':
      case 'requestPermission':
        return 3;
      case 'getCurrentPosition':
      case 'getLastKnownPosition':
        return <String, dynamic>{
          'latitude': 26.2389, 'longitude': 73.0243, 'accuracy': 5.0, 'altitude': 0.0,
          'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

// ── 1 · a ride accepted days ahead ──────────────────────────────────────────

Map<String, dynamic> acceptedFor(DateTime at, {String service = 'rental', String field = 'scheduledAt'}) =>
    rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way', service: service)
      ..[field] = at.toUtc().toIso8601String();

int _calls(List<ApiCall> log, String suffix) => log.where((c) => c.url.path.endsWith(suffix)).length;

// ── 4 / 5 · home ────────────────────────────────────────────────────────────

class _HomeServer {
  Map<String, dynamic>? activeRide;
  Map<String, dynamic>? ride;
  List<Map<String, dynamic>> history = [];
  final requests = <http.Request>[];
  List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/auth/user/send-otp')) fail('send-otp must never be called from tests');
        if (p.endsWith('/auth/user/profile')) return _json({'user': {'name': 'Asha', 'phone': '9000000001', 'hold': null}});
        if (p.endsWith('/rides/active')) return _json({'ride': activeRide, 'blocksBooking': activeRide != null});
        if (p.endsWith('/rides/user')) return _json({'rides': history, 'hasMore': false});
        if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
        if (p.endsWith('/directions')) return _json({'polyline': '', 'durationMin': 5});
        if (p.endsWith('/driver-location')) return _json({'driver': null});
        if (ride != null && p.endsWith('/rides/${ride!['_id']}')) return _json(ride!);
        return _json({});
      });
}

late _HomeServer _home;
Future<void> homeAct(Future<void> Function() body) => http.runWithClient(body, () => _home.client);

Map<String, dynamic> _unpaidOnline() => rideJson(status: 'completed', uiPhase: 'payment', uiPhaseLabel: 'Payment due', awaitingPayment: true)
  ..addAll({'_id': 'r-pay', 'id': 'r-pay', 'paymentMode': 'online', 'paymentStatus': 'pending', 'fare': 240, 'totalFare': 240, 'amountDue': 240});

String _ago(Duration d) => DateTime.now().toUtc().subtract(d).toIso8601String();

// ── 8 · wallet top-up ───────────────────────────────────────────────────────

class _WalletServer {
  int verifyStatus = 502;
  Map<String, dynamic> verifyBody = {'error': 'Bad gateway'};
  List<Map<String, dynamic>> walletTxns = [];
  num balance = 100;
  final orders = <Map<String, dynamic>>[];
  final verifies = <Map<String, dynamic>>[];
  int walletReads = 0;

  MockClient get client => MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/payment/config')) {
          return _json({'razorpay': {'enabled': true, 'keyId': 'rzp_test_x', 'mode': 'test'}, 'cashEnabled': true});
        }
        if (p.endsWith('/payment/razorpay/order')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          orders.add(b);
          return _json({'orderId': 'order_${orders.length}', 'keyId': 'rzp_test_x', 'amount': (b['amount'] as num) * 100, 'currency': 'INR'});
        }
        if (p.endsWith('/payment/razorpay/verify')) {
          verifies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return _json(verifyBody, verifyStatus);
        }
        if (p.endsWith('/wallet') && req.method == 'GET') {
          walletReads++;
          return _json({'balance': balance, 'transactions': walletTxns});
        }
        return _json({});
      });

  /// The server accepts the payment from now on (and credits it once).
  void accept() {
    verifyStatus = 200;
    balance += 500;
    verifyBody = {'success': true, 'balance': balance};
  }
}

late _WalletServer _wallet;
Future<void> walletAct(Future<void> Function() body) => http.runWithClient(body, () => _wallet.client);

class _Opener extends StatefulWidget {
  const _Opener();
  @override
  State<_Opener> createState() => _OpenerState();
}

class _OpenerState extends State<_Opener> {
  final results = <bool>[];
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            key: const ValueKey('open-sheet'),
            onPressed: () async {
              final r = await showAddMoneySheet(context);
              setState(() => results.add(r));
            },
            child: Text('results ${results.join(',')}'),
          ),
        ),
      );
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('open-sheet')));
  await _wait(tester, 600);
}

/// Opens the sheet, picks ₹500 and taps Add.
Future<void> _payFiveHundred(WidgetTester tester) async {
  await _openSheet(tester);
  await tester.tap(find.text('₹500'));
  await _wait(tester, 200);
  await tester.tap(find.byKey(const ValueKey('wallet-topup-add')));
  await _wait(tester, 800);
}

VoidCallback? _addButton(WidgetTester tester) =>
    tester.widget<ElevatedButton>(find.byKey(const ValueKey('wallet-topup-add'))).onPressed;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't', 'token': 't'});
    PushOpen.reset();
    ForegroundPush.reset();
    ApiService.serverClockOffset = null;
  });
  tearDown(() {
    ApiService.serverClockOffset = null;
    L10n.debugSet('en');
  });

  // ── 1 ────────────────────────────────────────────────────────────────────
  group('1 · a ride a captain accepted days ahead is not tracked live yet', () {
    test('scheduledPickupAhead: accepted, more than an hour before its pickup time', () {
      final now = DateTime.utc(2026, 12, 23, 10);
      String iso(Duration d) => now.add(d).toIso8601String();
      expect(scheduledPickupAhead({'status': 'accepted', 'scheduledAt': iso(const Duration(days: 2))}, now: now),
          now.add(const Duration(days: 2)).toLocal());
      expect(scheduledPickupAhead({'status': 'accepted', 'scheduledAt': iso(const Duration(minutes: 61))}, now: now), isNotNull);
      expect(scheduledPickupAhead({'status': 'accepted', 'scheduledAt': iso(const Duration(minutes: 59))}, now: now), isNull,
          reason: 'inside the hour: the live panel');
      expect(scheduledPickupAhead({'status': 'accepted', 'scheduledAt': iso(const Duration(minutes: -5))}, now: now), isNull);
      // Outstation and a hired driver carry their own field.
      expect(scheduledPickupAhead({'status': 'accepted', 'departureAt': iso(const Duration(days: 1))}, now: now), isNotNull);
      expect(scheduledPickupAhead({'status': 'accepted', 'scheduledAt': '', 'hireStartAt': iso(const Duration(days: 1))}, now: now),
          isNotNull);
      // A ride wanted now, or one that has moved on: never "ahead".
      expect(scheduledPickupAhead({'status': 'accepted'}, now: now), isNull);
      for (final st in ['pending', 'arrived', 'ongoing', 'completed', 'cancelled']) {
        expect(scheduledPickupAhead({'status': st, 'scheduledAt': iso(const Duration(days: 2))}, now: now), isNull, reason: st);
      }
      expect(scheduledPickupAhead(null, now: now), isNull);
    });

    testWidgets('two days ahead: "Captain assigned · Pickup at …", the captain, call, chat and cancel; no ETA, no Directions',
        (tester) async {
      final log = <ApiCall>[];
      final at = DateTime.now().add(const Duration(days: 2));
      final overflows = await pumpRide(tester, acceptedFor(at), const Size(400, 860), log: log);
      expect(overflows, isEmpty);
      expect(find.text('Captain assigned'), findsOneWidget);
      expect(find.byKey(const ValueKey('scheduled-assigned')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('scheduled-pickup-at'))).data, startsWith('Pickup at '));
      expect(find.text('Live tracking starts an hour before pickup.'), findsOneWidget);
      expect(find.text('Driver on the way'), findsNothing, reason: 'the captain is not on the way days ahead');
      expect(find.byKey(const ValueKey('driver-away')), findsNothing);
      expect(find.text('Chandrashekhar Balasubramanian'), findsWidgets, reason: 'the captain is shown');
      expect(find.text('Call'), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);
      expect(find.text('4821'), findsOneWidget, reason: 'the PIN, for the day');

      // Two ETA cycles and a dozen location ticks later: nothing billed.
      await act(() => pumpFor(tester, const Duration(seconds: 65), step: const Duration(seconds: 1)));
      expect(_calls(log, '/directions'), 0, reason: 'no Google Directions call for a ride days away');
      expect(_calls(log, '/driver-location'), 0, reason: 'no driver to track yet');
      expect(log.where((c) => c.url.path.endsWith('/rides/ride123')).length, greaterThan(5),
          reason: 'the ride itself is still read (cancel, reassign, arrival)');
      await act(() => scrollSheetToEnd(tester));
      expect(find.text('Cancel Ride'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('an hour before pickup the live panel takes over by itself, with its ETA', (tester) async {
      final log = <ApiCall>[];
      await pumpRide(tester, acceptedFor(DateTime.now().add(const Duration(minutes: 90)), service: 'outstation', field: 'departureAt'),
          const Size(400, 860), log: log);
      expect(find.text('Captain assigned'), findsOneWidget);
      await act(() => pumpFor(tester, const Duration(seconds: 35), step: const Duration(seconds: 1)));
      expect(_calls(log, '/directions'), 0);

      // 40 minutes later (by the server's clock): 50 minutes to pickup.
      ApiService.serverClockOffset = const Duration(minutes: 40);
      await act(() => pumpFor(tester, const Duration(seconds: 35), step: const Duration(seconds: 1)));
      expect(find.text('Captain assigned'), findsNothing);
      expect(find.text('Driver on the way'), findsOneWidget);
      expect(_calls(log, '/driver-location'), greaterThan(0));
      expect(_calls(log, '/directions'), greaterThan(0), reason: 'the live ETA is back');
      await teardown(tester);
    });

    testWidgets('a captain who arrives early gets the live "arrived" panel at once', (tester) async {
      final ride = rideJson(status: 'arrived', uiPhase: 'arrived', uiPhaseLabel: 'Driver has arrived', service: 'rental')
        ..['scheduledAt'] = DateTime.now().add(const Duration(hours: 3)).toUtc().toIso8601String();
      await pumpRide(tester, ride, const Size(400, 860));
      expect(find.text('Captain assigned'), findsNothing);
      expect(find.text('Driver has arrived'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('a ride wanted now is tracked as before', (tester) async {
      final log = <ApiCall>[];
      await pumpRide(tester, rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way'),
          const Size(400, 860), log: log);
      await act(() => pumpFor(tester, const Duration(seconds: 8), step: const Duration(seconds: 1)));
      expect(find.text('Captain assigned'), findsNothing);
      expect(_calls(log, '/driver-location'), greaterThan(0));
      expect(_calls(log, '/directions'), greaterThan(0));
      await teardown(tester);
    });
  });

  // ── 2 ────────────────────────────────────────────────────────────────────
  group('2 · a ticket from a trip is tied to that ride', () {
    late List<Map<String, dynamic>> created;
    MockClient api() => MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/api/user/support/tickets') {
            created.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _json({'success': true, 'ticket': {'id': 't1', 'subject': 'x', 'status': 'open', 'messages': []}}, 201);
          }
          if (req.url.path.endsWith('/user/support/tickets')) return _json({'tickets': []});
          return _json({});
        });

    setUp(() {
      created = [];
      _gps();
    });

    Future<void> openForm(WidgetTester tester) async {
      await tester.tap(find.text('Create Support Ticket'));
      await _wait(tester, 600);
    }

    Future<void> fillAndSend(WidgetTester tester) async {
      await tester.enterText(find.byKey(const ValueKey('ticket-subject')), 'Charged twice');
      await tester.enterText(find.byKey(const ValueKey('ticket-message')), 'The driver took cash and the app also charged me.');
      await tester.tap(find.byKey(const ValueKey('ticket-submit')));
      await _wait(tester, 600);
    }

    testWidgets('Help & Support for a ride → the form says which ride, and the ticket carries its id', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SupportScreen(rideId: 'ride123', rideAt: '2026-12-23T12:00:00.000Z')));
        await _wait(tester, 400);
        await openForm(tester);
        expect(find.byKey(const ValueKey('ticket-ride')), findsOneWidget);
        expect(find.text('About your ride on 23 Dec 2026'), findsOneWidget);
        await fillAndSend(tester);
      }, api);
      expect(created.single['rideId'], 'ride123');
      expect(created.single['subject'], 'Charged twice');
      await _down(tester, 2);
    });

    testWidgets('"New ticket" from My Tickets opened for a ride is tied to it too', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SupportScreen(rideId: 'ride123', rideAt: '2026-12-23T12:00:00.000Z')));
        await _wait(tester, 400);
        await tester.tap(find.text('My Tickets'));
        await _wait(tester, 600);
        expect(tester.widget<MyTicketsScreen>(find.byType(MyTicketsScreen)).rideId, 'ride123');
      }, api);
      await _down(tester, 2);
    });

    testWidgets('Help & Support from the menu: no ride line, no rideId', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SupportScreen()));
        await _wait(tester, 400);
        await openForm(tester);
        expect(find.byKey(const ValueKey('ticket-ride')), findsNothing);
        await fillAndSend(tester);
      }, api);
      expect(created.single.containsKey('rideId'), isFalse);
      await _down(tester, 2);
    });

    testWidgets('Trip details → "Help with this trip" → the ticket names the trip', (tester) async {
      _size(tester, const Size(400, 1600));
      final ride = <String, dynamic>{
        'id': 'r77', 'service': 'taxi', 'status': 'Completed', 'paymentStatus': 'paid', 'paymentMode': 'cash',
        'date': '22/12/2026, 18:40', 'createdAt': '2026-12-22T13:10:00.000Z',
        'from': 'Ratanada, Jodhpur', 'to': 'Sardarpura, Jodhpur', 'baseFare': 240, 'tip': 0, 'total': 240,
        'pickupLat': 26.29, 'pickupLng': 73.02, 'dropLat': 26.28, 'dropLng': 73.03,
        'driver': 'Ramesh Kumar', 'vehicleType': 'Cab',
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(TripDetailScreen(ride: ride)));
        await _wait(tester, 400);
        await tester.tap(find.byKey(const ValueKey('trip-help')));
        await _wait(tester, 600);
        final s = tester.widget<SupportScreen>(find.byType(SupportScreen));
        expect((s.rideId, s.rideAt), ('r77', '2026-12-22T13:10:00.000Z'));
        await openForm(tester);
        expect(find.text('About your ride on 22 Dec 2026'), findsOneWidget);
        await fillAndSend(tester);
      }, api);
      expect(created.single['rideId'], 'r77');
      await _down(tester, 2);
    });

    testWidgets('the live ride\'s Trip details → Support is tied to the ride', (tester) async {
      await pumpRide(tester, rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way'),
          const Size(400, 860));
      await act(() async {
        final list = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
        await tester.drag(list, const Offset(0, -1200));
        await _wait(tester, 800);
        await tester.scrollUntilVisible(find.byKey(const ValueKey('trip-details-button')), 150, scrollable: list);
        await _wait(tester, 500);
        await tester.tap(find.byKey(const ValueKey('trip-details-button')));
        await _wait(tester, 800);
        expect(find.byType(LiveTripDetailsScreen), findsOneWidget);
        await tester.scrollUntilVisible(find.byKey(const ValueKey('trip-details-support')), 200,
            scrollable: find.descendant(of: find.byType(LiveTripDetailsScreen), matching: find.byType(Scrollable)).first);
        await _wait(tester, 500);
        await tester.tap(find.byKey(const ValueKey('trip-details-support')));
        await _wait(tester, 800);
      });
      expect(tester.widget<SupportScreen>(find.byType(SupportScreen)).rideId, 'ride123');
      await teardown(tester);
    });
  });

  // ── 3 ────────────────────────────────────────────────────────────────────
  group('3 · "Trip completed — Tap to see your bill" opens the bill', () {
    test('ride_completed {rideId} is a ride push', () {
      expect(kRidePushTypes, contains('ride_completed'));
      expect(pushTargetFor({'type': 'ride_completed', 'rideId': 'r1'}), const PushTarget('ride', 'r1'));
      expect(pushTargetFor({'type': 'ride_completed'}), isNull);
      expect(pushTargetFor({'type': 'ride_cancelled', 'rideId': 'r1'}), isNull);
    });

    Future<void> tapCompleted(WidgetTester tester, Map<String, dynamic> ride) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        PushService.showForeground(push('Trip completed', 'Thanks for riding with Gora. Tap to see your bill.',
            const {'type': 'ride_completed', 'rideId': 'ride123'}));
        await tapBanner(tester);
        await pumpFor(tester, const Duration(seconds: 2), step: const Duration(milliseconds: 200));
      }, () => mockApi(ride));
    }

    testWidgets('an online ride still to pay: its payment panel, with Pay', (tester) async {
      final ride = rideJson(status: 'completed', uiPhase: 'payment', uiPhaseLabel: 'Payment due', awaitingPayment: true)
        ..addAll({'paymentMode': 'online', 'paymentStatus': 'pending', 'fare': 240, 'totalFare': 240, 'amountDue': 240});
      await tapCompleted(tester, ride);
      expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'ride123');
      expect(find.text('Payment due'), findsWidgets);
      expect(find.text('Pay ₹240'), findsOneWidget);
      expect(find.byType(RatingScreen), findsNothing, reason: 'unpaid: not closed');
      await pushTeardown(tester);
    });

    testWidgets('a settled ride: the bill flow closes into the rating screen with what was paid', (tester) async {
      final ride = rideJson(status: 'completed', uiPhase: 'completed', uiPhaseLabel: 'Completed')
        ..addAll({'paymentMode': 'wallet', 'paymentStatus': 'paid', 'fare': 240, 'totalFare': 240, 'amountDue': 240, 'riderWalletDebit': 240});
      await tapCompleted(tester, ride);
      expect(find.byType(RatingScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('rating-skip')), findsOneWidget);
      expect(tester.widget<RatingScreen>(find.byType(RatingScreen)).rideId, 'ride123');
      await pushTeardown(tester);
    });

    testWidgets('the ride screen already open: no second copy', (tester) async {
      final ride = rideJson(status: 'completed', uiPhase: 'payment', uiPhaseLabel: 'Payment due', awaitingPayment: true)
        ..addAll({'paymentMode': 'online', 'paymentStatus': 'pending', 'amountDue': 240});
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(pushApp());
        PushOpen.homeReady();
        SessionGuard.navigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const ActiveRideScreen(rideId: 'ride123')));
        await pumpFor(tester, const Duration(milliseconds: 1600), step: const Duration(milliseconds: 200));
        PushService.showForeground(push('Trip completed', 'Tap to see your bill.', const {'type': 'ride_completed', 'rideId': 'ride123'}));
        await tapBanner(tester);
      }, () => mockApi(ride));
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsOneWidget);
      await pushTeardown(tester);
    });
  });

  // ── 4 ────────────────────────────────────────────────────────────────────
  group('4 · home: a trip over but unpaid is "Payment due", not "Active ride"', () {
    setUp(() {
      _home = _HomeServer();
      _gps(on: false);
    });

    testWidgets('"Payment due" · "Pay now", and the tap opens the payment', (tester) async {
      _size(tester);
      _home.activeRide = _unpaidOnline();
      _home.ride = _unpaidOnline();
      // Home would open the ride screen over itself on start; this looks at
      // home's banner (as when the rider has come back from the ride screen).
      ActiveRideScreen.open.add('r-pay');
      addTearDown(() => ActiveRideScreen.open.remove('r-pay'));
      await homeAct(() async {
        await tester.pumpWidget(_app(const HomeScreen()));
        await _wait(tester, 1500);
      });
      expect(find.byKey(const ValueKey('active-ride-banner')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('active-ride-banner')), matching: find.text('Payment due')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('active-ride-banner-chip'))).data, 'Pay now');
      expect(find.text('Active ride'), findsNothing);
      expect(find.text('Live'), findsNothing);

      ActiveRideScreen.open.remove('r-pay');
      await homeAct(() async {
        await tester.tap(find.byKey(const ValueKey('active-ride-banner')));
        await _wait(tester, 1500);
      });
      expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'r-pay');
      expect(find.text('Pay ₹240'), findsOneWidget);
      await homeAct(() => _down(tester));
    });

    testWidgets('a live ride keeps its own words and "Live"', (tester) async {
      _size(tester);
      _home.activeRide = rideJson(status: 'ongoing', uiPhase: 'ongoing')..addAll({'_id': 'r-live'});
      ActiveRideScreen.open.add('r-live');
      addTearDown(() => ActiveRideScreen.open.remove('r-live'));
      await homeAct(() async {
        await tester.pumpWidget(_app(const HomeScreen()));
        await _wait(tester, 1500);
      });
      expect(find.text('Trip in progress'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('active-ride-banner-chip'))).data, 'Live');
      await homeAct(() => _down(tester));
    });
  });

  // ── 5 ────────────────────────────────────────────────────────────────────
  group('5 · the rating screen can always be skipped', () {
    setUp(() {
      _home = _HomeServer();
      _gps(on: false);
    });

    testWidgets('"Skip for now" from the start; home, ready to book, and that ride is not asked about again', (tester) async {
      _size(tester);
      // The same trip is the newest in the history, completed and unrated —
      // what home would ask about on its own.
      _home.history = [
        {
          '_id': 'r-rate', 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab', 'fare': 240,
          'driverId': 'd1', 'driver': {'name': 'Ravi'}, 'driverRating': null,
          'completedAt': _ago(const Duration(minutes: 5)), 'createdAt': _ago(const Duration(minutes: 30)),
          'paymentMode': 'cash',
        },
      ];
      await homeAct(() async {
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ravi', vehicleName: 'Cab', rideId: 'r-rate')));
        await _wait(tester, 300);
      });
      expect(find.byKey(const ValueKey('rating-skip')), findsOneWidget, reason: 'no failed send needed first');
      expect(find.text('Skip for now'), findsOneWidget);
      await homeAct(() async {
        await tester.tap(find.byKey(const ValueKey('rating-skip')));
        await _wait(tester, 2500);
      });
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(RatingScreen), findsNothing, reason: 'home does not ask again about the skipped ride');
      expect(await RatingPrompts.asked('r-rate'), isTrue);
      expect(_home.hits('/rides/r-rate/rate'), isEmpty, reason: 'nothing was sent');
      await homeAct(() => _down(tester));
    });

    testWidgets('Skip is off while a rating is on its way, and back if it fails', (tester) async {
      _size(tester);
      final api = MockClient((req) async {
        await Future<void>.delayed(const Duration(seconds: 2));
        return _json({'error': 'Server busy'}, 503);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ravi', vehicleName: 'Cab', rideId: 'r-x')));
        await _wait(tester, 300);
        await tester.tap(find.byKey(const ValueKey('rating-star-5')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('rating-submit')));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey('rating-skip')), findsNothing);
        await _wait(tester, 2500);
        expect(find.byKey(const ValueKey('rating-skip')), findsOneWidget);
      }, () => api);
      await _down(tester);
    });
  });

  // ── 6 ────────────────────────────────────────────────────────────────────
  group('6 · pushes in the rider\'s language', () {
    late List<Map<String, dynamic>> sent;
    MockClient api() => MockClient((req) async {
          if (req.url.path.endsWith('/auth/user/fcm-token')) {
            sent.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _json({'success': true});
          }
          return _json({});
        });

    setUp(() {
      sent = [];
      PushService.currentToken = () async => 'fcm-1';
    });

    test('the app\'s seven codes go as they are (Rajasthani is raj), anything else as English', () {
      for (final c in ['en', 'hi', 'gu', 'mr', 'pa', 'bn', 'raj']) {
        expect(pushLanguageCode(c), c);
      }
      expect(pushLanguageCode('ta'), 'en');
      expect(pushLanguageCode(''), 'en');
    });

    test('the token goes with the language; a change of language sends it again, once', () async {
      L10n.debugSet('gu');
      await http.runWithClient(() async {
        await PushService.languageChanged();
        await PushService.languageChanged(); // nothing new: not sent again
        L10n.debugSet('raj');
        await PushService.languageChanged();
      }, api);
      expect(sent, [
        {'token': 'fcm-1', 'platform': 'android', 'language': 'gu'},
        {'token': 'fcm-1', 'platform': 'android', 'language': 'raj'},
      ]);
    });

    test('picking a language in the app re-sends the token with it', () async {
      L10n.debugSet('en');
      await http.runWithClient(() async {
        await PushService.languageChanged();
        PushService.watchLanguage();
        await L10n.instance.set('hi');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }, api);
      expect(sent.map((b) => b['language']), ['en', 'hi']);
      expect(sent.last['token'], 'fcm-1');
    });

    test('signed out: nothing is sent', () async {
      SharedPreferences.setMockInitialValues({});
      await http.runWithClient(PushService.languageChanged, api);
      expect(sent, isEmpty);
    });

    test('the old body still works: language is only an extra field', () async {
      await ApiService.saveToken('t');
      await http.runWithClient(() => ApiService.saveFcmToken('fcm-2', 'android'), api);
      expect(sent.single, {'token': 'fcm-2', 'platform': 'android'});
    });
  });

  // ── 8 ────────────────────────────────────────────────────────────────────
  group('8 · a wallet top-up being confirmed cannot be paid twice', () {
    final realCheckout = PaymentService.openCheckout;
    final realTell = PaymentService.tellRider;
    final realTimeout = PaymentService.walletConfirmTimeout;
    late List<Map<String, dynamic>> checkouts;
    late List<String> told;

    setUp(() {
      _wallet = _WalletServer();
      checkouts = [];
      told = [];
      PaymentService.tellRider = told.add;
      PaymentService.openCheckout = (o) async {
        checkouts.add(o);
        return CheckoutOutcome.paid(paymentId: 'pay_${checkouts.length}', orderId: o['order_id']?.toString(), signature: 'sig');
      };
    });
    tearDown(() {
      PaymentService.openCheckout = realCheckout;
      PaymentService.tellRider = realTell;
      PaymentService.walletConfirmTimeout = realTimeout;
    });

    test('topUpWallet: verify with no final answer is "confirming", and the wait is kept', () async {
      final r = await http.runWithClient(() => PaymentService.topUpWallet(amount: 500), () => _wallet.client);
      expect(r.success, isFalse);
      expect(r.confirming, isTrue);
      expect(r.error, PaymentService.confirmingLater);
      expect((PaymentService.walletTopUpWait?.orderId, PaymentService.walletTopUpWait?.paymentId, PaymentService.walletTopUpWait?.amount),
          ('order_1', 'pay_1', 500));
    });

    test('topUpWallet: refused for good is a plain failure, nothing waited for', () async {
      _wallet.verifyStatus = 400;
      _wallet.verifyBody = {'error': 'Payment verification failed'};
      final r = await http.runWithClient(() => PaymentService.topUpWallet(amount: 500), () => _wallet.client);
      expect((r.success, r.confirming), (false, false));
      expect(PaymentService.walletTopUpWait, isNull);
    });

    testWidgets('"Confirming your payment…": Add stays off; the retry confirms it and the sheet closes, one payment',
        (tester) async {
      _size(tester, const Size(400, 1000));
      await walletAct(() async {
        await tester.pumpWidget(_app(const _Opener()));
        await _payFiveHundred(tester);
        expect(find.byKey(const ValueKey('topup-confirming')), findsOneWidget);
        expect(find.text('Confirming your payment…'), findsOneWidget);
        expect(_addButton(tester), isNull, reason: 'no second payment while the first is being confirmed');
        await tester.tap(find.byKey(const ValueKey('wallet-topup-add')), warnIfMissed: false);
        await _wait(tester, 500);
        expect(_wallet.orders, hasLength(1));

        // Ten seconds on, still not confirmed: still off.
        await pumpFor(tester, const Duration(seconds: 11), step: const Duration(seconds: 1));
        expect(_addButton(tester), isNull);
        expect(_wallet.verifies, hasLength(2), reason: 'the kept proof was sent again');

        _wallet.accept();
        await pumpFor(tester, const Duration(seconds: 11), step: const Duration(seconds: 1));
      });
      expect(find.byType(AddMoneySheet), findsNothing);
      expect(find.text('results true'), findsOneWidget, reason: 'the wallet page reloads');
      expect(find.text('₹500 added to wallet'), findsOneWidget);
      expect(_wallet.orders, hasLength(1));
      expect(checkouts, hasLength(1));
      expect(PaymentService.walletTopUpWait, isNull);
      await _down(tester, 4);
    });

    testWidgets('the wallet shows the credit (the webhook got there first): done', (tester) async {
      _size(tester, const Size(400, 1000));
      await walletAct(() async {
        await tester.pumpWidget(_app(const _Opener()));
        await _payFiveHundred(tester);
        expect(_addButton(tester), isNull);
        _wallet.walletTxns = [
          {'type': 'credit', 'amount': 500, 'source': 'recharge', 'ref': 'pay_1', 'note': 'Money added via Razorpay'},
        ];
        await pumpFor(tester, const Duration(seconds: 11), step: const Duration(seconds: 1));
      });
      expect(_wallet.walletReads, greaterThan(0));
      expect(find.text('results true'), findsOneWidget);
      expect(_wallet.orders, hasLength(1));
      await _down(tester, 4);
    });

    testWidgets('closed and opened again while it is confirmed: still off', (tester) async {
      _size(tester, const Size(400, 1000));
      await walletAct(() async {
        await tester.pumpWidget(_app(const _Opener()));
        await _payFiveHundred(tester);
        await tester.tap(find.byTooltip('Close'));
        await _wait(tester, 600);
        expect(find.text('results false'), findsOneWidget);
        await _openSheet(tester);
        expect(find.byKey(const ValueKey('topup-confirming')), findsOneWidget);
        await tester.tap(find.text('₹500'));
        await _wait(tester, 200);
        expect(_addButton(tester), isNull);
        await tester.tap(find.byKey(const ValueKey('wallet-topup-add')), warnIfMissed: false);
        await _wait(tester, 500);
        expect(_wallet.orders, hasLength(1));
        await tester.tap(find.byTooltip('Close'));
        await _wait(tester, 600);
      });
      await _down(tester, 4);
    });

    testWidgets('no answer for too long: Add comes back, with "check before paying again"', (tester) async {
      _size(tester, const Size(400, 1000));
      PaymentService.walletConfirmTimeout = Duration.zero;
      await walletAct(() async {
        await tester.pumpWidget(_app(const _Opener()));
        await _payFiveHundred(tester);
        expect(_addButton(tester), isNull);
        await pumpFor(tester, const Duration(seconds: 11), step: const Duration(seconds: 1));
        expect(find.byKey(const ValueKey('topup-confirming')), findsNothing);
        expect(_addButton(tester), isNotNull);
        expect(find.textContaining("We couldn't confirm the payment."), findsOneWidget);
        await tester.tap(find.byTooltip('Close'));
        await _wait(tester, 600);
      });
      expect(PaymentService.walletTopUpWait, isNull);
      await _down(tester, 4);
    });

    testWidgets('the checkout closed without its answer, then the late success: credited, the sheet closes', (tester) async {
      _size(tester, const Size(400, 1000));
      PaymentService.openCheckout = (o) async {
        checkouts.add(o);
        return const CheckoutOutcome.failed(null, failure: CheckoutFailure.unknown);
      };
      await walletAct(() async {
        await tester.pumpWidget(_app(const _Opener()));
        await _payFiveHundred(tester);
        expect(find.byKey(const ValueKey('topup-confirming')), findsOneWidget, reason: 'Razorpay may have the money');
        expect(_addButton(tester), isNull);
        await pumpFor(tester, const Duration(seconds: 11), step: const Duration(seconds: 1));
        expect(_addButton(tester), isNull, reason: 'its answer is still outstanding');

        _wallet.accept();
        await PaymentService.lateCheckoutSuccess(
            const CheckoutOutcome.paid(paymentId: 'pay_9', orderId: 'order_1', signature: 'sig'), {'order_id': 'order_1'});
        await pumpFor(tester, const Duration(seconds: 11), step: const Duration(seconds: 1));
      });
      expect(told, [kLatePaymentConfirmed]);
      expect(find.text('results true'), findsOneWidget);
      expect(_wallet.orders, hasLength(1));
      await _down(tester, 4);
    });
  });
}
