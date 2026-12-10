import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/emergency_actions_screen.dart';
import 'package:customer_app/screens/hire_driver_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/screens/rental_screen.dart';
import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/update_gate.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/book_again.dart';
import 'package:customer_app/widgets/ride_cancelled_dialog.dart';

import 'active_ride_screen_test.dart' as base;

// ─────────────────────────────────────────────────────────────────────────────
// The live ride screen, rider fixes:
//
//  1  A ride the driver / Gora support / the system cancels is explained
//     (who, why, no fee), with "Book again" — it used to close silently.
//  2  Closing the ride closes the ride screen only: never an SOS screen on
//     top (the ride screen goes from under it), and the dialog / bill /
//     rating wait until the rider leaves SOS.
//  3  Cancel Ride and Split fare with no connection: an error with Retry, not
//     a silent nothing.
//  6  No required-update screen over a live ride.
// 14  The split-fare and report sheets dispose their text controllers.
// 15  "I can't reach my driver": the server cancels free only for a late /
//     frozen driver; a driver on the way gets "Call driver" instead.
// 16  "Driver location may be outdated" when the last fix is over 60 s old.
//
// Every call goes to a MockClient.
// ─────────────────────────────────────────────────────────────────────────────

Map<String, dynamic> _assigned() =>
    base.rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way');

