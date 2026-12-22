import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/ride/bloc/ride_bloc.dart';
import 'package:gora_driver/features/ride/logic/accept_outcome.dart';
import 'package:gora_driver/features/ride/logic/job_settlement.dart';
import 'package:gora_driver/features/ride/logic/ride_actions.dart';
import 'package:gora_driver/features/ride/pages/collect_fare_page.dart';
import 'package:gora_driver/features/ride/pages/delivery_progress_page.dart';
import 'package:gora_driver/features/ride/pages/hire_progress_page.dart';
import 'package:gora_driver/features/ride/pages/on_ride_page.dart';
import 'package:gora_driver/features/ride/pages/rental_progress_page.dart';
import 'package:gora_driver/features/ride/pages/ride_chat_page.dart';
import 'package:gora_driver/features/ride/widgets/chat_location.dart';
import 'package:gora_driver/features/ride/widgets/nav_map.dart';
import 'package:gora_driver/features/ride/widgets/swipe_to_confirm.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/location_ping.dart';
import 'package:gora_driver/utils/server_text.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Driver fixes (Dec 2026), the trip screens: a ride cancelled under the driver
// is noticed within 5 s; the rider switching cash / online is seen; "reached"
// at a stop says where the phone is; the rental waiting toggle cannot race;
// the server's English error lines read in the driver's language; the chat's
// map picture is not rebuilt for a metre of jitter; the position goes every
// 5 s on a trip; a parcel is billed by the server, never added up here.
// Every screen runs for real against a mocked API.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

// The phone's GPS, per test.
var gpsOn = false;
int? permission; // geolocator's index (3 = always); null: the plugin cannot say
LatLng here = const LatLng(23.0225, 72.5714);

Map<String, Object?> _pos(LatLng p) => {
      'latitude': p.latitude,
      'longitude': p.longitude,
      'timestamp': DateTime.now().millisecondsSinceEpoch.toDouble(),
      'accuracy': 5.0,
      'altitude': 0.0,
      'heading': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
    };

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The trip screen's status read (GET /rides/:id?lite=1).
bool _lite(http.Request r) =>
    r.method == 'GET' && r.url.path.endsWith('/rides/ride-1') && r.url.queryParameters['lite'] == '1';
int _lites(List<shell.ApiCall> log) => log
    .where((c) => c.method == 'GET' && c.url.path.endsWith('/rides/ride-1') && c.url.queryParameters['lite'] == '1')
    .length;

Finder _swipe(String label) => find.byWidgetPredicate((w) => w is SwipeToConfirm && w.label == label);

const _stops = [
  {'address': 'Gate 2, Ahmedabad Management Association, Vastrapur', 'lat': 23.035, 'lng': 72.529},
  {'address': 'Iscon Mega Mall parking', 'lat': 23.024, 'lng': 72.507},
];

/// Calls that escaped the test's mocked client (they would have gone to the
/// real server through the shared keep-alive client).
final escaped = <Uri>[];

