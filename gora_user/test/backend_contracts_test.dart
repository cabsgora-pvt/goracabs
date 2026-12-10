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
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/screens/split_requests_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/duration_format.dart';
import 'package:customer_app/utils/parcel_sizes.dart';
import 'package:customer_app/widgets/cancel_reasons_sheet.dart';

import 'active_ride_screen_test.dart' as base;

// ─────────────────────────────────────────────────────────────────────────────
// The rider app against the backend's final contracts:
//
//  * GET cancel-fee: `waived` (true, or why), `freeUntil`, `lateAt` — the
//    cancel sheet says when cancelling is free.
//  * report-issue driver_unreachable: a late driver is cancelled with no fee;
//    a driver on time (DRIVER_ON_THE_WAY) carries `lateAt`, the time a free
//    cancel opens.
//  * Split: the rider's own number and a repeated number are caught in the
//    sheet before sending (the server's OWN_NUMBER / DUPLICATE_NUMBER); paying
//    a share of your own ride (OWN_RIDE) reads in the app's language.
//  * Parcel weight: sizes over 500 kg are never offered; a refused weight
//    (INVALID_WEIGHT / WEIGHT_TOO_HIGH) is said as such.
// (Booking limits — 429 BOOKING_LIMIT, 409 SCHEDULED_LIMIT — and the weight
// guard on the estimate are in hindi_services_test.dart.)
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

Map<String, dynamic> _assigned() =>
    base.rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way');