/// Lets the next 3 s poll land and whatever it opens animate in.
Future<void> _nextPoll(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 3100));
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _settle(WidgetTester tester, [int steps = 6]) async {
  await tester.pump();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _openSos(WidgetTester tester) => base.act(() async {
      await tester.tap(find.byTooltip('Emergency SOS'));
      await _settle(tester);
    });

Future<void> _leaveSos(WidgetTester tester) => base.act(() async {
      Navigator.of(tester.element(find.byType(EmergencyActionsScreen))).pop();
      await _settle(tester, 8);
    });

final _launched = <String>[];

/// [base.teardown], then long enough for the SOS screen's 8 s location
/// lookup to time out.
Future<void> _teardownSos(WidgetTester tester) async {
  await base.teardown(tester);
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

  setUp(() {
    SharedPreferences.setMockInitialValues({'token': 'test'});
    ApiService.serverClockOffset = null;
    _launched.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      if (call.method == 'launch') _launched.add('${(call.arguments as Map)['url']}');
      return true;
    });
  });

  // ── 1 ──────────────────────────────────────────────────────────────────────
  group('1 · cancelled by someone else', () {
    testWidgets('the driver cancels: who, why and no fee; OK closes the ride screen only', (tester) async {
      final ride = _assigned();
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await base.act(() async {
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'driver'
          ..['cancellationReason'] = 'Vehicle issue'
          ..['cancellationFee'] = 0;
        await _nextPoll(tester);
      });
      expect(find.text('Your driver cancelled the ride'), findsOneWidget);
      expect(find.text('Reason: Vehicle issue'), findsOneWidget);
      expect(find.text('No cancellation fee was charged.'), findsOneWidget);
      expect(find.byKey(const ValueKey('ride-cancelled-book-again')), findsOneWidget);
      // Still there under the dialog: nothing closed before the rider read it.
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsOneWidget);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-ok')));
        await _settle(tester);
      });
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
      await base.teardown(tester);
    });

    testWidgets('Gora support cancels: "Book again" opens the same trip, ready to book', (tester) async {
      final ride = _assigned();
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await base.act(() async {
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'admin'
          ..['cancellationReason'] = 'Driver reported a breakdown';
        await _nextPoll(tester);
      });
      expect(find.text('Ride cancelled by Gora support'), findsOneWidget);
      expect(find.text('Reason: Driver reported a breakdown'), findsOneWidget);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-book-again')));
        await _settle(tester, 10);
      });
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
      final taxi = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect(taxi.fromLocation, ride['pickupAddress']);
      expect((taxi.initialPickupLat, taxi.initialPickupLng), (23.0225, 72.5714));
      expect(taxi.toLocation, ride['dropAddress']);
      expect((taxi.initialDropLat, taxi.initialDropLng), (23.0732, 72.6208));
      expect(taxi.preselectedVehicle, 'Cab Premium SUV 7 Seater');
      // Back from booking lands on home, not on the cancelled ride.
      await base.act(() async {
        Navigator.of(tester.element(find.byType(TaxiBookingScreen))).pop();
        await _settle(tester, 6);
      });
      expect(find.text('HOME'), findsOneWidget);
      await base.teardown(tester);
    });

    testWidgets("the rider's own cancel (from another phone) still closes without a dialog", (tester) async {
      final ride = _assigned();
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await base.act(() async {
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'rider';
        await _nextPoll(tester);
      });
      expect(find.byKey(const ValueKey('ride-cancelled-dialog')), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
      await base.teardown(tester);
    });

    test('who cancelled, and reasons in words (codes never shown raw)', () {
      Map<String, dynamic> c(String by, [String reason = '']) =>
          {'status': 'cancelled', 'cancelledBy': by, 'cancellationReason': reason};
      expect(cancelledByOther(c('rider')), isNull);
      expect(cancelledByOther(c('')), isNull);
      expect(cancelledByOther({'status': 'accepted', 'cancelledBy': 'driver'}), isNull);
      expect(cancelledByOther(c('driver')), 'driver');
      expect(cancelledByOther(c('admin')), 'admin');
      expect(rideCancelledReason(c('system', 'some_new_code')), isNull);
      expect(rideCancelledReason(c('driver', 'Other')), isNull);
      expect(rideCancelledReason(c('system', 'driver_unreachable')), 'You told us you could not reach your driver.');
      expect(rideCancelledReason(c('driver', 'Heavy traffic')), 'Heavy traffic');
    });

    test('"Book again" picks the ride\'s own service, with its pickup and drop', () {
      final base0 = {
        'pickupAddress': 'Navrangpura', 'pickupLat': 23.03, 'pickupLng': 72.56,
        'dropAddress': 'Mount Abu', 'dropLat': 24.59, 'dropLng': 72.70,
      };
      final out = bookAgainScreenFor({...base0, 'service': 'outstation'}) as OutstationScreen;
      expect((out.initialPickupAddress, out.initialPickupLat, out.initialTo, out.initialToLat),
          ('Navrangpura', 23.03, 'Mount Abu', 24.59));
      // A rental booked without a destination stores the pickup as its drop.
      final rental = bookAgainScreenFor({...base0, 'service': 'rental', 'dropLat': 23.03, 'dropLng': 72.56})
          as RentalScreen;
      expect((rental.initialPickupAddress, rental.initialPickupLat, rental.initialPickupLng),
          ('Navrangpura', 23.03, 72.56));
      expect(bookAgainScreenFor({...base0, 'service': 'hire_driver'}), isA<HireDriverScreen>());
      final parcel = bookAgainScreenFor({...base0, 'service': 'delivery'}) as ParcelBookingScreen;
      expect(parcel.initialPickupLat, 23.03);
      // No pickup point at all: the taxi screen reads GPS as usual.
      final taxi = bookAgainScreenFor({'service': 'taxi', 'vehicleType': 'Auto'}) as TaxiBookingScreen;
      expect((taxi.fromLocation, taxi.initialPickupLat, taxi.toLocation, taxi.preselectedVehicle),
          ('Current Location', null, null, 'Auto'));
    });
  });

  // ── 2 ──────────────────────────────────────────────────────────────────────
  group('2 · the SOS screen is never closed by the ride', () {
    testWidgets('a cancel while SOS is open removes the ride screen from under it', (tester) async {
      final ride = _assigned();
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await _openSos(tester);
      expect(find.byType(EmergencyActionsScreen), findsOneWidget);
      await base.act(() async {
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'rider';
        await _nextPoll(tester);
      });
      expect(find.byType(EmergencyActionsScreen), findsOneWidget, reason: 'SOS must stay open');
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
      await _leaveSos(tester);
      expect(find.text('HOME'), findsOneWidget);
      await _teardownSos(tester);
    });

    testWidgets('a driver cancel while SOS is open is explained once the rider leaves SOS', (tester) async {
      final ride = _assigned();
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await _openSos(tester);
      await base.act(() async {
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'driver';
        await _nextPoll(tester);
      });
      expect(find.byType(EmergencyActionsScreen), findsOneWidget);
      expect(find.text('Your driver cancelled the ride'), findsNothing, reason: 'nothing covers SOS');
      await _leaveSos(tester);
      expect(find.text('Your driver cancelled the ride'), findsOneWidget);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-ok')));
        await _settle(tester);
      });
      expect(find.text('HOME'), findsOneWidget);
      await _teardownSos(tester);
    });

    testWidgets('a trip that ends while SOS is open: the rating waits, SOS is not replaced', (tester) async {
      final ride = base.rideJson(status: 'ongoing', uiPhase: 'ongoing', uiPhaseLabel: 'On trip');
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await _openSos(tester);
      await base.act(() async {
        ride['status'] = 'completed';
        ride['uiPhase'] = 'completed';
        await _nextPoll(tester);
      });
      expect(find.byType(EmergencyActionsScreen), findsOneWidget);
      expect(find.byType(RatingScreen, skipOffstage: false), findsNothing);
      await _leaveSos(tester);
      expect(find.byType(RatingScreen), findsOneWidget);
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
      await _teardownSos(tester);
    });

    testWidgets('a driver cancel while the chat is open: the chat closes with the ride, home stays', (tester) async {
      final ride = _assigned();
      await base.pumpRide(tester, ride, base.kCommon, pushed: true);
      await base.act(() async {
        await tester.ensureVisible(find.byTooltip('Message driver'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byTooltip('Message driver'));
        await _settle(tester);
      });
      expect(find.byType(RideChatScreen), findsOneWidget);
      await base.act(() async {
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'driver';
        await _nextPoll(tester);
      });
      expect(find.text('Your driver cancelled the ride'), findsOneWidget);
      expect(find.byType(RideChatScreen, skipOffstage: false), findsNothing);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-ok')));
        await _settle(tester);
      });
      expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
      await base.teardown(tester);
    });
  });

  // ── 3 ──────────────────────────────────────────────────────────────────────
  group('3 · no connection', () {
    testWidgets('Cancel Ride offline: says so with Retry, which reads the fee again', (tester) async {
      var feeReads = 0;
      var cancels = 0;
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async {
            if (req.url.path.endsWith('/cancel-fee')) feeReads++;
            if (req.method == 'POST' && req.url.path.endsWith('/cancel')) {
              cancels++;
              throw http.ClientException('offline');
            }
            return null;
          });
      await base.act(() async {
        await tester.tap(find.text('Cancel Ride'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Plan changed'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.text('Confirm Cancellation'));
        await _settle(tester, 3);
      });
      expect(cancels, 1);
      expect(find.byKey(const ValueKey('cancel-offline')), findsOneWidget);
      expect(find.text('Could not reach Gora to cancel. Check your connection and try again.'), findsOneWidget);
      expect(find.byType(ActiveRideScreen), findsOneWidget, reason: 'nothing closes on no answer');
      expect(feeReads, 1);
      await base.act(() async {
        await tester.tap(find.text('Retry'));
        await _settle(tester, 3);
      });
      expect(feeReads, 2, reason: 'the fee is read again, never confirmed stale');
      expect(find.text('Confirm Cancellation'), findsOneWidget);
      await base.teardown(tester);
    });

    Future<void> openSplit(WidgetTester tester) => base.act(() async {
          await tester.ensureVisible(find.text('Split this fare with friends'));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.text('Split this fare with friends'));
          await _settle(tester, 3);
        });

    testWidgets('Split fare offline: an error with Retry; Retry opens the sheet', (tester) async {
      var reads = 0;
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async {
            if (req.method == 'GET' && req.url.path.endsWith('/split')) {
              if (++reads == 1) throw http.ClientException('offline');
              return http.Response(jsonEncode({'splitRequests': [], 'fare': 300}), 200);
            }
            return null;
          });
      await openSplit(tester);
      expect(find.byKey(const ValueKey('split-offline')), findsOneWidget);
      expect(find.text('Split this fare'), findsNothing);
      await base.act(() async {
        await tester.tap(find.text('Retry'));
        await _settle(tester, 3);
      });
      expect(reads, 2);
      expect(find.text('Split this fare'), findsOneWidget);
      await base.teardown(tester);
    });

    testWidgets('sending the split offline: Retry sends the same people again', (tester) async {
      final posts = <String>[];
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async {
            if (!req.url.path.endsWith('/split')) return null;
            if (req.method == 'GET') return http.Response(jsonEncode({'splitRequests': [], 'fare': 300}), 200);
            posts.add(req.body);
            if (posts.length == 1) throw http.ClientException('offline');
            return http.Response(jsonEncode({'success': true, 'share': 150}), 200);
          });
      await openSplit(tester);
      await base.act(() async {
        await tester.enterText(find.widgetWithText(TextField, 'Phone number'), '9876543210');
        await tester.pump();
        await tester.tap(find.widgetWithText(ElevatedButton, 'Split fare'));
        await _settle(tester, 3);
      });
      expect(find.byKey(const ValueKey('split-send-offline')), findsOneWidget);
      await base.act(() async {
        await tester.tap(find.text('Retry'));
        await _settle(tester, 3);
      });
      expect(posts, hasLength(2));
      expect(posts[1], posts[0]);
      expect(jsonDecode(posts[1])['contacts'], [{'name': 'Friend', 'phone': '9876543210'}]);
      expect(find.text('Split! Each pays ₹150 from their Gora wallet.'), findsOneWidget);
      await base.teardown(tester);
    });
  });

  // ── 14 ─────────────────────────────────────────────────────────────────────
  group('14 · sheet text controllers are disposed', () {
    late Set<Object> created, disposed;
    void track(ObjectEvent e) {
      if (e.object is! TextEditingController) return;
      if (e is ObjectCreated) created.add(e.object);
      if (e is ObjectDisposed) disposed.add(e.object);
    }

    setUp(() {
      created = {};
      disposed = {};
    });

    testWidgets('split-fare sheet: every name / phone controller, removed rows too', (tester) async {
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async => req.method == 'GET' && req.url.path.endsWith('/split')
              ? http.Response(jsonEncode({'splitRequests': [], 'fare': 300}), 200)
              : null);
      FlutterMemoryAllocations.instance.addListener(track);
      addTearDown(() => FlutterMemoryAllocations.instance.removeListener(track));
      await base.act(() async {
        await tester.ensureVisible(find.text('Split this fare with friends'));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Split this fare with friends'));
        await _settle(tester, 3);
        await tester.tap(find.text('Add another friend'));
        await tester.pump();
        await tester.tap(find.byIcon(Icons.close_rounded).first);
        await tester.pump();
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await _settle(tester, 4);
      });
      expect(find.text('Split this fare'), findsNothing);
      expect(created, hasLength(greaterThanOrEqualTo(4)));
      expect(created.difference(disposed), isEmpty);
      await base.teardown(tester);
    });

    testWidgets('report-issue sheet: the note controller', (tester) async {
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true);
      FlutterMemoryAllocations.instance.addListener(track);
      addTearDown(() => FlutterMemoryAllocations.instance.removeListener(track));
      await base.act(() async {
        await tester.ensureVisible(find.byKey(const ValueKey('report-driver-issue')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('report-driver-issue')));
        await _settle(tester, 3);
      });
      expect(find.text('Problem with your driver?'), findsOneWidget);
      await base.act(() async {
        Navigator.of(tester.element(find.text('Problem with your driver?'))).pop();
        await _settle(tester, 4);
      });
      expect(find.text('Problem with your driver?'), findsNothing);
      expect(created, isNotEmpty);
      expect(created.difference(disposed), isEmpty);
      await base.teardown(tester);
    });
  });

  // ── 15 ─────────────────────────────────────────────────────────────────────
  group("15 · I can't reach my driver", () {
    Future<void> report(WidgetTester tester) => base.act(() async {
          await tester.ensureVisible(find.byKey(const ValueKey('report-driver-issue')));
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byKey(const ValueKey('report-driver-issue')));
          await _settle(tester, 3);
          await tester.tap(find.byKey(const ValueKey('issue-send')));
          await _settle(tester, 4);
        });

    testWidgets('the option no longer promises a cancel; a driver on the way gets "Call driver"', (tester) async {
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async => req.method == 'POST' && req.url.path.endsWith('/report-issue')
              ? http.Response(jsonEncode({'success': true, 'needsReview': true, 'cancelled': false,
                  'code': 'DRIVER_ON_THE_WAY', 'message': 'Your driver is on the way.', 'etaMin': 6}), 200)
              : null);
      await base.act(() async {
        await tester.ensureVisible(find.byKey(const ValueKey('report-driver-issue')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('report-driver-issue')));
        await _settle(tester, 3);
      });
      expect(find.text('Driver late or not moving? We cancel for free.'), findsOneWidget);
      expect(find.text('Your ride is cancelled with no cancellation fee.'), findsNothing);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('issue-send')));
        await _settle(tester, 4);
      });
      expect(find.byKey(const ValueKey('driver-still-coming')), findsOneWidget);
      expect(find.text('Your driver is on the way'), findsOneWidget);
      expect(find.textContaining('about 6 min'), findsOneWidget);
      expect(find.textContaining('Your ride is not cancelled'), findsOneWidget);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('still-coming-call')));
        await _settle(tester, 2);
      });
      expect(_launched, ['tel:+919876543210']);
      expect(find.byType(ActiveRideScreen), findsOneWidget, reason: 'the ride goes on');
      await base.teardown(tester);
    });

    testWidgets('a driver already at the pickup: said so, the ride stays', (tester) async {
      await base.pumpRide(tester, _assigned(), base.kCommon, pushed: true, scrollSheet: true,
          override: (req) async => req.method == 'POST' && req.url.path.endsWith('/report-issue')
              ? http.Response(jsonEncode({'success': true, 'needsReview': true, 'cancelled': false,
                  'code': 'DRIVER_AT_PICKUP', 'message': 'Your driver is at the pickup.'}), 200)
              : null);
      await report(tester);
      expect(find.text('Your driver is at the pickup'), findsOneWidget);
      await base.act(() async {
        await tester.tap(find.byKey(const ValueKey('still-coming-ok')));
        await _settle(tester, 2);
      });
      expect(find.byKey(const ValueKey('driver-still-coming')), findsNothing);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      expect(_launched, isEmpty);
      await base.teardown(tester);
    });
  });

  // ── 16 ─────────────────────────────────────────────────────────────────────
  group('16 · an old driver position is flagged', () {
    Future<void> pumpWithFix(WidgetTester tester, DateTime fixAt, {DateTime? serverNow}) =>
        base.pumpRide(tester, _assigned(), base.kCommon, pushed: true,
            settle: const Duration(milliseconds: 6400),
            override: (req) async => req.url.path.endsWith('/driver-location')
                ? http.Response(jsonEncode({'status': 'accepted', 'driver': {
                    'lat': 23.04, 'lng': 72.59, 'heading': 45,
                    'updatedAt': fixAt.toUtc().toIso8601String()}}), 200,
                    headers: {if (serverNow != null) 'date': HttpDate.format(serverNow)})
                : null);

    testWidgets('over a minute old: "Driver location may be outdated"', (tester) async {
      await pumpWithFix(tester, DateTime.now().subtract(const Duration(minutes: 2)));
      expect(find.byKey(const ValueKey('driver-location-stale')), findsOneWidget);
      expect(find.text('Driver location may be outdated'), findsOneWidget);
      await base.teardown(tester);
    });

    testWidgets('a fresh fix: no note', (tester) async {
      await pumpWithFix(tester, DateTime.now().subtract(const Duration(seconds: 8)));
      expect(find.byKey(const ValueKey('driver-location-stale')), findsNothing);
      await base.teardown(tester);
    });

    testWidgets("judged by the server's clock, not a phone clock that runs fast", (tester) async {
      // The phone is 5 minutes ahead of the server; the fix is 10 s old.
      final server = DateTime.now().subtract(const Duration(minutes: 5));
      await pumpWithFix(tester, server.subtract(const Duration(seconds: 10)), serverNow: server);
      expect(find.byKey(const ValueKey('driver-location-stale')), findsNothing);
      await base.teardown(tester);
    });
  });

  // ── 6 ──────────────────────────────────────────────────────────────────────
  group('6 · required update and a live ride', () {
    testWidgets('no blocking update over the ride screen; it shows once the ride screen closes', (tester) async {
      final ride = _assigned();
      final api = base.mockApi(ride);
      await http.runWithClient(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            builder: (context, child) => UpdateOverlay(child: child!),
            home: const _Home(),
          ),
        ));
        await _settle(tester, 6);
        expect(find.byType(ActiveRideScreen), findsOneWidget);
        UpdateGate.apply(const AppVersionPolicy(minVersion: '99.0.0'));
        await _settle(tester, 2);
        expect(UpdateGate.state.value.level, UpdateLevel.required);
        expect(find.byKey(const ValueKey('update-required')), findsNothing,
            reason: 'never over a live ride');
        ride
          ..['status'] = 'cancelled'
          ..['cancelledBy'] = 'rider';
        await _nextPoll(tester);
        await _settle(tester, 4);
        expect(find.byType(ActiveRideScreen, skipOffstage: false), findsNothing);
        expect(find.byKey(const ValueKey('update-required')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      }, () => api);
    });
  });
}

class _Home extends StatefulWidget {
  const _Home();
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => Navigator.push(
        context, MaterialPageRoute(builder: (_) => const ActiveRideScreen(rideId: 'upd-1'))));
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Center(child: Text('HOME')));
}
