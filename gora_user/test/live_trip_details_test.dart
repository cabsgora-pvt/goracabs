import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/live_trip_details_screen.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 15 — "Trip details" on the live ride, in every phase before the ride
// ends: everything about the ride on one page (Rapido style), and changing the
// payment method before the trip ends (POST /rides/{id}/payment-mode). The
// server decides; the page shows what it said.
// ─────────────────────────────────────────────────────────────────────────────

const _id = 'ride0000abc123';

Map<String, dynamic> _ride(String phase) {
  final status = switch (phase) {
    'finding' => 'pending',
    'assigned' => 'accepted',
    'arrived' => 'arrived',
    _ => 'ongoing',
  };
  return {
    '_id': _id,
    'status': status,
    'uiPhase': phase,
    'uiPhaseLabel': '',
    if (phase == 'payment') 'awaitingPayment': true,
    'service': 'taxi',
    'vehicleType': 'Cab',
    'createdAt': DateTime.now().subtract(const Duration(minutes: 12)).toUtc().toIso8601String(),
    'otp': '4821',
    'fare': 240,
    'tip': 10,
    'waitingChargeTotal': 15,
    'couponCode': 'GORA10',
    'couponDiscount': 20,
    'paymentMode': 'cash',
    'pickupLat': 23.0225, 'pickupLng': 72.5714,
    'dropLat': 23.0732, 'dropLng': 72.6208,
    'pickupAddress': 'Shop 14, Sardar Patel Complex, Navrangpura, Ahmedabad',
    'dropAddress': 'Silver Oak Residency, Bodakdev, Ahmedabad',
    'stops': [
      {'address': 'Law Garden, Ellisbridge', 'lat': 23.03, 'lng': 72.56},
    ],
    if (phase != 'finding')
      'driver': {
        'name': 'Ramesh Patel',
        'phone': '+919876543210',
        'rating': 4.8,
        'totalRides': 52,
        'vehicleModel': 'Maruti Dzire',
        'vehicleNumber': 'GJ01AB1234',
        'vehicleTypeName': 'Cab',
      },
  };
}

class RideServer {
  RideServer(this.ride);
  Map<String, dynamic> ride;
  final requests = <http.Request>[];
  num wallet = 500;
  /// The answer to POST /payment-mode; null: accept it.
  http.Response? Function(String mode)? refuse;

  int indexOf(bool Function(http.Request r) test, [int from = 0]) {
    for (var i = from; i < requests.length; i++) {
      if (test(requests[i])) return i;
    }
    return -1;
  }

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        http.Response json(Object o, [int s = 200]) => http.Response(jsonEncode(o), s);
        if (p.endsWith('/payment-mode')) {
          final mode = (jsonDecode(req.body) as Map)['paymentMode'] as String;
          final r = refuse?.call(mode);
          if (r != null) return r;
          ride = {...ride, 'paymentMode': mode};
          return json({'success': true, 'paymentMode': mode});
        }
        if (p.endsWith('/payment/config')) {
          return json({'razorpay': {'enabled': true}, 'cashEnabled': true, 'walletEnabled': true});
        }
        if (p.endsWith('/wallet')) return json({'balance': wallet});
        if (p.endsWith('/rides/nearby-drivers')) return json({'drivers': []});
        if (p.endsWith('/driver-location')) {
          return json({'status': ride['status'], 'driver': ride['status'] == 'pending' ? null : {'lat': 23.03, 'lng': 72.58, 'heading': 45}});
        }
        if (p.endsWith('/directions')) return json({'polyline': '_p~iF~ps|U_ulLnnqC', 'durationMin': 9, 'distanceKm': 3});
        if (p.endsWith('/messages')) return json({'messages': []});
        if (p.endsWith('/cancel-fee')) return json({'fee': 0, 'appliesNow': false});
        if (p.endsWith('/rides/$_id')) return json(ride);
        return json({});
      });
}

late RideServer server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

