import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/account/pages/sos_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/history/pages/history_page.dart' show RideHistoryCard;
import 'package:gora_driver/features/history/ride_fare_lines.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/logic/feed_status.dart';
import 'package:gora_driver/features/ride/pages/hire_progress_page.dart';
import 'package:gora_driver/features/ride/pages/rental_progress_page.dart';
import 'package:gora_driver/features/ride/widgets/swipe_to_confirm.dart';
import 'package:gora_driver/features/wallet/pages/withdraw_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart' show RideProgress;
import 'package:gora_driver/services/app_update.dart';
import 'package:gora_driver/services/net_status.dart';
import 'package:gora_driver/services/offline_retry.dart';
import 'package:gora_driver/services/online_seen.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/settling.dart';
import 'package:gora_driver/widgets/update_gate.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Captain app: fixes from the 2026-12-23 analysis (an3).
//    1 a required update put the wall up and left the captain ONLINE: the
//      server kept offering rides nobody could see. Now: offline first (the
//      server told, the online service stopped), and during a ride a banner
//      ("finish this ride, then update") instead of the wall
//    2 rental / hire End: a dropped connection left the swipe disabled
//    3 round trip "at your destination" / "start the return" / night halt:
//      the same after a throw
//    4 SOS stuck on "SENDING…" after a throw or a slow location fix
//    5 a cancelled ride's earning (cancellationDriverCredit) was never shown
//    6 a rejected captain part-way through resubmitting resumes at that step
//    7 the low-wallet line was the server's English
//    8 a withdrawal paid to the UPI QR showed as a bank one (payoutMethod)
//  11c a failed "go offline" is told to the server again in the background
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    }));

bool _is(http.Request r, String method, String path) => r.method == method && r.url.path.endsWith(path);

Iterable<Map<String, dynamic>> _sent(String method, String path) => _calls
    .where((r) => _is(r, method, path))
    .map((r) => Map<String, dynamic>.from(jsonDecode(r.body) as Map));

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _fgTask = MethodChannel('flutter_foreground_task/methods');
const _geo = MethodChannel('flutter.baseflow.com/geolocator');

