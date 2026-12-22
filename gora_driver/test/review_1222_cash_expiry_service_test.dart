import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/core/widgets/date_field.dart' show DateField, fmtDate;
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/registration/doc_expiry_check.dart';
import 'package:gora_driver/features/registration/document_detail_page.dart';
import 'package:gora_driver/features/ride/logic/job_settlement.dart';
import 'package:gora_driver/features/ride/pages/collect_fare_page.dart';
import 'package:gora_driver/features/ride/pages/on_ride_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart' show RideProgress;
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/online_seen.dart';
import 'package:gora_driver/services/ride_alert_service.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Captain app — red items of the 2026-12-22 review:
//    6 a round trip's cash screen could be skipped: Back during the wait for
//      the settled ride closed the ride screen, and the cash screen (the
//      server's total, extra km included) never opened
//    9 the document expiry picker stopped at today + 15 years; the server
//      takes up to 30 (goraadmin lib/doc-renewal MAX_EXPIRY_YEARS)
//   11 the online service said "online, idle" — and sent the position every
//      16 s — while the server had the captain offline and a ride was on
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

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _fgTask = MethodChannel('flutter_foreground_task/methods');

/// The round trip as GET /rides/:id gives it once /complete has settled it:
/// ₹8100 booked + 68 km × ₹15 = ₹1020 extra km → ₹9120.
Map<String, dynamic> _settled() => {
      '_id': 'ride-1', 'status': 'completed', 'service': 'outstation', 'tripType': 'round_trip', 'paymentMode': 'cash',
      'fare': 8100, 'tip': 0, 'rtIncludedKm': 900, 'rtExtraKm': 68, 'rtExtraKmRate': 15, 'rtExtraKmCharge': 1020,
      'totalFare': 9120, 'amountDue': 9120, 'commissionAmount': 912, 'driverEarning': 8208,
    };