Future<void> advance(WidgetTester tester, Duration d) async {
  for (var i = 0; i < d.inMilliseconds ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<List<String>> openRide(WidgetTester tester, Map<String, dynamic> ride,
    {Size size = const Size(400, 860), bool dark = false}) async {
  server = RideServer(ride);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Cab'));
  final overflows = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed')) {
      overflows.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  addTearDown(() => FlutterError.onError = previous);
  await act(() async {
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        home: const ActiveRideScreen(rideId: _id),
      ),
    ));
    // Past the first 3 s poll, which settles the sheet for the phase (an
    // ongoing trip collapses it to the peek).
    await advance(tester, const Duration(milliseconds: 3500));
  });
  return overflows;
}

final _button = find.byKey(const ValueKey('trip-details-button'), skipOffstage: false);

/// Opens the ride sheet fully (it snaps), then scrolls it to the Trip
/// details row.
Future<void> toButton(WidgetTester tester) => act(() async {
      final list = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
      await tester.drag(list, const Offset(0, -1200));
      await advance(tester, const Duration(milliseconds: 800));
      await tester.scrollUntilVisible(find.byKey(const ValueKey('trip-details-button')), 150, scrollable: list);
      await tester.pump(const Duration(milliseconds: 500));
    });

/// Scrolls the ride sheet to the Trip details row and opens it.
Future<void> openDetails(WidgetTester tester) async {
  await toButton(tester);
  await act(() async {
    await tester.tap(find.byKey(const ValueKey('trip-details-button')));
    await advance(tester, const Duration(milliseconds: 600));
  });
  expect(find.byType(LiveTripDetailsScreen), findsOneWidget);
}

Finder inCard(String key, Finder f) => find.descendant(of: find.byKey(ValueKey(key)), matching: f);

Future<void> scrollPage(WidgetTester tester, Finder f) async {
  await tester.scrollUntilVisible(f, 200,
      scrollable: find.descendant(of: find.byType(LiveTripDetailsScreen), matching: find.byType(Scrollable)).first);
  // Let the scroll settle before anything is tapped.
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  while (tester.takeException() != null) {}
}

/// Change → the picker → [mode].
Future<void> pickPayment(WidgetTester tester, String mode) => act(() async {
      await scrollPage(tester, find.byKey(const ValueKey('trip-details-change-payment')));
      await tester.tap(find.byKey(const ValueKey('trip-details-change-payment')));
      await advance(tester, const Duration(milliseconds: 500));
      await tester.tap(find.byKey(ValueKey('pay-option-$mode')));
      await advance(tester, const Duration(milliseconds: 500));
    });

/// A small `'…'.tr` / `'…'.trf(` scanner, for the new file's own strings.
List<String> trKeys(String src) => [
      for (final m in RegExp(r"""'((?:[^'\\\n]|\\.)*)'\s*\.\s*trf?\b""").allMatches(src)) m.group(1)!.replaceAll(r"\'", "'"),
      for (final m in RegExp(r'''"((?:[^"\\\n]|\\.)*)"\s*\.\s*trf?\b''').allMatches(src)) m.group(1)!,
    ];