Future<void> _settle(WidgetTester tester, [int steps = 6]) async {
  await tester.pump();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

String _iso(DateTime t) => t.toUtc().toIso8601String();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'token': 'test'});
    ApiService.serverClockOffset = null;
    L10n.debugSet('en');
  });
  tearDown(() => L10n.debugSet('en'));

  // ── Cancel-fee preview ─────────────────────────────────────────────────────
  group('cancel-fee preview: waived, freeUntil, lateAt', () {
    test('the free line, judged at the server time', () {
      final now = DateTime(2026, 12, 10, 16, 0);
      String at(int min) => _iso(now.add(Duration(minutes: min)));
      String? line(Map<String, dynamic> res) => cancelFreeNotice(res, now: now);

      expect(line({'fee': 0, 'appliesNow': false, 'waived': 'free_window', 'freeUntil': at(5)}),
          'Free cancellation until 4:05 PM');
      expect(line({'fee': 0, 'appliesNow': false, 'waived': true}), 'No cancellation fee will be charged.');
      expect(line({'fee': 0, 'appliesNow': false, 'waived': 'driver_late'}),
          'Your driver is late, so no cancellation fee will be charged.');
      expect(line({'fee': 0, 'appliesNow': false, 'waived': 'free_window', 'freeUntil': at(-1)}), isNull,
          reason: 'a free window already over promises nothing');
      expect(line({'fee': 50, 'appliesNow': true, 'chargedFrom': 'wallet', 'lateAt': at(12)}),
          'Free to cancel if your driver has not arrived by 4:12 PM.');
      expect(line({'fee': 50, 'appliesNow': true, 'lateAt': at(-2)}), isNull);
      expect(line({'fee': 50, 'appliesNow': true, 'waived': true}), isNull, reason: 'a fee taken now is never "free"');
      expect(line({'fee': 0, 'appliesNow': false}), isNull, reason: 'no fee set: nothing to say');
      expect(line({'error': 'Ride not found'}), isNull);

      L10n.debugSet('hi');
      expect(line({'fee': 0, 'appliesNow': false, 'waived': 'free_window', 'freeUntil': at(5)}),
          '4:05 PM तक मुफ़्त कैंसिलेशन');
      expect(line({'fee': 0, 'appliesNow': false, 'waived': true}), 'कोई कैंसिलेशन फ़ीस नहीं ली जाएगी।');
    });

    test('clock times as the app writes them', () {
      expect(clockTime(DateTime(2026, 1, 1, 0, 7)), '12:07 AM');
      expect(clockTime(DateTime(2026, 1, 1, 12, 30)), '12:30 PM');
      expect(clockTime(DateTime(2026, 1, 1, 21, 5)), '9:05 PM');
    });

    Future<void> openCancel(WidgetTester tester, Map<String, dynamic> fee) async {
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async => req.url.path.endsWith('/cancel-fee') ? _json(fee) : null);
      await base.act(() async {
        await tester.tap(find.text('Cancel Ride'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      });
    }

    testWidgets('a free window: "Free cancellation until …", and no fee line', (tester) async {
      final until = DateTime.now().add(const Duration(minutes: 3));
      await openCancel(tester, {
        'fee': 0, 'appliesNow': false, 'configured': 30, 'chargedFrom': 'none',
        'waived': 'free_window', 'freeUntil': _iso(until),
      });
      expect(find.byKey(const ValueKey('cancel-free-notice')), findsOneWidget);
      expect(find.text('Free cancellation until ${clockTime(until)}'), findsOneWidget);
      expect(find.byKey(const ValueKey('cancel-fee-notice')), findsNothing);
      await base.teardown(tester);
    });

    testWidgets('waived: true — "No cancellation fee will be charged."', (tester) async {
      await openCancel(tester, {'fee': 0, 'appliesNow': false, 'configured': 30, 'waived': true});
      expect(find.text('No cancellation fee will be charged.'), findsOneWidget);
      expect(find.byKey(const ValueKey('cancel-fee-notice')), findsNothing);
      await base.teardown(tester);
    });

    testWidgets('a fee now: the fee line, and when it stops applying (lateAt)', (tester) async {
      final late = DateTime.now().add(const Duration(minutes: 4));
      await openCancel(tester, {
        'fee': 30, 'appliesNow': true, 'configured': 30, 'chargedFrom': 'wallet', 'lateAt': _iso(late),
      });
      expect(find.text('₹30 cancellation fee will be taken from your Gora wallet'), findsOneWidget);
      expect(find.text('Free to cancel if your driver has not arrived by ${clockTime(late)}.'), findsOneWidget);
      await base.teardown(tester);
    });
  });

  // ── report-issue driver_unreachable ────────────────────────────────────────
  group("I can't reach my driver: the final answers", () {
    Future<void> report(WidgetTester tester, Map<String, dynamic> answer) async {
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async =>
              req.method == 'POST' && req.url.path.endsWith('/report-issue') ? _json(answer) : null);
      await base.act(() async {
        await tester.ensureVisible(find.byKey(const ValueKey('report-driver-issue')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('report-driver-issue')));
        await _settle(tester, 3);
        await tester.tap(find.byKey(const ValueKey('issue-send')));
        await _settle(tester, 4);
      });
    }

    testWidgets('on time, with lateAt: the time from which a free cancel is possible', (tester) async {
      final lateAt = DateTime.now().add(const Duration(minutes: 7));
      await report(tester, {
        'success': true, 'needsReview': true, 'cancelled': false, 'code': 'DRIVER_ON_THE_WAY',
        'message': 'Your driver is on the way.', 'etaMin': 6, 'lateAt': _iso(lateAt), 'status': 'accepted',
      });
      expect(find.byKey(const ValueKey('driver-still-coming')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('still-coming-note'))).data,
          'Your ride is not cancelled. If your driver has not come by ${clockTime(lateAt)}, you can cancel free of charge.');
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await base.teardown(tester);
    });

    testWidgets('a lateAt already past, or none: the general words', (tester) async {
      await report(tester, {
        'success': true, 'needsReview': true, 'cancelled': false, 'code': 'DRIVER_ON_THE_WAY',
        'message': 'Your driver is on the way.',
        'lateAt': _iso(DateTime.now().subtract(const Duration(minutes: 1))), 'status': 'accepted',
      });
      expect(tester.widget<Text>(find.byKey(const ValueKey('still-coming-note'))).data,
          'Your ride is not cancelled. If your driver still has not come after that, you can cancel free of charge.');
      await base.teardown(tester);
    });

    testWidgets('a late driver: cancelled with no fee, the ride screen closes', (tester) async {
      await report(tester, {
        'success': true, 'needsReview': true, 'cancelled': true, 'cancellationFee': 0, 'status': 'cancelled',
      });
      expect(find.byKey(const ValueKey('unreachable-cancelled')), findsOneWidget);
      expect(find.byType(ActiveRideScreen), findsNothing);
      await base.teardown(tester);
    });
  });

  // ── Split ──────────────────────────────────────────────────────────────────
  group('split: own number and repeats', () {
    test('compared on the last 10 digits, as the server does', () {
      expect(splitContactsProblem(['98765 43210'], ownPhone: '+919876543210'),
          "You can't split a ride with your own number.");
      expect(splitContactsProblem(['9876543210', '+91-98765-43210']), 'The same number is added more than once.');
      expect(splitContactsProblem(['9876543210', '9123456780'], ownPhone: '9000000001'), isNull);
      expect(splitContactsProblem(['9876543210'], ownPhone: null), isNull);
      L10n.debugSet('hi');
      expect(splitContactsProblem(['9000000001'], ownPhone: '9000000001'), 'आप अपने ही नंबर के साथ किराया नहीं बाँट सकते।');
    });

    testWidgets('the sheet says why and sends nothing until the list is right', (tester) async {
      final posts = <Map<String, dynamic>>[];
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async {
            if (!req.url.path.endsWith('/split')) return null;
            if (req.method == 'GET') return _json({'splitRequests': [], 'fare': 300});
            posts.add(jsonDecode(req.body) as Map<String, dynamic>);
            return _json({'success': true, 'share': 100});
          });
      Provider.of<UserProvider>(tester.element(find.byType(ActiveRideScreen)), listen: false)
          .setUser({'name': 'Asha', 'phone': '+91 90000 00001'});
      final phone = find.widgetWithText(TextField, 'Phone number');
      Future<void> send() => base.act(() async {
            await tester.tap(find.widgetWithText(ElevatedButton, 'Split fare'));
            await _settle(tester, 3);
          });

      await base.act(() async {
        await tester.ensureVisible(find.text('Split this fare with friends'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Split this fare with friends'));
        await _settle(tester, 3);
        await tester.enterText(phone, '9000000001');
        await tester.pump();
      });
      await send();
      expect(find.text("You can't split a ride with your own number."), findsOneWidget);
      expect(find.text('Split this fare'), findsOneWidget, reason: 'the sheet stays, with what was typed');
      expect(posts, isEmpty);

      await base.act(() async {
        await tester.enterText(phone, '9876543210');
        await tester.tap(find.text('Add another friend'));
        await tester.pump();
        await tester.enterText(phone.at(1), '+91 98765 43210');
        await tester.pump();
      });
      await send();
      expect(find.text('The same number is added more than once.'), findsOneWidget);
      expect(posts, isEmpty);

      await base.act(() async {
        await tester.enterText(phone.at(1), '9123456780');
        await tester.pump();
      });
      await send();
      expect(posts, hasLength(1));
      expect((posts.single['contacts'] as List).map((c) => c['phone']), ['9876543210', '9123456780']);
      await base.teardown(tester);
    });

    testWidgets('paying a share of your own ride (OWN_RIDE): the reason, in Hindi too', (tester) async {
      SharedPreferences.setMockInitialValues({'user_token': 't'});
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/rides/split-requests')) {
          return _json({'requests': [
            {'rideId': 'r5', 'share': 120, 'fromName': 'Asha', 'pickupAddress': 'MI Road', 'dropAddress': 'Airport'},
          ]});
        }
        if (p.endsWith('/rides/r5/split/pay')) {
          return _json({'error': 'You pay your part at the end of the ride', 'code': 'OWN_RIDE'}, 400);
        }
        return _json({});
      });
      for (final hindi in [false, true]) {
        L10n.debugSet(hindi ? 'hi' : 'en');
        await http.runWithClient(() async {
          await tester.pumpWidget(MultiProvider(
            providers: [
              ChangeNotifierProvider(create: (_) => UserProvider()),
              ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ],
            child: MaterialApp(theme: AppTheme.lightTheme, home: const SplitRequestsScreen()),
          ));
          await _settle(tester, 3);
          await tester.tap(find.byType(ElevatedButton).first);
          await _settle(tester, 3);
        }, () => api);
        expect(find.text(hindi ? 'अपना हिस्सा आप राइड के अंत में चुकाते हैं।' : 'You pay your part at the end of the ride'),
            findsOneWidget, reason: hindi ? 'Hindi' : 'English');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      }
    });
  });

  // ── Parcel weight ──────────────────────────────────────────────────────────
  group('parcel weight', () {
    test('a size over 500 kg is never offered', () {
      final sizes = parcelSizesFrom({'parcel': {'sizes': [
        {'key': 'small', 'label': 'Small', 'maxKg': 5},
        {'key': 'truck', 'label': 'Truck load', 'maxKg': 600},
        {'key': 'max', 'label': 'Heaviest', 'maxKg': 500},
      ]}});
      expect(sizes.map((s) => s.key), ['small', 'max']);
      expect(kMaxParcelKg, 500);
    });

    Future<void> openParcel(WidgetTester tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
        switch (call.method) {
          case 'isLocationServiceEnabled': return true;
          case 'checkPermission':
          case 'requestPermission': return 3;
          case 'getCurrentPosition':
          case 'getLastKnownPosition':
            return <String, dynamic>{
              'latitude': 22.3039, 'longitude': 70.8022, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
              'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
            };
        }
        return null;
      });
      tester.view.physicalSize = const Size(412, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/places/reverse')) return _json({'address': 'Sadar, Rajkot'});
        if (p.endsWith('/places/autocomplete')) {
          return _json({'predictions': [
            {'placeId': 'amd', 'description': 'Ahmedabad, Gujarat, India', 'mainText': 'Ahmedabad', 'secondaryText': 'Gujarat, India'},
          ]});
        }
        if (p.endsWith('/places/details')) return _json({'lat': 23.0225, 'lng': 72.5714, 'address': 'Ahmedabad, Gujarat, India'});
        if (p.endsWith('/fare/estimate')) {
          return _json({'error': 'Parcels can weigh at most 500 kg', 'code': 'WEIGHT_TOO_HIGH', 'maxKg': 500}, 400);
        }
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()..setUser({'name': 'Asha', 'phone': '9000000001'})),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(theme: AppTheme.lightTheme, home: const ParcelBookingScreen()),
        ));
        Future<void> wait(int ms) async {
          for (var i = 0; i < ms ~/ 100; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }
        await wait(1200);
        // The prices show once the drop is set.
        await tester.enterText(find.byType(TextField).at(1), 'Ahmedabad');
        await wait(800);
        await tester.tap(find.widgetWithText(ListTile, 'Ahmedabad'));
        await wait(1000);
      }, () => api);
    }

    Future<void> closeParcel(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      while (tester.takeException() != null) {}
    }

    testWidgets('a refused weight is said as such, not as a server fault', (tester) async {
      await openParcel(tester);
      expect(find.text('Parcels can weigh at most 500 kg'), findsOneWidget);
      expect(find.textContaining("Couldn't load"), findsNothing);
      await closeParcel(tester);
    });

    testWidgets('in Hindi', (tester) async {
      L10n.debugSet('hi');
      await openParcel(tester);
      expect(find.text('पार्सल का वज़न ज़्यादा से ज़्यादा 500 किलो हो सकता है।'), findsOneWidget);
      await closeParcel(tester);
    });
  });
}