void main() {
  setUp(() {
    escaped.clear();
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = () => MockClient((r) async {
          escaped.add(r.url);
          return http.Response('{"error":"no network in tests"}', 503);
        });
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    L10n.debugSet('en');
    gpsOn = false;
    permission = null;
    here = const LatLng(23.0225, 72.5714);
    resetLocationThrottle();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (c) async {
        switch (c.method) {
          case 'isLocationServiceEnabled':
            return gpsOn;
          case 'checkPermission':
          case 'requestPermission':
            return permission;
          case 'getCurrentPosition':
            return gpsOn ? _pos(here) : null;
        }
        return null;
      },
    );
  });
  tearDown(() {
    L10n.debugSet('en');
    expect(escaped, isEmpty, reason: 'every call goes to the mocked API');
    DriverApiService.closeSharedClient();
  });

  // ── 1. A ride cancelled under the driver ─────────────────────────────────
  group('1 the trip screen notices a cancelled ride within 5 s', () {
    Future<List<shell.ApiCall>> open(WidgetTester tester, Map<String, dynamic> Function() doc,
        {RideRequestModel? ride}) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: ride ?? shell.ride(status: 'accepted'), log: log,
          override: (req) async => _lite(req) ? _json(doc()) : null);
      return log;
    }

    testWidgets('rider cancels: who cancelled, the fee credited, then home', (tester) async {
      var doc = <String, dynamic>{'_id': 'ride-1', 'status': 'accepted', 'paymentMode': 'cash'};
      final log = await open(tester, () => doc);
      await shell.act(() => _pumpFor(tester, 5200));
      expect(_lites(log), 1, reason: 'one status read 5 s in');
      expect(find.byKey(const ValueKey('ride-cancelled-dialog')), findsNothing, reason: 'still on: no notice');

      doc = {'_id': 'ride-1', 'status': 'cancelled', 'cancelledBy': 'rider', 'cancellationDriverCredit': 45};
      await shell.act(() => _pumpFor(tester, 5200));
      expect(find.byKey(const ValueKey('ride-cancelled-dialog')), findsOneWidget);
      expect(find.text('Rider cancelled this ride'), findsOneWidget);
      expect(find.text('A cancellation fee of ₹45 has been added to your wallet.'), findsOneWidget);

      final reads = _lites(log);
      await shell.act(() => _pumpFor(tester, 11000));
      expect(_lites(log), reads, reason: 'no more reads once it is known cancelled');

      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-ok')));
        await _pumpFor(tester, 600);
      });
      expect(find.byType(OnRidePage), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('support cancels, no fee: said so, and "take your next ride"', (tester) async {
      await open(tester, () => {'_id': 'ride-1', 'status': 'cancelled', 'cancelledBy': 'admin'});
      await shell.act(() => _pumpFor(tester, 5200));
      expect(find.text('Ride cancelled by Gora support'), findsOneWidget);
      expect(find.text('You can take your next ride now.'), findsOneWidget);
      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-ok')));
        await _pumpFor(tester, 600);
      });
      expect(find.text('HOME'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets("the driver's own cancel: no notice from here (that screen closes itself)", (tester) async {
      await open(tester, () => {'_id': 'ride-1', 'status': 'cancelled', 'cancelledBy': 'driver'});
      await shell.act(() => _pumpFor(tester, 5200));
      expect(find.byKey(const ValueKey('ride-cancelled-dialog')), findsNothing);
      await shell.teardown(tester);
    });

    testWidgets('minimised: nothing is read; back in front: read at once', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      var doc = <String, dynamic>{'_id': 'ride-1', 'status': 'accepted'};
      final log = await open(tester, () => doc);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await shell.act(() => _pumpFor(tester, 16000));
      expect(_lites(log), 0, reason: 'minimised: no status reads');
      doc = {'_id': 'ride-1', 'status': 'cancelled', 'cancelledBy': 'rider'};
      await shell.act(() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 300);
      });
      expect(_lites(log), 1, reason: 'read as soon as it is back in front');
      expect(find.text('Rider cancelled this ride'), findsOneWidget);
      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-cancelled-ok')));
        await _pumpFor(tester, 600);
      });
      await shell.teardown(tester);
    });

    testWidgets('the rider switches cash → online: said so, and the end swipe follows', (tester) async {
      var doc = <String, dynamic>{'_id': 'ride-1', 'status': 'ongoing', 'paymentMode': 'cash'};
      await open(tester, () => doc, ride: shell.ride(status: 'ongoing', paymentMode: 'cash'));
      expect(_swipe(cashEndLabel), findsOneWidget);
      doc = {'_id': 'ride-1', 'status': 'ongoing', 'paymentMode': 'online'};
      await shell.act(() => _pumpFor(tester, 5200));
      expect(find.byKey(const ValueKey('payment-mode-changed')), findsOneWidget);
      expect(find.text('Payment changed: Paid online'), findsOneWidget);
      expect(_swipe(cashEndLabel), findsNothing);
      expect(_swipe('Swipe to request payment'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('hire: a switch to online is shown on the hire screen too', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester,
          page: HireProgressPage(ride: shell.ride(service: 'hire_driver', status: 'ongoing', paymentMode: 'cash',
              progress: const RideProgress(hireElapsedSec: 60))),
          log: log,
          override: (req) async => _lite(req) ? _json({'_id': 'ride-1', 'status': 'ongoing', 'paymentMode': 'online'}) : null);
      await shell.act(() => _pumpFor(tester, 5200));
      expect(find.text('Payment changed: Paid online'), findsOneWidget);
      await shell.teardown(tester);
    });

    Future<List<RideState>> bloc(RideEvent event, http.Response Function(http.Request) server) =>
        http.runWithClient(() async {
          final b = RideBloc()..currentRide = shell.ride();
          final states = <RideState>[];
          final sub = b.stream.listen(states.add);
          b.add(event);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await sub.cancel();
          await b.close();
          return states;
        }, () => MockClient((r) async => server(r)));

    test("arrived refused 409 \"from status 'cancelled'\": the ride is cancelled, not a failed swipe", () async {
      final states = await bloc(ArrivedEvent(),
          (_) => _json({'error': "Cannot mark arrived from status 'cancelled'"}, 409));
      expect(states.whereType<ArriveFailedState>(), isEmpty);
      expect(states.whereType<RideCancelledState>().single.message, 'This ride was cancelled.');
    });

    test('start refused 400 "(status: cancelled)": cancelled, not a wrong OTP', () async {
      final states = await bloc(StartRideEvent('4821'),
          (_) => _json({'error': 'Ride cannot be started (status: cancelled)'}, 400));
      expect(states.whereType<OtpErrorState>(), isEmpty);
      expect(states.whereType<RideCancelledState>(), hasLength(1));
      final byRider = await bloc(StartRideEvent('4821'),
          (_) => _json({'error': 'Ride was cancelled', 'code': 'RIDE_CANCELLED', 'cancelledBy': 'rider'}, 409));
      expect(byRider.whereType<RideCancelledState>().single.message, rideCancelledText);
    });

    testWidgets('on screen: the OTP start answered "cancelled" closes the trip with the reason', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(status: 'arrived'),
          override: (req) async => req.url.path.endsWith('/start')
              ? _json({'error': 'Ride cannot be started (status: cancelled)'}, 400) : null);
      await shell.act(() async {
        await tester.tap(find.text('Enter OTP to start ride'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.enterText(find.byType(TextField), '4821');
        await tester.tap(find.text('Start'));
        await _pumpFor(tester, 1000);
      });
      expect(find.text('This ride was cancelled.'), findsOneWidget);
      expect(find.byType(OnRidePage), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ── 9. "Reached" at a stop says where the phone is ───────────────────────
  group('9 a stop is marked reached with the location', () {
    Future<List<shell.ApiCall>> open(WidgetTester tester, {Future<http.Response?> Function(http.Request)? server}) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing', stops: _stops), log: log,
          override: server ?? (req) async => req.url.path.endsWith('/stop')
              ? _json({'success': true, 'currentStopIndex': 0, 'isWaitingAtStop': true}) : null);
      return log;
    }

    testWidgets("the map's last fix goes with it, like arrived", (tester) async {
      final log = await open(tester);
      tester.widget<NavMapPanel>(find.byType(NavMapPanel)).onPosition!(const LatLng(23.0351, 72.5291));
      await shell.act(() => shell.swipe(tester, 'Swipe at stop 1'));
      expect(shell.posts(log, '/stop').single.body,
          {'action': 'reached', 'index': 0, 'lat': 23.0351, 'lng': 72.5291});
      expect(find.text('WAITING AT STOP 1'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('no map fix yet: a quick fix from the phone (never a prompt)', (tester) async {
      permission = 3;
      here = const LatLng(23.0349, 72.5288);
      final log = await open(tester);
      // The map found no fix when it opened (GPS was off then); the phone
      // has one now. It is read at the swipe.
      gpsOn = true;
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe at stop 1');
        await _pumpFor(tester, 300);
      });
      expect(shell.posts(log, '/stop').single.body,
          {'action': 'reached', 'index': 0, 'lat': 23.0349, 'lng': 72.5288});
      await shell.teardown(tester);
    });

    testWidgets('no location at all: still recorded, and the driver is told no waiting is billed', (tester) async {
      final log = await open(tester, server: (req) async => req.url.path.endsWith('/stop')
          ? _json({'success': true, 'currentStopIndex': 0, 'isWaitingAtStop': true, 'waitingBilled': false})
          : null);
      await shell.act(() => shell.swipe(tester, 'Swipe at stop 1'));
      expect(shell.posts(log, '/stop').single.body, {'action': 'reached', 'index': 0});
      expect(find.text('WAITING AT STOP 1'), findsOneWidget);
      expect(find.text('Stop marked. Your location could not be confirmed, so waiting at this stop will not be charged.'),
          findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('with the location (waitingBilled true, or a server that does not say): no such note', (tester) async {
      for (final billed in [true, null]) {
        final log = await open(tester, server: (req) async => req.url.path.endsWith('/stop')
            ? _json({'success': true, 'currentStopIndex': 0, 'isWaitingAtStop': true, if (billed != null) 'waitingBilled': billed})
            : null);
        tester.widget<NavMapPanel>(find.byType(NavMapPanel)).onPosition!(const LatLng(23.0351, 72.5291));
        await shell.act(() => shell.swipe(tester, 'Swipe at stop 1'));
        expect(shell.posts(log, '/stop'), hasLength(1));
        expect(find.byKey(const ValueKey('stop-waiting-not-billed')), findsNothing, reason: '$billed');
        await shell.teardown(tester);
      }
    });

    testWidgets('TOO_FAR_FROM_STOP: how far, and the stop is not marked', (tester) async {
      await open(tester, server: (req) async => req.url.path.endsWith('/stop')
          ? _json({'error': 'Too far from the stop', 'code': 'TOO_FAR_FROM_STOP', 'distanceM': 423}, 400) : null);
      tester.widget<NavMapPanel>(find.byType(NavMapPanel)).onPosition!(const LatLng(23.039, 72.529));
      await shell.act(() => shell.swipe(tester, 'Swipe at stop 1'));
      expect(find.text('Could not update the stop: You are 420 m from this stop. Reach within 250 m to mark it reached.'),
          findsOneWidget);
      expect(find.text('TO STOP 1'), findsOneWidget);
      await shell.teardown(tester);
    });

    test('in Hindi too', () {
      L10n.debugSet('hi');
      expect(rideActionError({'code': 'TOO_FAR_FROM_STOP', 'distanceM': 1500}),
          'आप इस स्टॉप से 1.5 किमी दूर हैं। पहुँचा हुआ मार्क करने के लिए 250 मीटर के अंदर आएँ।');
    });
  });

  test("9 TOO_FAR_FROM_STOP says the server's own limit (maxM) when it sends one", () {
    expect(rideActionError({'code': 'TOO_FAR_FROM_STOP', 'distanceM': 420, 'maxM': 300}),
        'You are 420 m from this stop. Reach within 300 m to mark it reached.');
    expect(rideActionError({'code': 'TOO_FAR_FROM_STOP', 'distanceM': 420}),
        'You are 420 m from this stop. Reach within 250 m to mark it reached.');
  });

  // ── 10. A booking that overlaps another ──────────────────────────────────
  test('10 OVERLAPPING_BOOKING with overlapDueAt: when the other booking is, in the driver\'s language', () {
    final now = DateTime.now();
    final due = DateTime(now.year, now.month, now.day, 21, 30).add(const Duration(days: 1));
    final r = {
      'error': 'This trip overlaps your rental booking at 11 Dec, 9:30 pm. You cannot take both.',
      'code': 'OVERLAPPING_BOOKING', 'overlapRideId': 'b9', 'overlapDueAt': due.toUtc().toIso8601String(), '_status': 409,
    };
    final o = acceptOutcome(r);
    expect(o.action, AcceptAction.dropCard);
    expect(o.message, 'This ride overlaps your booking at Tomorrow, 9:30 PM. You cannot take both.');
    L10n.debugSet('hi');
    expect(acceptOutcome(r).message, 'यह राइड कल, 9:30 PM की आपकी बुकिंग से टकराती है। आप दोनों नहीं ले सकते।');
  });

  test('LOCATION_STALE: the card stays (slide again once GPS has a fix), and why', () {
    final o = acceptOutcome({'error': 'Your location is not updating.', 'code': 'LOCATION_STALE', '_status': 403});
    expect(o.action, AcceptAction.keepCard);
    expect(o.code, locationStaleCode);
    expect(o.message,
        'Your location is not updating. Turn on location (GPS) and wait a moment for it to find you, then slide again.');
    L10n.debugSet('hi');
    expect(acceptOutcome({'code': 'LOCATION_STALE', '_status': 403}).message, contains('GPS'));
    expect(acceptOutcome({'code': 'LOCATION_STALE', '_status': 403}).message, isNot(contains('not updating')));
  });

  test('a revoked or blocked session on the trip and payout routes signs the driver out', () async {
    final calls = <String, Future<Map<String, dynamic>> Function()>{
      'arrived': () => DriverApiService.arrivedRide('ride-1'),
      'start': () => DriverApiService.startRide('ride-1', '1234'),
      'complete': () => DriverApiService.completeRide('ride-1'),
      'collect-cash': () => DriverApiService.collectCash('ride-1'),
      'bank': () => DriverApiService.addBank({'accountNumber': '1234567890', 'ifsc': 'SBIN0000001'}),
      'upi': () => DriverApiService.saveUpiId('driver@upi'),
      'upi-qr': () => DriverApiService.saveUpiQr('https://example.test/qr.png'),
      'withdraw': () => DriverApiService.requestWithdrawal({'amount': 500}),
    };
    final replies = {
      401: ({'error': 'Your session has ended. Please sign in again.', 'code': 'SESSION_REVOKED'}, sessionRevokedText),
      403: ({'error': 'Your account is blocked. Please contact support.', 'code': 'ACCOUNT_BLOCKED'}, accountBlockedText),
    };
    try {
      for (final e in calls.entries) {
        for (final status in replies.keys) {
          final (body, reason) = replies[status]!;
          var signedOut = 0;
          DriverApiService.resetUnauthorized();
          DriverApiService.onUnauthorized = () { signedOut++; };
          await http.runWithClient(e.value, () => MockClient((_) async => _json(body, status)));
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(signedOut, 1, reason: '${e.key} $status');
          expect(DriverApiService.signOutReason, reason, reason: '${e.key} $status');
        }
      }
    } finally {
      DriverApiService.onUnauthorized = null;
      DriverApiService.resetUnauthorized();
    }
  });

  test('10 OVERLAPPING_BOOKING: a clear line, and the card goes', () {
    final o = acceptOutcome({'error': 'Overlaps booking 6720', 'code': 'OVERLAPPING_BOOKING', '_status': 409});
    expect(o.action, AcceptAction.dropCard);
    expect(o.message, 'You already have a booking at this time, so this one cannot be accepted.');
    L10n.debugSet('hi');
    expect(acceptOutcome({'code': 'OVERLAPPING_BOOKING', '_status': 409}).message,
        'इस समय आपकी पहले से एक बुकिंग है, इसलिए यह स्वीकार नहीं की जा सकती।');
  });

  // ── 11. Rental waiting toggle ────────────────────────────────────────────
  group('11 rental waiting toggle', () {
    RentalProgressPage rental() => RentalProgressPage(ride: shell.ride(service: 'rental', status: 'ongoing',
        progress: const RideProgress(rentalElapsedSec: 600, rentalPhase: 'ongoing')));

    bool isWait(http.Request r) => r.url.path.endsWith('/rental') && r.body.contains('"action":"wait"');

    testWidgets('a second tap while the first is on its way sends nothing', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, page: rental(), log: log, override: (req) async {
        if (isWait(req)) {
          await Future<void>.delayed(const Duration(seconds: 2));
          final on = (jsonDecode(req.body) as Map)['isWaiting'] == true;
          return _json({'success': true, 'rental': {'isWaiting': on}});
        }
        return null;
      });
      final toggle = find.byKey(const ValueKey('rental-wait-toggle'));
      List<Object?> waits() => [for (final c in shell.posts(log, '/rental')) if (c.body['action'] == 'wait') c.body['isWaiting']];
      await shell.act(() async {
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.widget<OutlinedButton>(toggle).onPressed, isNull, reason: 'off while the first is on its way');
        await tester.tap(toggle, warnIfMissed: false);
        await _pumpFor(tester, 2500);
      });
      expect(waits(), [true]);
      expect(find.text('Resume'), findsOneWidget);
      await shell.act(() async {
        await tester.tap(toggle);
        await _pumpFor(tester, 2500);
      });
      expect(waits(), [true, false]);
      expect(find.text('Waiting'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('a refusal: the toggle flips back with a readable reason', (tester) async {
      await shell.openScreen(tester, page: rental(),
          override: (req) async => isWait(req) ? _json({'error': 'Ride not found'}, 404) : null);
      final toggle = find.byKey(const ValueKey('rental-wait-toggle'));
      await shell.act(() async {
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await _pumpFor(tester, 500);
      });
      expect(find.text('Could not update waiting: This ride could not be found.'), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('the screen closed while the GPS answered: no error', (tester) async {
      // The GPS takes its time to answer.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (c) async {
          if (c.method == 'isLocationServiceEnabled') {
            await Future<void>.delayed(const Duration(seconds: 2));
            return false;
          }
          return null;
        },
      );
      await shell.openScreen(tester, page: rental());
      final toggle = find.byKey(const ValueKey('rental-wait-toggle'));
      await shell.act(() async {
        await _pumpFor(tester, 2500); // the rental's own first look settles
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pump(const Duration(milliseconds: 100));
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await _pumpFor(tester, 3000);
      });
      expect(tester.takeException(), isNull);
      expect(find.text('HOME'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ── 13. The server's English lines, in the driver's language ─────────────
  group('13 server error texts', () {
    test('status lines become plain words; known lines are mapped; others pass through', () {
      expect(serverText("Cannot mark arrived from status 'cancelled'"), 'This ride was cancelled.');
      expect(serverText("Cannot mark arrived from status 'completed'"), 'This ride is already complete.');
      expect(serverText("Cannot mark arrived from status 'ongoing'"),
          'This ride can no longer be marked as arrived. Go back and refresh.');
      expect(serverText('Ride cannot be started (status: completed)'), 'This ride is already complete.');
      expect(serverText('Ride cannot be started (status: pending)'),
          'This ride can no longer be started. Go back and refresh.');
      expect(serverText('Insufficient wallet balance'), 'Not enough balance in your wallet.');
      expect(serverText('Minimum withdrawal is ₹100'), 'Minimum withdrawal is ₹100');
      expect(serverText(''), 'Something went wrong. Please try again.');
      expect(serverText('Something brand new'), 'Something brand new');
      expect(saysRideCancelled({'error': "Cannot mark arrived from status 'cancelled'"}), isTrue);
      expect(saysRideCancelled({'code': 'RIDE_CANCELLED'}), isTrue);
      expect(saysRideCancelled({'error': "Cannot mark arrived from status 'ongoing'"}), isFalse);
    });

    test('in Hindi', () {
      L10n.debugSet('hi');
      expect(serverText("Cannot mark arrived from status 'cancelled'"), 'यह राइड कैंसिल हो गई।');
      expect(serverText('Insufficient wallet balance'), 'आपके वॉलेट में पर्याप्त बैलेंस नहीं है।');
      expect(serverText('Ride not found'), 'यह राइड नहीं मिली।');
      expect(serverText('Minimum withdrawal is ₹100'), isNot(contains('Minimum')));
      expect(serverText('Minimum withdrawal is ₹100'), contains('100'));
      expect(rideActionError({'error': 'Not your ride'}), 'यह राइड आपको नहीं दी गई है।');
    });
  });

  // ── 14. The chat's map picture ───────────────────────────────────────────
  group('14 chat map picture', () {
    test('keyed to 4 decimals (about 11 m)', () {
      expect(chatMapKey(26.24011, 73.02119), chatMapKey(26.24014, 73.02122));
      expect(chatMapKey(26.2401, 73.0212), isNot(chatMapKey(26.2420, 73.0250)));
      expect(chatMapRound(26.240149), 26.2401);
    });

    testWidgets("a live share moving a metre or two keeps the same picture; Navigate stays exact", (tester) async {
      Map<String, dynamic> loc(double lat, double lng, String at) => {
            '_id': 'L1', 'sender': 'user', 'kind': 'location', 'lat': lat, 'lng': lng, 'live': true,
            'locAt': at, 'createdAt': '2026-12-08T04:30:00.000Z', 'text': '📍 Live location',
          };
      var messages = [loc(26.24011, 73.02119, '2026-12-08T04:30:00.000Z')];
      final opened = <Uri>[];
      ChatDirections.open = (uri, {bool external = false}) async {
        opened.add(uri);
        return true;
      };
      addTearDown(ChatDirections.reset);
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: RideChatPage(rideId: 'r1', otherName: 'Manjeet', phone: '98250 12345')));
        await _pumpFor(tester, 400);
        final first = tester.widget<GoogleMap>(find.byType(GoogleMap));
        final firstState = tester.state(find.byType(GoogleMap));
        messages = [loc(26.24014, 73.02122, '2026-12-08T04:30:05.000Z')];
        await tester.pump(const Duration(seconds: 3));
        await _pumpFor(tester, 400);
        final next = tester.widget<GoogleMap>(find.byType(GoogleMap));
        expect(next.key, first.key, reason: 'the same picture: it did not really move');
        expect(identical(tester.state(find.byType(GoogleMap)), firstState), isTrue);
        await tester.tap(find.byKey(const ValueKey('chat-navigate')));
        await _pumpFor(tester, 300);
        expect(opened.single, Uri.parse('google.navigation:q=26.24014,73.02122&mode=d'));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 4));
      }, () => MockClient((req) async => req.url.path == '/api/rides/r1/messages' && req.method == 'GET'
          ? _json({'messages': messages}) : _json({}, 404)));
    });
  });

  // ── 15. The position on a trip ───────────────────────────────────────────
  testWidgets('15 on a trip the position goes every 5 s while on screen, none while minimised', (tester) async {
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    gpsOn = true;
    permission = 3;
    final log = <shell.ApiCall>[];
    await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'), log: log);
    int pings() => shell.posts(log, '/auth/driver/location').length;
    expect(pings(), 0);
    await shell.act(() => _pumpFor(tester, 5300));
    expect(pings(), 1, reason: '5 s in, not 15');
    // 1.7.0 (C7): with whether the fix is fake; review 2026-12-22: and its accuracy (metres).
    expect(shell.posts(log, '/auth/driver/location').single.body,
        {'lat': 23.0225, 'lng': 72.5714, 'mocked': false, 'accuracy': 5.0});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    resetLocationThrottle();
    await shell.act(() => _pumpFor(tester, 11000));
    expect(pings(), 1, reason: 'minimised: the online service pings instead');
    await shell.teardown(tester);
  });

  // ── 17. A parcel's bill is the server's ──────────────────────────────────
  group('17 parcel: the cash to take comes from the server', () {
    RideRequestModel parcel(String phase) => shell.ride(service: 'delivery', status: 'ongoing', paymentMode: 'cash',
        cod: 500, progress: RideProgress(deliveryPhase: phase));
    // The parcel as GET /rides/:id has it after the hand-over: a ₹150 fare with
    // a ₹30 coupon (the rider owes ₹120), and ₹500 COD taken.
    final deliveredDoc = {'_id': 'ride-1', 'service': 'delivery', 'status': 'ongoing', 'paymentMode': 'cash',
        'deliveryPhase': 'delivered', 'totalFare': 150, 'couponDiscount': 30, 'codCollected': 500};
    final completeCash = {'success': true, 'paymentMode': 'cash', 'cashToCollect': 120, 'amountDue': 120,
        'driverEarning': 96, 'adminProfit': 24};

    Future<void> collect(WidgetTester tester) => shell.act(() async {
          await tester.scrollUntilVisible(find.text('Collect Fare'), 300,
              scrollable: find.descendant(of: find.byType(CollectFarePage), matching: find.byType(Scrollable)).first);
          await tester.tap(find.text('Collect Fare'));
          await _pumpFor(tester, 800);
        });

    testWidgets('reopened after delivery (today\'s server): the COD, then the fare /complete bills', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel('delivered')), log: log,
          override: (req) async {
        final p = req.url.path;
        if (req.method == 'GET' && p.endsWith('/rides/ride-1')) return _json(deliveredDoc);
        if (p.endsWith('/delivery')) {
          return _json({'error': 'This delivery is already delivered', 'code': 'DELIVERY_FINISHED',
              'deliveryPhase': 'delivered'}, 409);
        }
        if (p.endsWith('/complete')) return _json(completeCash);
        return null;
      });
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe to finish the delivery');
        await _pumpFor(tester, 800);
      });
      expect(find.byType(CollectFarePage), findsOneWidget);
      expect(find.text('Collect the COD from the receiver'), findsOneWidget);
      expect(find.text('₹500'), findsOneWidget);
      expect(find.text('₹650'), findsNothing, reason: 'never fare + COD added up on the phone');
      expect(shell.posts(log, '/complete'), isEmpty);
      await collect(tester);
      // The fare as the server bills it (after the coupon).
      expect(shell.posts(log, '/complete'), hasLength(1));
      expect(find.text('₹120'), findsOneWidget);
      await collect(tester);
      expect(find.text('INVOICE'), findsOneWidget);
      expect(shell.posts(log, '/complete'), hasLength(1));
      await shell.teardown(tester);
    });

    testWidgets('a server that answers the bill (amountDue): that figure, once', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel('delivered')), log: log,
          override: (req) async {
        final p = req.url.path;
        if (req.method == 'GET' && p.endsWith('/rides/ride-1')) return _json(deliveredDoc);
        if (p.endsWith('/delivery')) {
          return _json({'success': true, 'deliveryPhase': 'delivered', 'fareDue': 120, 'codDue': 500, 'amountDue': 620});
        }
        if (p.endsWith('/complete')) return _json(completeCash);
        return null;
      });
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe to finish the delivery');
        await _pumpFor(tester, 800);
      });
      expect(find.text('₹620'), findsOneWidget);
      await collect(tester);
      expect(find.text('INVOICE'), findsOneWidget, reason: 'taken in full: not asked again');
      expect(shell.posts(log, '/complete'), hasLength(1));
      await shell.teardown(tester);
    });

    testWidgets('delivered here, but the reply has no amountDue: never settled with nothing taken', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester,
          page: DeliveryProgressPage(ride: parcel('in_transit'), initialProofPhoto: 'https://goracabs.com/uploads/proof.jpg'),
          log: log, override: (req) async {
        final p = req.url.path;
        if (req.method == 'GET' && p.endsWith('/rides/ride-1')) return _json(deliveredDoc);
        if (p.endsWith('/delivery')) {
          final action = (jsonDecode(req.body) as Map)['action'];
          if (action == 'deliver') return _json({'success': true, 'deliveryPhase': 'delivered', 'status': 'ongoing'});
          return _json({'error': 'This delivery is already delivered', 'code': 'DELIVERY_FINISHED'}, 409);
        }
        if (p.endsWith('/complete')) return _json(completeCash);
        return null;
      });
      await shell.act(() async {
        await tester.ensureVisible(find.text('Delivered — enter receiver OTP'));
        await tester.tap(find.text('Delivered — enter receiver OTP'));
        await _pumpFor(tester, 400);
        await tester.enterText(find.byType(TextField), '4821');
        await tester.tap(find.text('Deliver'));
        await _pumpFor(tester, 1200);
      });
      expect(shell.posts(log, '/complete'), isEmpty, reason: 'not settled before anything is collected');
      expect(find.byType(CollectFarePage), findsOneWidget);
      expect(find.text('₹500'), findsOneWidget);
      await shell.teardown(tester);
    });

    test('deliveryAmountDue reads the reply; absent is null, not 0', () {
      expect(deliveryAmountDue({'amountDue': 620}), 620);
      expect(deliveryAmountDue({'amountDue': '620'}), 620);
      expect(deliveryAmountDue({'fareDue': 120}), isNull);
      expect(deliveryAmountDue(null), isNull);
    });
  });
}