SwipeToConfirm _swipeLabelled(WidgetTester tester, String label) =>
    tester.widget<SwipeToConfirm>(find.byWidgetPredicate((w) => w is SwipeToConfirm && w.label == label));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_geo,
        (c) async => c.method == 'isLocationServiceEnabled' ? false : (c.method == 'checkPermission' ? 2 : null));
    m.setMockMethodCallHandler(_fgTask, (c) async => null);
    AppUpdate.resetForTest();
    OfflineRetry.resetForTest();
    Settling.resetForTest();
    NetStatus.resetForTest();
    OnlineSeen.resetForTest();
  });

  tearDown(() {
    AppUpdate.resetForTest();
    OfflineRetry.resetForTest();
    Settling.resetForTest();
    NetStatus.resetForTest();
    L10n.debugSet('en');
  });

  // ══ 1. A required update: offline first; during a ride, a banner ══════════
  group('1 required update', () {
    const required = UpdateNotice(UpdateLevel.required, latestVersion: '9.0.0');
    late int offlineCalls;
    late bool rideOnServer;

    setUp(() {
      offlineCalls = 0;
      rideOnServer = false;
      AppUpdate.takeOffline = () async {
        offlineCalls++;
        return rideOnServer;
      };
    });

    Future<void> gate(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        builder: (c, child) => UpdateGate(child: child!), home: const Scaffold(body: Text('APP'))));

    final banner = find.byKey(const ValueKey('update_after_ride_banner'));
    final wallTitle = find.text('Update required');

    testWidgets('no ride: the wall, and the captain is taken offline (once)', (tester) async {
      await gate(tester);
      AppUpdate.apply(required);
      await tester.pump();
      expect(wallTitle, findsOneWidget);
      expect(banner, findsNothing);
      expect(offlineCalls, 1);
      expect(AppUpdate.wall.value, isTrue);
      // A later check with the same answer does not go offline again.
      AppUpdate.apply(required);
      await tester.pump();
      expect(offlineCalls, 1);
    });

    testWidgets('a ride screen open: the banner, no wall, still online; the wall once it closes', (tester) async {
      final screens = ValueNotifier<bool>(true);
      AppUpdate.wireRides(screens);
      await gate(tester);
      AppUpdate.apply(required);
      await tester.pump();
      expect(banner, findsOneWidget);
      expect(find.text(rideUpdateText), findsOneWidget);
      expect(wallTitle, findsNothing);
      expect(find.text('APP'), findsOneWidget, reason: 'the ride stays usable');
      expect(offlineCalls, 0, reason: 'never offline in the middle of a ride');
      // No way to close it, and no Update button that would kill the app mid-ride.
      expect(find.descendant(of: banner, matching: find.byType(IconButton)), findsNothing);
      expect(find.descendant(of: banner, matching: find.byType(TextButton)), findsNothing);

      screens.value = false;
      await tester.pump();
      expect(wallTitle, findsOneWidget);
      expect(banner, findsNothing);
      expect(offlineCalls, 1);
    });

    testWidgets('a ride being settled (the cash screen): the banner until it is over', (tester) async {
      AppUpdate.wireRides(ValueNotifier<bool>(false));
      await gate(tester);
      final done = Completer<void>();
      final settling = Settling.during(() => done.future);
      AppUpdate.apply(required);
      await tester.pump();
      expect(banner, findsOneWidget);
      expect(offlineCalls, 0);
      done.complete();
      await settling;
      await tester.pump();
      expect(wallTitle, findsOneWidget);
      expect(offlineCalls, 1);
    });

    testWidgets('a ride on the server: the banner, asked again every minute; the wall once it is over', (tester) async {
      rideOnServer = true;
      await gate(tester);
      AppUpdate.apply(required);
      await tester.pump();
      await tester.pump();
      expect(banner, findsOneWidget);
      expect(wallTitle, findsNothing);
      expect(offlineCalls, 1);
      rideOnServer = false;
      await tester.pump(AppUpdate.rideRecheckEvery);
      await tester.pump();
      expect(offlineCalls, 2);
      expect(wallTitle, findsOneWidget);
      expect(banner, findsNothing);
    });

    testWidgets('Hindi banner', (tester) async {
      L10n.debugSet('hi');
      expect(hiStrings[rideUpdateText], isNotNull);
      AppUpdate.wireRides(ValueNotifier<bool>(true));
      await gate(tester);
      AppUpdate.apply(required);
      await tester.pump();
      expect(find.text(hiStrings[rideUpdateText]!), findsOneWidget);
    });

    group('going offline for it (the real takeOffline)', () {
      late int stops;
      setUp(() {
        AppUpdate.resetForTest(); // the real one
        stops = 0;
        RideAlertService.stopImpl = () async { stops++; };
        SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true});
      });
      tearDown(() => RideAlertService.stopImpl = () async {});

      Future<bool?> online() async => (await SharedPreferences.getInstance()).getBool('driver_online');

      test('no ride: the server is told offline, the service stops, home hears it', () async {
        _api = (r) {
          if (_is(r, 'GET', '/rides/driver/active')) return _json({'ride': null});
          if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
          return null;
        };
        final before = AppUpdate.wentOffline.value;
        final rideOn = await _withApi(() => AppUpdate.takeOffline());
        expect(rideOn, isFalse);
        expect(_sent('POST', '/auth/driver/online').single['isOnline'], isFalse);
        expect(await online(), isFalse);
        expect(stops, 1);
        expect(AppUpdate.wentOffline.value, before + 1);
        expect(OfflineRetry.pending, isFalse);
      });

      test('a ride in progress on the server: stays online, nothing sent', () async {
        _api = (r) => _is(r, 'GET', '/rides/driver/active')
            ? _json({'ride': {'_id': 'r1', 'status': 'ongoing'}})
            : null;
        final before = AppUpdate.wentOffline.value;
        expect(await _withApi(() => AppUpdate.takeOffline()), isTrue);
        expect(_sent('POST', '/auth/driver/online'), isEmpty);
        expect(await online(), isTrue);
        expect(stops, 0);
        expect(AppUpdate.wentOffline.value, before);
      });

      test("the server refuses offline for a ride (409 ACTIVE_RIDE): stays online", () async {
        _api = (r) {
          if (_is(r, 'GET', '/rides/driver/active')) return _json({'error': 'Server error'}, 500);
          if (_is(r, 'POST', '/auth/driver/online')) {
            return _json({'error': 'Finish the ride first', 'code': 'ACTIVE_RIDE'}, 409);
          }
          return null;
        };
        expect(await _withApi(() => AppUpdate.takeOffline()), isTrue);
        expect(await online(), isTrue);
        expect(stops, 0);
      });

      test('no connection: offline here anyway, and told again later (11c)', () async {
        _api = (r) => throw http.ClientException('Connection reset');
        expect(await _withApi(() => AppUpdate.takeOffline()), isFalse);
        expect(await online(), isFalse);
        expect(stops, 1);
        expect(OfflineRetry.pending, isTrue);
      });
    });

    group('home: not back online behind the update screen', () {
      setUp(() {
        RideAlertService.startImpl = () async => true;
        RideAlertService.stopImpl = () async {};
        RideAlertService.notificationsAllowedImpl = () async => true;
      });

      List<Object?> onlinePosts() => _sent('POST', '/auth/driver/online').map((b) => b['isOnline']).toList();

      test('the update screen comes up while going online: offline again, the server too', () async {
        _api = (r) {
          if (_is(r, 'POST', '/auth/driver/online')) {
            final on = (jsonDecode(r.body) as Map)['isOnline'] == true;
            // The required update lands while this GO is on its way.
            if (on) AppUpdate.wall.value = true;
            return _json({'success': true, 'isOnline': on});
          }
          return null;
        };
        final states = <HomeState>[];
        late HomeBloc bloc;
        await _withApi(() async {
          bloc = HomeBloc(rideScreens: ValueNotifier(false));
          bloc.stream.listen(states.add);
          bloc.add(ToggleOnlineEvent(true));
          await bloc.stream.firstWhere((s) => s is UpdateOfflineState || s is OnlineStatusChanged || s is GoOnlineFailedState)
              .timeout(const Duration(seconds: 5));
        });
        expect(states.last, isA<UpdateOfflineState>());
        expect(bloc.isOnline, isFalse);
        expect(onlinePosts(), [true, false]);
        expect((await SharedPreferences.getInstance()).getBool('driver_online'), isNot(true));
        await bloc.close();
      });

      test('reopened while online, the update screen up: not restored (no GO sent)', () async {
        SharedPreferences.setMockInitialValues({
          'driver_token': 't', 'driver_online': true,
          OnlineSeen.key: DateTime.now().millisecondsSinceEpoch,
        });
        AppUpdate.wall.value = true;
        _api = (r) {
          if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': true}});
          if (_is(r, 'GET', '/rides/driver/active')) return _json({'ride': null});
          if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
          return null;
        };
        final states = <HomeState>[];
        late HomeBloc bloc;
        await _withApi(() async {
          bloc = HomeBloc(rideScreens: ValueNotifier(false));
          bloc.stream.listen(states.add);
          bloc.add(LoadHomeDataEvent());
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        expect(states.whereType<UpdateOfflineState>(), hasLength(1));
        expect(bloc.isOnline, isFalse);
        expect(onlinePosts().contains(true), isFalse, reason: 'no GO behind the update screen');
        await bloc.close();
      });
    });

    test('home: offline when the update took the captain offline', () async {
      final bloc = HomeBloc(rideScreens: ValueNotifier(false))..isOnline = true;
      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);
      AppUpdate.wentOffline.value++;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(bloc.isOnline, isFalse);
      expect(states.whereType<UpdateOfflineState>(), hasLength(1));
      await sub.cancel();
      await bloc.close();
    });
  });

  // ══ 2. Rental / hire End after a dropped connection ════════════════════════
  group('2 End swipe after a throw', () {
    setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

    testWidgets('rental: says no connection, and the swipe works again', (tester) async {
      var ends = 0;
      await shell.openScreen(tester,
          page: RentalProgressPage(ride: shell.ride(service: 'rental', status: 'ongoing',
              progress: const RideProgress(rentalElapsedSec: 600))),
          override: (req) async {
            if (req.url.path.endsWith('/rental') && req.body.contains('"end"')) {
              ends++;
              throw http.ClientException('Connection reset');
            }
            return null;
          });
      await shell.act(() => shell.swipe(tester, 'Swipe to end rental'));
      expect(ends, 1);
      expect(find.text('No connection — try again'), findsOneWidget);
      expect(_swipeLabelled(tester, 'Swipe to end rental').enabled, isTrue, reason: 'stuck disabled');
      await shell.act(() async {
        await tester.pump(const Duration(milliseconds: 800));
        await shell.swipe(tester, 'Swipe to end rental');
      });
      expect(ends, 2, reason: 'the second swipe is sent');
      await shell.teardown(tester);
    });

    testWidgets('hire: says no connection, and the swipe works again', (tester) async {
      var ends = 0;
      await shell.openScreen(tester,
          page: HireProgressPage(ride: shell.ride(service: 'hire_driver', status: 'ongoing',
              progress: const RideProgress(hireElapsedSec: 60))),
          override: (req) async {
            if (req.url.path.endsWith('/hire') && req.body.contains('"end"')) {
              ends++;
              throw http.ClientException('Connection reset');
            }
            return null;
          });
      await shell.act(() => shell.swipe(tester, 'Swipe to end hire'));
      expect(ends, 1);
      expect(find.text('No connection — try again'), findsOneWidget);
      expect(_swipeLabelled(tester, 'Swipe to end hire').enabled, isTrue, reason: 'stuck disabled');
      await shell.act(() async {
        await tester.pump(const Duration(milliseconds: 800));
        await shell.swipe(tester, 'Swipe to end hire');
      });
      expect(ends, 2, reason: 'the second swipe is sent');
      await shell.teardown(tester);
    });
  });

  // ══ 3. Round trip steps after a throw ══════════════════════════════════════
  group('3 round trip steps after a throw', () {
    setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

    Future<http.Response?> Function(http.Request) throwingPhase(void Function() counted) => (req) async {
          if (req.url.path.endsWith('/phase')) {
            counted();
            throw http.ClientException('Connection reset');
          }
          return null;
        };

    testWidgets('"at your destination": says no connection, and the swipe works again', (tester) async {
      var phases = 0;
      await shell.openScreen(tester,
          onRide: shell.ride(service: 'outstation', tripType: 'round_trip', status: 'ongoing'),
          override: throwingPhase(() => phases++));
      await shell.act(() => shell.swipe(tester, 'Swipe at your destination'));
      expect(phases, 1);
      expect(find.text('Could not update the ride: No connection'), findsOneWidget);
      expect(_swipeLabelled(tester, 'Swipe at your destination').enabled, isTrue, reason: 'stuck disabled');
      await shell.act(() async {
        await tester.pump(const Duration(milliseconds: 800));
        await shell.swipe(tester, 'Swipe at your destination');
      });
      expect(phases, 2);
      await shell.teardown(tester);
    });

    testWidgets('night halt: says no connection; the button and the return swipe stay usable', (tester) async {
      var phases = 0;
      await shell.openScreen(tester,
          onRide: shell.ride(service: 'outstation', tripType: 'round_trip', status: 'ongoing',
              progress: RideProgress.fromJson(const {'outstationPhase': 'at_destination'})),
          override: throwingPhase(() => phases++));
      await shell.showDetails(tester);
      final halt = find.widgetWithText(OutlinedButton, 'Confirm night halt (optional)');
      await tester.ensureVisible(halt);
      await shell.act(() async {
        await tester.tap(halt);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      });
      expect(phases, 1);
      expect(find.text('Could not confirm the night halt: No connection'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(halt).onPressed, isNotNull, reason: 'stuck disabled');
      expect(_swipeLabelled(tester, 'Swipe to start the return').enabled, isTrue, reason: 'stuck disabled');
      await shell.teardown(tester);
    });
  });

  // ══ 4. SOS never stuck on SENDING… ═════════════════════════════════════════
  group('4 SOS', () {
    setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

    testWidgets('the alert call throws: not sent — call 112; the button is back', (tester) async {
      var alerts = 0;
      await shell.openScreen(tester, page: const SosPage(), override: (req) async {
        if (req.url.path.endsWith('/support/sos-alert')) {
          alerts++;
          throw http.ClientException('Connection reset');
        }
        if (req.url.path.endsWith('/auth/driver/sos-contacts')) {
          return http.Response(jsonEncode({'contacts': []}), 200);
        }
        return null;
      });
      final send = find.text('SEND SOS ALERT');
      await tester.ensureVisible(send);
      await shell.act(() async {
        await tester.tap(send);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Send SOS'));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      });
      expect(alerts, 1);
      expect(find.text('SENDING…'), findsNothing, reason: 'stuck on SENDING…');
      expect(find.text('SEND SOS ALERT'), findsOneWidget);
      expect(find.text('Could not send the alert — call 112 directly'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Call 112'), findsOneWidget);
      await shell.teardown(tester);
    });

    test('a position that never comes is not waited for', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_geo, (c) => Completer<Object?>().future);
      final sw = Stopwatch()..start();
      expect(await sosPosition(wait: const Duration(milliseconds: 80)), isNull);
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
      expect(sosLocationWait, lessThanOrEqualTo(const Duration(seconds: 15)));
    });

    test('a failing position lookup gives none, never a throw', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_geo, (c) async => throw PlatformException(code: 'boom'));
      expect(await sosPosition(), isNull);
    });
  });

  // ══ 5. A cancelled ride's earning ══════════════════════════════════════════
  group('5 cancelled ride earning', () {
    RideRecord cancelled({num credit = 0, num earning = 0}) => RideRecord({
          '_id': 'c1', 'status': 'cancelled', 'service': 'taxi', 'fare': 250, 'cancellationFee': 50,
          if (credit > 0) 'cancellationDriverCredit': credit,
          if (earning > 0) 'driverEarning': earning,
        });

    List<FareLine> earnings(RideRecord r) =>
        cancelledLines(r).where((l) => l.kind == FareLineKind.earning).toList();

    test('the credit is "Your earning", once — never beside driverEarning as well', () {
      final both = earnings(cancelled(credit: 40, earning: 40));
      expect(both, hasLength(1));
      expect(both.single.label, 'Your earning');
      expect(both.single.amount, 40);
      expect(earnings(cancelled(credit: 40)).single.amount, 40);
      // An older server: only driverEarning.
      expect(earnings(cancelled(earning: 35)).single.amount, 35);
      expect(earnings(cancelled()), isEmpty);
      expect(cancelled(credit: 40).cancelEarning, 40);
      expect(RideRecord({'status': 'completed', 'cancellationDriverCredit': 40, 'driverEarning': 200}).cancelEarning, 0);
    });

    Future<void> card(WidgetTester tester, RideRecord r) =>
        tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: RideHistoryCard(ride: r)))));

    testWidgets('history card: the credit, as earned (not struck through)', (tester) async {
      await card(tester, cancelled(credit: 40));
      final amount = tester.widget<Text>(find.byKey(const ValueKey('ride_amount_c1')));
      expect(amount.data, '₹40');
      expect(amount.style?.decoration, isNot(TextDecoration.lineThrough));
      expect(find.text('Earned'), findsOneWidget);
    });

    testWidgets('history card: nothing earned — the quoted fare, struck through', (tester) async {
      await card(tester, cancelled());
      final amount = tester.widget<Text>(find.byKey(const ValueKey('ride_amount_c1')));
      expect(amount.data, '₹250');
      expect(amount.style?.decoration, TextDecoration.lineThrough);
      expect(find.text('Earned'), findsNothing);
    });
  });

  // ══ 6. Rejected, part-way through resubmitting ═════════════════════════════
  test('6 a rejected captain resumes the resubmission at its step; not started → the Rejection page', () {
    for (final step in ['vehicle', 'documents', 'bank']) {
      final d = {'status': 'rejected', 'registrationStep': step};
      expect(rejectedResumeStepFor(d), isNotNull, reason: step);
      expect(rejectedResumeStepFor(d), resumeStepFor(d), reason: step);
    }
    expect(rejectedResumeStepFor({'status': 'rejected', 'registrationStep': 'submitted'}), isNull);
    expect(rejectedResumeStepFor({'status': 'pending', 'registrationStep': 'documents'}), isNull);
    expect(rejectedResumeStepFor(null), isNull);
  });

  // ══ 7. The low-wallet line, in the captain's language ══════════════════════
  group('7 low wallet', () {
    const sentence = 'Low wallet balance (₹-650). Please recharge to receive ride requests.';
    const withBalance = 'Low wallet balance (₹{balance}). Recharge your wallet to receive ride requests.';
    const withLimit =
        'Low wallet balance (₹{balance}). Ride requests stop below ₹-{limit}. Recharge your wallet to receive ride requests.';

    test('English: the balance read from the server sentence', () {
      expect(walletBlockedText({'walletBlocked': true, 'reason': sentence}),
          'Low wallet balance (₹-650). Recharge your wallet to receive ride requests.');
      expect(walletBlockedText({'walletBlocked': true, 'reason': sentence, 'walletBalance': -650.5, 'maxNegativeWallet': -500}),
          'Low wallet balance (₹-650.50). Ride requests stop below ₹-500. Recharge your wallet to receive ride requests.');
      expect(walletBlockedText({'walletBlocked': true, 'reason': 'Low wallet balance (₹-1,250).'}),
          'Low wallet balance (₹-1250). Recharge your wallet to receive ride requests.');
      // Nothing to read a balance from: the server's words, else ours.
      expect(walletBlockedText({'walletBlocked': true, 'reason': 'Wallet blocked by admin'}), 'Wallet blocked by admin');
      expect(walletBlockedText({'walletBlocked': true}), 'Recharge your wallet to receive ride requests.');
    });

    test('Hindi: built on the phone, not the English sentence', () {
      for (final t in [withBalance, withLimit, 'Recharge your wallet to receive ride requests.']) {
        expect(hiStrings[t], isNotNull, reason: t);
      }
      L10n.debugSet('hi');
      final b = feedBlockFrom({'rides': [], 'walletBlocked': true, 'reason': sentence})!;
      expect(b.kind, 'walletBlocked');
      expect(b.message, hiStrings[withBalance]!.replaceAll('{balance}', '-650'));
      expect(b.message.contains('Please recharge'), isFalse);
      expect(walletBlockedText({'walletBlocked': true, 'reason': sentence, 'maxNegativeWallet': 500}),
          hiStrings[withLimit]!.replaceAll('{balance}', '-650').replaceAll('{limit}', '500'));
    });
  });

  // ══ 8. A withdrawal paid to the UPI QR ═════════════════════════════════════
  group('8 UPI QR withdrawals', () {
    test("the server's payoutMethod is read (method kept for an older reply)", () {
      expect(WithdrawalItem.fromJson({'_id': 'w9', 'amount': 300, 'payoutMethod': 'upi_qr'}).method, 'upi_qr');
      expect(WithdrawalItem.fromJson({'_id': 'w9', 'amount': 300, 'method': 'upi_qr'}).method, 'upi_qr');
      expect(WithdrawalItem.fromJson({'_id': 'w9', 'amount': 300, 'payoutMethod': 'bank'}).method, 'bank');
    });

    testWidgets('the history says UPI QR (in Hindi too), not a bank', (tester) async {
      tester.view.physicalSize = const Size(420, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      L10n.debugSet('hi');
      _api = (r) {
        if (r.url.path.endsWith('/auth/driver/banks')) return _json({'banks': []});
        if (_is(r, 'GET', '/auth/driver/withdraw')) {
          return _json({'withdrawals': [
            {'_id': 'w9', 'amount': 300, 'status': 'approved', 'payoutMethod': 'upi_qr', 'createdAt': '2026-12-20T10:00:00Z'},
          ]});
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(const MaterialApp(home: WithdrawPage(balance: 1000)));
        await _pumpFor(tester, 500);
      });
      final row = find.byKey(const ValueKey('withdrawal_w9'));
      expect(row, findsOneWidget);
      expect(hiStrings['UPI QR'], isNotNull);
      expect(find.descendant(of: row, matching: find.textContaining(hiStrings['UPI QR']!)), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  // ══ 11c. A failed "go offline" is told again ═══════════════════════════════
  group('11c offline retry', () {
    test('only a failure is retried; a refusal or a 2xx settles it', () {
      expect(OfflineRetry.settles({'success': true}), isTrue);
      expect(OfflineRetry.settles({'error': 'Finish the ride', 'code': 'ACTIVE_RIDE', '_status': 409}), isTrue);
      expect(OfflineRetry.settles({'error': 'Session expired', '_status': 401}), isTrue);
      expect(OfflineRetry.settles({'error': 'Server error', '_status': 500}), isFalse);
      expect(OfflineRetry.settles({'error': 'Bad gateway', '_status': 502}), isFalse);
      expect(OfflineRetry.settles({'error': 'Timeout', '_status': 408}), isFalse);
      expect(OfflineRetry.settles({'error': 'Slow down', '_status': 429}), isFalse);
    });

    test('a call that threw is told again; the server getting it ends the retries', () async {
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': false});
      _api = (r) => _is(r, 'POST', '/auth/driver/online') ? _json({'success': true}) : null;
      OfflineRetry.note(null);
      expect(OfflineRetry.pending, isTrue);
      await _withApi(OfflineRetry.retryNow);
      expect(_sent('POST', '/auth/driver/online').single['isOnline'], isFalse);
      expect(OfflineRetry.pending, isFalse);
    });

    test('a 5xx keeps it waiting; a settled reply clears it; stop() ends it', () async {
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': false});
      OfflineRetry.note({'error': 'Server error', '_status': 502});
      expect(OfflineRetry.pending, isTrue);
      _api = (r) => _json({'error': 'Server error'}, 503);
      await _withApi(OfflineRetry.retryNow);
      expect(OfflineRetry.pending, isTrue);
      OfflineRetry.note({'success': true});
      expect(OfflineRetry.pending, isFalse);
      OfflineRetry.note(null);
      await OfflineRetry.stop();
      expect(OfflineRetry.pending, isFalse);
    });

    test('online again here (or signed out): nothing is sent', () async {
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true});
      OfflineRetry.note(null);
      await _withApi(OfflineRetry.retryNow);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      expect(OfflineRetry.pending, isFalse);
      SharedPreferences.setMockInitialValues({'driver_online': false});
      OfflineRetry.note(null);
      await _withApi(OfflineRetry.retryNow);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
    });

    testWidgets('by itself after the backoff', (tester) async {
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': false});
      _api = (r) => _is(r, 'POST', '/auth/driver/online') ? _json({'success': true}) : null;
      await _withApi(() async => OfflineRetry.note(null));
      await tester.pump(OfflineRetry.backoff.first - const Duration(milliseconds: 100));
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(_sent('POST', '/auth/driver/online'), hasLength(1));
      expect(OfflineRetry.pending, isFalse);
    });

    test('home: going offline with no connection is offline here, and told again', () async {
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true});
      RideAlertService.stopImpl = () async {};
      _api = (r) => throw http.ClientException('Connection reset');
      // Built inside the mock: a bloc's handlers run in the zone it was made in.
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc(rideScreens: ValueNotifier(false))..isOnline = true;
        bloc.add(ToggleOnlineEvent(false));
        await bloc.stream.firstWhere((s) => s is OnlineStatusChanged).timeout(const Duration(seconds: 5));
      });
      expect(bloc.isOnline, isFalse);
      expect(OfflineRetry.pending, isTrue);
      await bloc.close();
    });
  });
}