void main() {
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);
  setUp(() {
    SharedPreferences.setMockInitialValues({'token': 't', 'user_token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async => true);
  });

  group('Trip details in every phase before the ride ends', () {
    const statusFor = {
      'finding': 'Looking for nearby drivers',
      'assigned': 'Driver on the way',
      'arrived': 'Driver has arrived',
      'ongoing': 'Trip in progress',
      'payment': 'Payment due',
    };
    for (final phase in statusFor.keys) {
      testWidgets('$phase: the button, and the full page', (tester) async {
        await openRide(tester, _ride(phase));
        await toButton(tester);
        expect(find.descendant(of: _button, matching: find.text('Payment: Cash')), findsOneWidget);
        await openDetails(tester);

        // Ride id, when, status.
        expect(find.text('Ride ID #ABC123'), findsOneWidget);
        expect(find.textContaining('Booked Today, '), findsOneWidget);
        expect(inCard('trip-details-status', find.text(statusFor[phase]!)), findsOneWidget);
        // Pickup → stop → drop.
        expect(inCard('trip-details-route', find.text('Shop 14, Sardar Patel Complex, Navrangpura, Ahmedabad')), findsOneWidget);
        expect(inCard('trip-details-route', find.text('Stop 1')), findsOneWidget);
        expect(inCard('trip-details-route', find.text('Law Garden, Ellisbridge')), findsOneWidget);
        expect(inCard('trip-details-route', find.text('Silver Oak Residency, Bodakdev, Ahmedabad')), findsOneWidget);
        // The PIN while the trip has not started.
        final pinWanted = phase == 'finding' || phase == 'assigned' || phase == 'arrived';
        expect(find.byKey(const ValueKey('trip-details-pin')), pinWanted ? findsOneWidget : findsNothing);
        // Driver and vehicle once assigned.
        await act(() => scrollPage(tester, find.byKey(const ValueKey('trip-details-fare'))));
        if (phase == 'finding') {
          expect(find.byKey(const ValueKey('trip-details-no-driver')), findsOneWidget);
        } else {
          expect(inCard('trip-details-driver', find.text('Ramesh Patel')), findsOneWidget);
          expect(inCard('trip-details-driver', find.textContaining('GJ01AB1234')), findsWidgets);
          expect(inCard('trip-details-driver', find.textContaining('Maruti Dzire')), findsWidgets);
        }
        // The fare, line by line: 240 + 15 waiting + 10 tip − 20 coupon = 245.
        expect(inCard('trip-details-fare', find.text('Ride fare')), findsOneWidget);
        expect(inCard('trip-details-fare', find.text('₹240')), findsOneWidget);
        expect(inCard('trip-details-fare', find.text('₹15')), findsOneWidget);
        expect(inCard('trip-details-fare', find.text('−₹20')), findsOneWidget);
        expect(inCard('trip-details-total', find.text('₹245')), findsOneWidget);
        // Payment, Change while the server takes one, the coupon.
        await act(() => scrollPage(tester, find.byKey(const ValueKey('trip-details-coupon'))));
        expect(inCard('trip-details-mode', find.text('Cash')).evaluate().isNotEmpty ||
            find.byKey(const ValueKey('trip-details-mode')).evaluate().isNotEmpty, isTrue);
        expect(find.text('Cash'), findsWidgets);
        expect(find.byKey(const ValueKey('trip-details-change-payment')), phase == 'payment' ? findsNothing : findsOneWidget);
        if (phase == 'payment') expect(find.byKey(const ValueKey('trip-details-payment-fixed')), findsOneWidget);
        expect(find.text('Coupon GORA10 applied: ₹20 off'), findsOneWidget);
        // Support / Share always; Cancel only before the trip starts.
        await act(() => scrollPage(tester, find.byKey(const ValueKey('trip-details-share'))));
        expect(find.byKey(const ValueKey('trip-details-support')), findsOneWidget);
        expect(find.byKey(const ValueKey('trip-details-cancel')), pinWanted ? findsOneWidget : findsNothing);
        await teardown(tester);
      });
    }

    testWidgets('a completed trip takes the page away with the ride screen', (tester) async {
      await openRide(tester, _ride('ongoing'));
      await openDetails(tester);
      server.ride = {..._ride('ongoing'), 'status': 'completed', 'uiPhase': 'completed', 'paymentStatus': 'paid', 'amountDue': 245};
      await act(() => advance(tester, const Duration(seconds: 4)));
      expect(find.byType(LiveTripDetailsScreen, skipOffstage: false), findsNothing);
      expect(find.byType(RatingScreen), findsOneWidget);
      // The rating screen took the ride screen's place: nothing left under it.
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
      await teardown(tester);
    });

    testWidgets('Cancel from the page uses the ride screen\'s own cancel', (tester) async {
      await openRide(tester, _ride('assigned'));
      await openDetails(tester);
      await act(() async {
        await scrollPage(tester, find.byKey(const ValueKey('trip-details-cancel')));
        await tester.tap(find.byKey(const ValueKey('trip-details-cancel')));
        await advance(tester, const Duration(milliseconds: 800));
      });
      expect(find.byType(LiveTripDetailsScreen), findsNothing);
      expect(find.text('Driver is too far'), findsOneWidget, reason: 'the reasons sheet');
      expect(server.requests.where((r) => r.url.path.endsWith('/cancel')), isEmpty, reason: 'nothing cancelled yet');
      await teardown(tester);
    });
  });

  group('changing the payment method', () {
    testWidgets('accepted: sent, the ride is read again, every view shows it', (tester) async {
      await openRide(tester, _ride('assigned'));
      await openDetails(tester);
      // The 3 s status poll runs at 3, 6, 9 s. The change goes out at ~6.5 s,
      // so a read of the ride in the 0.2 s after it can only be the refresh
      // the change itself asks for.
      await act(() => advance(tester, const Duration(seconds: 1)));
      final before = server.requests.length;
      await act(() async {
        await scrollPage(tester, find.byKey(const ValueKey('trip-details-change-payment')));
        await tester.tap(find.byKey(const ValueKey('trip-details-change-payment')));
        await advance(tester, const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const ValueKey('pay-option-wallet')));
        await advance(tester, const Duration(milliseconds: 200));
      });
      final post = server.indexOf((r) => r.method == 'POST' && r.url.path.endsWith('/rides/$_id/payment-mode'), before);
      expect(post, isNot(-1));
      expect(jsonDecode(server.requests[post].body), {'paymentMode': 'wallet'});
      expect(server.requests[post].headers['Authorization'], 'Bearer t');
      // Read again at once (not at the next 3 s poll).
      expect(server.indexOf((r) => r.method == 'GET' && r.url.path.endsWith('/rides/$_id'), post + 1), isNot(-1));
      expect(find.byKey(const ValueKey('payment-changed')), findsOneWidget);
      expect(find.text('Payment method changed to Gora Wallet'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('trip-details-mode')), matching: find.text('Gora Wallet')).evaluate().isNotEmpty ||
          (tester.widget<Text>(find.byKey(const ValueKey('trip-details-mode'))).data == 'Gora Wallet'), isTrue);
      // Back on the ride screen, the sheet says so too.
      await act(() async {
        await tester.tap(find.byTooltip('Back'));
        await advance(tester, const Duration(milliseconds: 600));
      });
      await toButton(tester);
      expect(find.descendant(of: _button, matching: find.text('Payment: Gora Wallet')), findsOneWidget);
      await teardown(tester);
    });

    const refusals = {
      'PREPAID': 'This trip was paid when you booked it.',
      'PAYMENT_LOCKED': 'The driver has already asked for payment.',
      'INSUFFICIENT_WALLET': 'Your wallet has ₹50; this ride needs ₹245.',
    };
    for (final e in refusals.entries) {
      testWidgets('409 ${e.key}: the server\'s words, and the method stays', (tester) async {
        await openRide(tester, _ride('ongoing'));
        await openDetails(tester);
        server.refuse = (_) => http.Response(jsonEncode({
              'code': e.key,
              'error': e.value,
              if (e.key == 'INSUFFICIENT_WALLET') ...{'walletBalance': 50, 'amountDue': 245},
            }), 409, headers: {'content-type': 'application/json; charset=utf-8'});
        await pickPayment(tester, 'wallet');
        expect(find.text(e.value), findsOneWidget);
        expect(find.byKey(ValueKey('payment-refused-${e.key}')), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const ValueKey('trip-details-mode'))).data, 'Cash');
        final short = e.key == 'INSUFFICIENT_WALLET';
        // "Add money" for a short wallet: on the snack bar and on the page.
        expect(find.widgetWithText(SnackBarAction, 'Add money'), short ? findsOneWidget : findsNothing);
        expect(find.byKey(const ValueKey('trip-details-add-money')), short ? findsOneWidget : findsNothing);
        if (short) expect(find.text('Wallet ₹50 · ₹245 needed'), findsOneWidget);
        await teardown(tester);
      });
    }

    testWidgets('400 for a mode the server does not take: its error is shown', (tester) async {
      await openRide(tester, _ride('assigned'));
      await openDetails(tester);
      server.refuse = (_) => http.Response(jsonEncode({'error': 'Invalid payment mode'}), 400);
      await pickPayment(tester, 'online');
      expect(find.text('Invalid payment mode'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('trip-details-mode'))).data, 'Cash');
      await teardown(tester);
    });

    test('with no text from the server, each refusal still says why', () {
      PaymentChange c(Map<String, dynamic> r) => PaymentChange.of(r, 'wallet');
      expect(c({'success': true, 'paymentMode': 'wallet'}).ok, isTrue);
      expect(c({'success': true, 'paymentMode': 'wallet'}).mode, 'wallet');
      expect(c({'code': 'PREPAID', 'httpStatus': 409}).message, contains('paid for when you booked'));
      expect(c({'code': 'PAYMENT_LOCKED', 'httpStatus': 409}).message, contains('already been requested'));
      final short = c({'code': 'INSUFFICIENT_WALLET', 'httpStatus': 409, 'walletBalance': 50, 'amountDue': 245});
      expect(short.walletShort, isTrue);
      expect(short.shortBy, 195);
      expect(short.message, contains('Not enough money'));
      expect(c({'httpStatus': 400}).message, contains('not available'));
      expect(c({'httpStatus': 404, 'error': 'Ride not found'}).message, 'Ride not found');
      expect(c({'error': 'Could not reach Gora.'}).ok, isFalse);
    });

    test('who may change it', () {
      expect(canChangeRidePayment(_ride('finding')), isTrue);
      expect(canChangeRidePayment(_ride('ongoing')), isTrue);
      expect(canChangeRidePayment(_ride('payment')), isFalse);
      expect(canChangeRidePayment({..._ride('ongoing'), 'status': 'completed'}), isFalse);
      expect(canChangeRidePayment({..._ride('assigned'), 'service': 'outstation', 'paymentMode': 'online', 'prepaidAmount': 5400}), isFalse);
    });

    test('the fare lines add up to what the rider pays', () {
      final r = _ride('ongoing');
      final lines = liveFareLines(r);
      expect(lines.fold<num>(0, (a, l) => a + l.amount), liveFareTotal(r));
      expect(liveFareTotal(r), 245);
      // Co-riders paid part, and a server amountDue it does not itemise.
      final split = {...r, 'splitCollected': 100, 'amountDue': 160};
      final l2 = liveFareLines(split);
      expect(l2.fold<num>(0, (a, l) => a + l.amount), 160);
      expect(l2.map((l) => l.label), contains('Paid by co-riders'));
    });
  });

  group('320 px, dark, Hindi', () {
    tearDown(() => L10n.debugSet('en'));

    test('every string on the page and the new ride-sheet row has Hindi', () {
      final keys = {
        ...trKeys(File('lib/screens/live_trip_details_screen.dart').readAsStringSync()),
        'Trip details', 'Payment: {method}',
      };
      expect(keys.length, greaterThan(40), reason: 'the scan found the strings');
      final missing = [for (final k in keys) if (hiStrings[k] == null) k];
      expect(missing, isEmpty);
      // Same {placeholders}.
      for (final k in keys) {
        final ph = RegExp(r'\{\w+\}');
        expect(ph.allMatches(hiStrings[k]!).map((m) => m[0]).toSet(), ph.allMatches(k).map((m) => m[0]).toSet(), reason: k);
      }
    });

    for (final dark in [false, true]) {
      testWidgets('the page fits 320 px in Hindi (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        final overflows = await openRide(tester, _ride('assigned'), size: const Size(320, 568), dark: dark);
        await openDetails(tester);
        expect(find.text('Trip details'.tr), findsOneWidget);
        expect(find.text('Trip details'), findsNothing);
        await act(() => scrollPage(tester, find.byKey(const ValueKey('trip-details-share'))));
        expect(find.text('Share ride'.tr), findsOneWidget);
        // An INSUFFICIENT_WALLET refusal fits too.
        server.refuse = (_) => http.Response(jsonEncode({'code': 'INSUFFICIENT_WALLET', 'walletBalance': 50, 'amountDue': 245}), 409);
        await pickPayment(tester, 'wallet');
        expect(find.byKey(const ValueKey('trip-details-add-money')), findsOneWidget);
        if (dark) {
          final page = tester.element(find.byType(LiveTripDetailsScreen));
          final scaffold = tester.widget<Scaffold>(find.descendant(of: find.byType(LiveTripDetailsScreen), matching: find.byType(Scaffold)));
          expect(scaffold.backgroundColor, isNot(Colors.white));
          expect(Theme.of(page).brightness, Brightness.dark);
        }
        expect(overflows, isEmpty);
        await teardown(tester);
      });
    }
  });
}