/// /complete's reply for it.
Map<String, dynamic> _complete() => {
      'success': true, 'fare': 9120, 'adminProfit': 912, 'driverEarning': 8208, 'paymentMode': 'cash',
      'paymentStatus': 'paid', 'amountDue': 9120, 'awaitingPayment': false, 'cashToCollect': 9120,
    };

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
        (c) async => c.method == 'isLocationServiceEnabled' ? false : (c.method == 'checkPermission' ? 2 : null));
    m.setMockMethodCallHandler(_fgTask, (c) async => null);
  });

  // ══ Bug 6: the round trip's cash screen always opens ══════════════════════
  group('bug 6 the cash screen after /complete', () {
    setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

    // On its way back: the end swipe is up.
    final roundTrip = shell.ride(service: 'outstation', tripType: 'round_trip', status: 'ongoing',
        progress: RideProgress.fromJson(const {'outstationPhase': 'returning'}));

    /// /complete answers after [completeMs]; the settled ride after [settledMs].
    Future<http.Response?> Function(http.Request) server({int completeMs = 0, int settledMs = 0}) => (req) async {
          if (req.method == 'POST' && req.url.path.endsWith('/rides/ride-1/complete')) {
            if (completeMs > 0) await Future<void>.delayed(Duration(milliseconds: completeMs));
            return http.Response(jsonEncode(_complete()), 200);
          }
          if (req.method == 'GET' && req.url.path.endsWith('/rides/ride-1')) {
            if (settledMs > 0) await Future<void>.delayed(Duration(milliseconds: settledMs));
            return http.Response(jsonEncode(_settled()), 200);
          }
          return null;
        };

    Future<void> collect(WidgetTester tester) async {
      await tester.scrollUntilVisible(find.text('Collect Fare'), 300,
          scrollable: find.descendant(of: find.byType(CollectFarePage), matching: find.byType(Scrollable)).first);
      await tester.tap(find.text('Collect Fare'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    void expectTheBill(WidgetTester tester) {
      expect(find.byType(CollectFarePage), findsOneWidget, reason: 'the cash screen opened');
      expect(find.text('Extra km (68 km × ₹15)'), findsOneWidget, reason: 'with the extra km');
      expect(tester.widget<Text>(find.byKey(const ValueKey('collect_total'))).data, '₹9120');
    }

    testWidgets('while the settled ride is read: "Ending the ride…", and Back does nothing', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: roundTrip, log: log, override: server(settledMs: 3000));
      await shell.act(() async {
        await shell.swipe(tester, cashEndLabel);
        await tester.pump(const Duration(milliseconds: 300));
        expect(shell.posts(log, '/complete'), hasLength(1));
        expect(find.byKey(const ValueKey('ending_ride')), findsOneWidget);
        expect(find.text('Ending the ride…'), findsOneWidget);
        // The phone's Back, twice.
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('ending_ride')), findsOneWidget, reason: 'Back does not close it');
        expect(find.byType(OnRidePage), findsOneWidget, reason: 'nor the ride screen under it');
        await _pumpFor(tester, 3000);
        expect(find.byKey(const ValueKey('ending_ride')), findsNothing);
        expectTheBill(tester);
        await collect(tester);
      });
      expect(find.text('INVOICE'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('Back while /complete is on its way does not close the ride screen', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: roundTrip, log: log, override: server(completeMs: 2000));
      await shell.act(() async {
        await shell.swipe(tester, cashEndLabel);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(OnRidePage), findsOneWidget, reason: 'the ride is being ended: Back waits');
        await _pumpFor(tester, 2500);
        expectTheBill(tester);
        await collect(tester);
      });
      expect(find.text('INVOICE'), findsOneWidget, reason: 'and the ride completed screen after it');
      await shell.teardown(tester);
    });

    testWidgets('the ride screen closed anyway while waiting: the cash screen still opens', (tester) async {
      await shell.openScreen(tester, onRide: roundTrip, override: server(settledMs: 3000));
      await shell.act(() async {
        await shell.swipe(tester, cashEndLabel);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('ending_ride')), findsOneWidget);
        // Something closes every screen above home (as a cancel notice does).
        tester.state<NavigatorState>(find.byType(Navigator).first).popUntil((r) => r.isFirst);
        await _pumpFor(tester, 800);
        expect(find.byType(OnRidePage), findsNothing);
        await _pumpFor(tester, 2500);
        expectTheBill(tester);
        await collect(tester);
      });
      expect(find.byType(CollectFarePage), findsNothing);
      await shell.teardown(tester);
    });

    testWidgets('a one-way trip shows no "Ending the ride…" (nothing more is read)', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(service: 'outstation', status: 'ongoing'), override: server());
      await shell.act(() async {
        await shell.swipe(tester, cashEndLabel);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('ending_ride')), findsNothing);
        expect(find.byType(CollectFarePage), findsOneWidget);
        await collect(tester);
      });
      expect(find.text('INVOICE'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ══ Bug 9: expiry up to 30 years ahead ════════════════════════════════════
  group('bug 9 expiry picker', () {
    test('the last expiry taken: today (IST) + 30 years, same day', () {
      expect(maxExpiryYears, 30);
      expect(lastValidExpiry(DateTime.utc(2026, 12, 22, 6)), DateTime(2056, 12, 22));
      // 01:30 on the 22nd in India is still the 21st in UTC: India's day counts.
      expect(lastValidExpiry(DateTime.utc(2026, 12, 21, 20)), DateTime(2056, 12, 22));
      // From 29 February: the 28th (the server compares 'yyyy-MM-dd').
      expect(lastValidExpiry(DateTime.utc(2028, 2, 29, 6)), DateTime(2058, 2, 28));
    });

    test('the same limit as the server (goraadmin lib/doc-renewal.ts)', () {
      final f = File('../goraadmin/lib/doc-renewal.ts');
      if (!f.existsSync()) return markTestSkipped('server source not in this checkout');
      final m = RegExp(r'MAX_EXPIRY_YEARS\s*=\s*(\d+)').firstMatch(f.readAsStringSync());
      expect(m, isNotNull);
      expect(int.parse(m!.group(1)!), maxExpiryYears);
    });

    const licence = DocSpec(key: 'dl', name: 'Driving Licence', numberLabel: 'Licence Number', needsExpiry: true,
        category: 'identity');
    final navKey = GlobalKey<NavigatorState>();

    Widget app() => MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => DriverProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: BlocProvider(
            create: (_) => AuthBloc(),
            child: MaterialApp(navigatorKey: navKey, theme: AppTheme.light, home: const Scaffold(body: Text('HOME'))),
          ),
        );

    testWidgets('a licence valid for 20 years is entered at its real expiry', (tester) async {
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final t = istToday();
      final real = DateTime(t.year + 20, t.month, t.day == 29 && t.month == 2 ? 28 : t.day);
      DocData? result;
      await _withApi(() async {
        await tester.pumpWidget(app());
        unawaited(navKey.currentState!.push<DocData>(MaterialPageRoute(builder: (_) => DocumentDetailPage(
              spec: licence,
              initial: DocData(number: 'GJ01 2026 0001', expiry: fmtDate(real), frontUrl: 'https://x/f.jpg'),
            ))).then((d) => result = d));
        await _pumpFor(tester, 600);
        await tester.ensureVisible(find.byType(DateField));
        await tester.tap(find.byType(DateField));
        await _pumpFor(tester, 500);
        final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
        expect(picker.lastDate, lastValidExpiry(), reason: 'up to the server\'s 30 years, not 15');
        expect(picker.initialDate, real, reason: 'the date on the form is kept, not pulled back');
        expect(picker.firstDate, firstValidExpiry());
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 500);
        await tester.ensureVisible(find.text('Save'));
        await tester.tap(find.text('Save'));
        await _pumpFor(tester, 600);
      });
      expect(result?.expiry, fmtDate(real));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  // ══ Bug 11: the online service and a ride while offline ═══════════════════
  group('bug 11 ride service state', () {
    final realStart = RideAlertService.startImpl;
    final realStop = RideAlertService.stopImpl;
    final realAllowed = RideAlertService.notificationsAllowedImpl;
    final fg = <MethodCall>[];
    var running = true;
    var starts = 0, stops = 0;

    setUp(() {
      fg.clear();
      running = true;
      starts = 0;
      stops = 0;
      RideAlertService.startImpl = () async { starts++; return true; };
      RideAlertService.stopImpl = () async { stops++; };
      RideAlertService.notificationsAllowedImpl = () async => true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_fgTask, (c) async {
        fg.add(c);
        return c.method == 'isRunningService' ? running : null;
      });
    });

    tearDown(() async {
      await RideAlertService.stop(); // forRide back to false
      RideAlertService.startImpl = realStart;
      RideAlertService.stopImpl = realStop;
      RideAlertService.notificationsAllowedImpl = realAllowed;
    });

    List<Object?> sentToTask() => [for (final c in fg) if (c.method == 'sendData') c.arguments];
    Map<String, dynamic>? lastNotification() {
      final u = fg.where((c) => c.method == 'updateService').toList();
      return u.isEmpty ? null : Map<String, dynamic>.from(u.last.arguments as Map);
    }

    Future<bool?> saved() => FlutterForegroundTask.getData<bool>(key: tripStateKey);

    test("the feed's busy: only when the server looked", () {
      expect(feedBusy({'rides': [], 'busy': true}), isTrue);
      expect(feedBusy({'rides': [], 'busy': true, 'backToBack': true}), isTrue);
      expect(feedBusy({'rides': []}), isFalse, reason: 'past the busy check: not busy');
      expect(feedBusy({'rides': [], 'offline': true, 'autoOffline': true}), isNull);
      expect(feedBusy({'rides': [], 'hold': true}), isNull);
      expect(feedBusy({'rides': [], 'notApproved': true}), isNull);
      expect(feedBusy({'rides': [], 'walletBlocked': true, 'reason': 'Low wallet'}), isNull);
    });

    test('an offline reply mid-ride keeps the ride rate and says offline, not "online, waiting"', () async {
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': [], 'offline': true, 'autoOffline': true}) : null;
      final h = RideAlertTaskHandler();
      h.onReceiveData(tripOnMessage);
      await _withApi(() => h.pollOnce());
      await Future<void>.delayed(Duration.zero);
      expect(h.tripActive, isTrue, reason: 'the position still goes every tick');
      expect(h.serverOffline, isTrue);
      expect(lastNotification()?['notificationContentTitle'], offlineNotificationTitle);
      expect(lastNotification()?['notificationContentText'], offlineRideNotificationText);

      // A wallet-blocked reply mid-ride has no busy either.
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': [], 'walletBlocked': true}) : null;
      await _withApi(() => h.pollOnce());
      expect(h.tripActive, isTrue);

      // Back online, past the busy check, nothing on: idle, and it says online.
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': []}) : null;
      await _withApi(() => h.pollOnce());
      await Future<void>.delayed(Duration.zero);
      expect(h.tripActive, isFalse);
      expect(h.serverOffline, isFalse);
      expect(lastNotification()?['notificationContentTitle'], onlineNotificationTitle);
    });

    test('offline with no ride: "You\'re offline", never "You\'re online"', () async {
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': [], 'offline': true}) : null;
      final h = RideAlertTaskHandler();
      await _withApi(() => h.pollOnce());
      await Future<void>.delayed(Duration.zero);
      expect(h.tripActive, isFalse);
      expect(lastNotification()?['notificationContentTitle'], offlineNotificationTitle);
      expect(lastNotification()?['notificationContentText'], offlineNotificationText);
    });

    test('the notification text: offline only replaces "You\'re online"', () {
      expect(onlineNotificationFor(offline: true, onRide: true).title, offlineNotificationTitle);
      expect(onlineNotificationFor(offline: true, onRide: true).text, offlineRideNotificationText);
      expect(onlineNotificationFor(offline: true).text, offlineNotificationText);
      expect(onlineNotificationFor(offline: true, gpsOff: true, onRide: true).title, rideGpsOffNotificationTitle,
          reason: 'location off during a ride still comes first');
      expect(onlineNotificationFor(onRide: true).title, onlineNotificationTitle, reason: 'online: as before');
    });

    test('a service started after the ride screen opened hears of the ride', () async {
      // The ride screen opened first (no service to tell then).
      final open = ValueNotifier(true);
      RideAlertService.wireApp(tripOpen: open);
      addTearDown(() => open.value = false);
      // The service starts now: the task reads the saved state in onStart…
      expect(await RideAlertService.start(), isTrue);
      expect(await saved(), isTrue);
      final h = RideAlertTaskHandler();
      await h.readSavedTripState();
      expect(h.tripActive, isTrue);
      // …and one already running is told.
      expect(sentToTask(), contains(tripOnMessage));
    });

    test('kept for a ride while offline: the ride is on, the text says offline; stop clears it', () async {
      expect(await RideAlertService.start(forRide: true), isTrue);
      expect(RideAlertService.forRide, isTrue);
      expect(RideAlertService.tripOn, isTrue);
      expect(await saved(), isTrue);
      expect(sentToTask(), [tripOnMessage]);
      final h = RideAlertTaskHandler();
      await h.readSavedTripState();
      expect(h.tripActive, isTrue);
      await RideAlertService.stop();
      expect(stops, 1);
      expect(RideAlertService.forRide, isFalse);
      // Going online later: no ride screen, nothing kept — idle until the feed says busy.
      fg.clear();
      await RideAlertService.start();
      expect(await saved(), isFalse);
      expect(sentToTask(), [tripOffMessage]);
    });

    test('no service running: nothing is sent, the state is still saved for its start', () async {
      running = false;
      await RideAlertService.start(forRide: true);
      expect(sentToTask(), isEmpty);
      expect(await saved(), isTrue);
    });

    test('reopened in the morning: set offline overnight, a ride due within the hour — the service is kept FOR the ride',
        () async {
      SharedPreferences.setMockInitialValues({
        'driver_token': 't', 'driver_online': true,
        OnlineSeen.key: DateTime.now().subtract(const Duration(hours: 9)).millisecondsSinceEpoch,
      });
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/profile')) {
          return _json({'driver': {'isOnline': false, 'autoOfflineAt': '2026-12-21T19:00:00.000Z'}});
        }
        if (_is(r, 'GET', '/rides/driver/active')) {
          return _json({'ride': {'id': 'ride-1', 'status': 'accepted',
              'departureAt': DateTime.now().add(const Duration(minutes: 40)).toUtc().toIso8601String()}});
        }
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
      expect(states.whereType<ServerOfflineState>(), hasLength(1), reason: 'told, with Go online');
      expect(bloc.isOnline, isFalse);
      expect(starts, 1, reason: 'the service runs for the ride');
      expect(RideAlertService.forRide, isTrue);
      expect(await saved(), isTrue, reason: 'its task sends the position every 4 s, not 16 s');
      await bloc.close();
    });
  });

  // ══ Hindi for every new line ══════════════════════════════════════════════
  test('Hindi for every new line, and none says "trip"', () {
    for (final l in [endingRideText, offlineNotificationTitle, offlineRideNotificationText, offlineNotificationText]) {
      expect(hiStrings[l], isNotNull, reason: l);
      expect(hiStrings[l]!.contains('ट्रिप') || hiStrings[l]!.contains('यात्रा'), isFalse, reason: l);
      expect(RegExp(r'\btrips?\b', caseSensitive: false).hasMatch(l), isFalse, reason: l);
    }
    L10n.debugSet('hi');
    addTearDown(() => L10n.debugSet('en'));
    expect(onlineNotificationFor(offline: true, onRide: true).title, 'आप ऑफ़लाइन हैं');
  });
}
