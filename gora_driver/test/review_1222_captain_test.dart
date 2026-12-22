import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/core/widgets/date_field.dart' show fmtDate;
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/logic/server_online.dart';
import 'package:gora_driver/features/home/pages/home_page.dart' show appClosedBatteryTip, showServerOfflineDialog;
import 'package:gora_driver/features/onboarding/language_pick_page.dart' show chooseLanguage;
import 'package:gora_driver/features/registration/doc_expiry_check.dart';
import 'package:gora_driver/features/registration/document_detail_page.dart';
import 'package:gora_driver/features/registration/document_upload_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/active_ride.dart';
import 'package:gora_driver/services/device_channel.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/language_sync.dart';
import 'package:gora_driver/services/location_guard.dart' show GpsWatch;
import 'package:gora_driver/services/location_ping.dart';
import 'package:gora_driver/services/online_seen.dart';
import 'package:gora_driver/services/push_service.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/ride_location_watch.dart';
import 'package:gora_driver/widgets/ride_location_banner.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Captain app — review of 2026-12-22, items 13 / 14 / 15 / 21 / 23:
//   13 a ride's location is never stopped by an online gate
//   14 set offline while the app was closed: synced on start / resume, said
//   15 location off or not allowed during a ride: a warning until fixed
//   21 registration refuses an expiry date of today or earlier
//   23 the app's language goes to the server
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;

MockClient _client() => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    });

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, _client);

List<http.Request> _sent(String method, String path) =>
    _calls.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

Map<String, dynamic> _body(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

bool _is(http.Request r, String method, String path) => r.method == method && r.url.path.endsWith(path);

http.Response _active([String? status, Map<String, dynamic> extra = const {}]) =>
    _json({'ride': status == null ? null : {'id': 'ride-1', 'status': status, ...extra}});

/// A home bloc made inside the mock HTTP zone (its handlers run in the zone
/// it was made in).
Future<HomeBloc> _homeBloc(ValueNotifier<bool> screens) => _withApi(() async => HomeBloc(rideScreens: screens));

Future<void> _wait([int ms = 300]) => Future<void>.delayed(Duration(milliseconds: ms));

const _geo = MethodChannel('flutter.baseflow.com/geolocator');
const _fgTask = MethodChannel('flutter_foreground_task/methods');

final _navKey = GlobalKey<NavigatorState>();

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(navigatorKey: _navKey, theme: AppTheme.light, routes: {...AppRoutes.routes}, home: home),
      ),
    );

Future<void> _pumpFor(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, [Size size = const Size(400, 1400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  while (tester.takeException() != null) {}
}

void main() {
  final realStart = RideAlertService.startImpl;
  final realStop = RideAlertService.stopImpl;
  final realAllowed = RideAlertService.notificationsAllowedImpl;
  final realIgnoring = BatteryOptimisation.isIgnoring;
  final realBatterySettings = BatteryOptimisation.openSettings;
  var starts = 0, stops = 0;

  setUp(() {
    _calls.clear();
    _api = (_) => null;
    starts = 0;
    stops = 0;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    DriverApiService.onUnauthorized = null;
    DriverApiService.resetUnauthorized();
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = () => MockClient((r) async => http.Response('{"error":"no network"}', 503));
    RideAlertService.startImpl = () async { starts++; return true; };
    RideAlertService.stopImpl = () async { stops++; };
    RideAlertService.notificationsAllowedImpl = () async => true;
    PushService.sentToken = null;
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_geo, (c) async {
      switch (c.method) {
        case 'isLocationServiceEnabled':
          return true;
        case 'checkPermission':
        case 'requestPermission':
          return 2; // whileInUse
        case 'getLastKnownPosition':
        case 'getCurrentPosition':
          return {
            'latitude': 23.0225, 'longitude': 72.5714, 'timestamp': DateTime.now().millisecondsSinceEpoch.toDouble(),
            'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 0.0, 'is_mocked': false,
          };
      }
      return null;
    });
    m.setMockMethodCallHandler(_fgTask, (c) async => null);
  });

  tearDown(() {
    RideAlertService.startImpl = realStart;
    RideAlertService.stopImpl = realStop;
    RideAlertService.notificationsAllowedImpl = realAllowed;
    BatteryOptimisation.isIgnoring = realIgnoring;
    BatteryOptimisation.openSettings = realBatterySettings;
    PushService.sentToken = null;
    L10n.debugSet('en');
  });

  /// A home bloc reopened with "online" saved [lastOnline] ago, the server's
  /// answers in [api], the ride screens in [screens].
  Future<(HomeBloc, List<HomeState>)> reopen(
    FutureOr<http.Response?> Function(http.Request r) api, {
    Duration lastOnline = const Duration(minutes: 5),
    ValueNotifier<bool>? screens,
    void Function(HomeBloc b, HomeState s)? onState,
  }) async {
    SharedPreferences.setMockInitialValues({
      'driver_token': 't', 'driver_online': true,
      OnlineSeen.key: DateTime.now().subtract(lastOnline).millisecondsSinceEpoch,
    });
    _api = api;
    final states = <HomeState>[];
    late HomeBloc bloc;
    await _withApi(() async {
      bloc = HomeBloc(rideScreens: screens ?? ValueNotifier(false));
      bloc.stream.listen((s) {
        states.add(s);
        onState?.call(bloc, s);
      });
      bloc.add(LoadHomeDataEvent());
      await _wait();
    });
    return (bloc, states);
  }

  // ══ Item 13: a ride's location is never stopped by an online gate ═════════
  group('item 13 ride tracking vs online gates', () {
    test('a ride in progress: at the pickup, under way, or accepted and due within the hour', () {
      final now = DateTime(2026, 12, 22, 12);
      expect(isRideInProgress({'status': 'arrived'}, now: now), isTrue);
      expect(isRideInProgress({'status': 'ongoing'}, now: now), isTrue);
      expect(isRideInProgress({'status': 'accepted'}, now: now), isTrue, reason: 'a ride for now');
      expect(isRideInProgress({'status': 'accepted', 'departureAt': now.add(const Duration(minutes: 40)).toUtc().toIso8601String()},
          now: now), isTrue);
      expect(isRideInProgress({'status': 'accepted', 'departureAt': now.add(const Duration(hours: 3)).toUtc().toIso8601String()},
          now: now), isFalse, reason: 'an advance booking for later: nothing is tracked for it');
      expect(isRideInProgress({'status': 'completed'}, now: now), isFalse);
      expect(isRideInProgress(null, now: now), isFalse);
    });

    test('the server\'s word, or null when it cannot be asked', () async {
      _api = (r) => _active('ongoing');
      expect(await _withApi(rideInProgressNow), isTrue);
      _api = (r) => _active();
      expect(await _withApi(rideInProgressNow), isFalse);
      _api = (r) => _json({'error': 'down'}, 503);
      expect(await _withApi(rideInProgressNow), isNull);
    });

    test('reopened mid-ride with documents expired: offline for new rides, the ride\'s location goes on', () async {
      final (bloc, states) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': true}});
        if (_is(r, 'GET', '/rides/driver/active')) return _active('ongoing');
        if (_is(r, 'POST', '/auth/driver/online')) {
          return _json({'error': 'Documents expired', 'code': 'DOCS_EXPIRED', 'docs': [{'type': 'rc', 'name': 'RC'}]}, 409);
        }
        return null;
      });
      expect(states.whereType<DocsExpiredState>(), hasLength(1), reason: 'the captain still hears why');
      expect(bloc.isOnline, isFalse, reason: 'no new rides');
      expect(stops, 0, reason: 'the online service carries the ride\'s location while minimised');
      expect(starts, 1, reason: 'reopened without it: started for the ride');
      await bloc.close();
    });

    test('reopened mid-ride with a low wallet: the same', () async {
      final (bloc, states) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': true}});
        if (_is(r, 'GET', '/rides/driver/active')) return _active('arrived');
        if (_is(r, 'POST', '/auth/driver/online')) {
          return _json({'error': 'Low wallet', 'code': 'LOW_WALLET', 'minWallet': 200, 'walletBalance': 20}, 409);
        }
        return null;
      });
      expect(states.whereType<OnlineGateRefusedState>(), hasLength(1));
      expect(bloc.isOnline, isFalse);
      expect(stops, 0);
      await bloc.close();
    });

    test('no ride (or only a booking for later): a gate still stops the service, as before', () async {
      for (final ride in [
        _active(),
        _active('accepted', {'departureAt': DateTime.now().add(const Duration(hours: 3)).toUtc().toIso8601String()}),
      ]) {
        starts = 0;
        stops = 0;
        final (bloc, states) = await reopen((r) {
          if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': true}});
          if (_is(r, 'GET', '/rides/driver/active')) return ride;
          if (_is(r, 'POST', '/auth/driver/online')) return _json({'error': 'x', 'code': 'DOCS_EXPIRED', 'docs': []}, 409);
          return null;
        });
        expect(states.whereType<DocsExpiredState>(), hasLength(1));
        expect(stops, 1);
        expect(starts, 0);
        await bloc.close();
      }
    });

    test('taken offline by the server mid-ride: the service is kept', () async {
      final screens = ValueNotifier(true);
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active('ongoing');
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'error': 'busy', 'code': 'ACTIVE_RIDE'}, 409);
        return null;
      };
      final states = <HomeState>[];
      final bloc = await _homeBloc(screens)..isOnline = true;
      bloc.stream.listen(states.add);
      await _withApi(() async {
        bloc.add(ServerOfflineEvent(auto: true));
        await _wait();
      });
      expect(states.whereType<ServerOfflineState>(), hasLength(1));
      expect(bloc.isOnline, isFalse);
      expect(stops, 0);
      await bloc.close();
    });

    test('offline here: a ride screen opening starts the service; the ride over, it stops and the server hears offline',
        () async {
      final screens = ValueNotifier(false);
      var ride = 'ongoing';
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return ride.isEmpty ? _active() : _active(ride);
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      };
      final bloc = await _homeBloc(screens);
      await _withApi(() async {
        screens.value = true;
        await _wait(150);
      });
      expect(bloc.isOnline, isFalse);
      expect(starts, 1, reason: 'the ride\'s location goes on while minimised');
      expect(stops, 0);
      // Back in front with the service stopped by the phone: started again.
      await _withApi(() async {
        bloc.add(ResumeCheckEvent(away: const Duration(minutes: 2)));
        await _wait(150);
      });
      expect(starts, 2);
      // Finished: the last ride screen closes, nothing in progress.
      ride = '';
      await _withApi(() async {
        screens.value = false;
        await _wait(150);
      });
      expect(stops, 1);
      expect(_sent('POST', '/auth/driver/online').map(_body).toList(), [{'isOnline': false}]);
      await bloc.close();
    });

    test('the ride screen closed but the server cannot say: kept for now', () async {
      final screens = ValueNotifier(false);
      var reachable = true;
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return reachable ? _active('ongoing') : _json({'error': 'down'}, 502);
        return null;
      };
      final bloc = await _homeBloc(screens);
      await _withApi(() async {
        screens.value = true;
        await _wait(150);
        reachable = false;
        screens.value = false;
        await _wait(150);
      });
      expect(starts, 1);
      expect(stops, 0);
      await bloc.close();
    });

    test('an advance booking\'s screen opened while offline: nothing is started', () async {
      final screens = ValueNotifier(false);
      _api = (r) => _is(r, 'GET', '/rides/driver/active')
          ? _active('accepted', {'departureAt': DateTime.now().add(const Duration(hours: 5)).toUtc().toIso8601String()})
          : null;
      final bloc = await _homeBloc(screens);
      await _withApi(() async {
        screens.value = true;
        await _wait(150);
      });
      expect(starts, 0);
      await bloc.close();
    });

    test('online: opening / closing ride screens changes nothing', () async {
      final screens = ValueNotifier(false);
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active() : null;
      final bloc = await _homeBloc(screens)..isOnline = true;
      await _withApi(() async {
        screens.value = true;
        await _wait(100);
        screens.value = false;
        await _wait(100);
      });
      expect(starts, 0);
      expect(stops, 0);
      expect(_sent('GET', '/rides/driver/active'), isEmpty);
      await bloc.close();
    });
  });

  // ══ Item 14: set offline while the app was closed ═════════════════════════
  group('item 14 server online state on start / resume', () {
    test('the profile says: online, auto-offline, cancel limit — or nothing', () {
      final now = DateTime.utc(2026, 12, 22, 20); // 01:30 on the 23rd in India
      expect(istDay(now), '2026-12-23');
      final on = ServerOnline.of({'driver': {'isOnline': true}}, now: now)!;
      expect((on.online, on.auto, on.cancelLimit), (true, false, false));
      final auto = ServerOnline.of({'driver': {'isOnline': false, 'autoOfflineAt': '2026-12-22T19:00:00.000Z'}}, now: now)!;
      expect((auto.online, auto.auto, auto.cancelLimit), (false, true, false));
      final limit = ServerOnline.of({'driver': {'isOnline': false, 'cancelBlockedDay': '2026-12-23'}}, now: now)!;
      expect((limit.online, limit.auto, limit.cancelLimit), (false, false, true));
      final yesterday = ServerOnline.of({'driver': {'isOnline': false, 'cancelBlockedDay': '2026-12-22'}}, now: now)!;
      expect(yesterday.cancelLimit, isFalse);
      expect(ServerOnline.of({'error': 'x'}), isNull);
      expect(ServerOnline.of({'driver': {}}), isNull, reason: 'no isOnline: not known');
      expect(ServerOnline.of(null), isNull);
    });

    test('reopened "online" after the server set the captain offline (app closed): offline, said, not quietly restored',
        () async {
      bool? onlineWhenShown;
      final (bloc, states) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) {
          return _json({'driver': {'isOnline': false, 'autoOfflineAt': '2026-12-22T10:00:00.000Z'}});
        }
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true, 'isOnline': false});
        return null;
      }, onState: (b, s) {
        if (s is HomeLoaded) onlineWhenShown = b.isOnline;
      });
      final said = states.whereType<ServerOfflineState>().toList();
      expect(said, hasLength(1));
      expect(said.single.message, appClosedOfflineText);
      expect(said.single.appClosed, isTrue);
      expect(bloc.isOnline, isFalse);
      expect(onlineWhenShown, isFalse, reason: 'the screen never shows "online" first');
      expect(_sent('POST', '/auth/driver/online').map(_body).toList(), [{'isOnline': false}],
          reason: 'never put back online behind the captain\'s back');
      expect(starts, 0);
      expect((await SharedPreferences.getInstance()).getBool('driver_online'), isFalse);
      await bloc.close();
    });

    test('taken offline for another reason (support, the cancel limit): said in those words', () async {
      final (b1, s1) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': false}});
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      });
      expect(s1.whereType<ServerOfflineState>().single.message, serverOfflineText);
      expect(s1.whereType<ServerOfflineState>().single.appClosed, isFalse);
      await b1.close();
      final (b2, s2) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': false, 'cancelBlockedDay': istDay()}});
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      });
      expect(s2.whereType<ServerOfflineState>().single.message, cancelLimitOfflineText);
      await b2.close();
    });

    test('the server still has the captain online: restored as before', () async {
      final (bloc, states) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) return _json({'driver': {'isOnline': true}});
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      });
      expect(states.whereType<ServerOfflineState>(), isEmpty);
      expect(bloc.isOnline, isTrue);
      expect(starts, 1);
      expect(_body(_sent('POST', '/auth/driver/online').single)['isOnline'], isTrue);
      await bloc.close();
    });

    test('back after a while away: the server\'s state is read, and an auto-offline is said', () async {
      var serverOnline = true;
      final (bloc, _) = await reopen((r) {
        if (_is(r, 'GET', '/auth/driver/profile')) {
          return _json({'driver': serverOnline ? {'isOnline': true} : {'isOnline': false, 'autoOfflineAt': '2026-12-22T10:00:00Z'}});
        }
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        return null;
      });
      expect(bloc.isOnline, isTrue);
      final states = <HomeState>[];
      bloc.stream.listen(states.add);
      final profileReads = _sent('GET', '/auth/driver/profile').length;
      // A short absence (the notification shade, a call): the server is not asked.
      await _withApi(() async {
        bloc.add(ResumeCheckEvent(away: const Duration(minutes: 1)));
        expect(bloc.checkingServer, isFalse);
        await _wait(150);
      });
      expect(_sent('GET', '/auth/driver/profile').length, profileReads);
      expect(bloc.isOnline, isTrue);
      // Away 20 minutes, killed meanwhile: the server set the captain offline.
      serverOnline = false;
      await _withApi(() async {
        bloc.add(ResumeCheckEvent(away: const Duration(minutes: 20)));
        expect(bloc.checkingServer, isTrue, reason: 'set at once: the home poller waits for it');
        await _wait();
      });
      expect(bloc.checkingServer, isFalse);
      final said = states.whereType<ServerOfflineState>().toList();
      expect(said, hasLength(1));
      expect(said.single.appClosed, isTrue);
      expect(bloc.isOnline, isFalse);
      expect(stops, 1);
      await bloc.close();
    });

    testWidgets('the dialog: why, Go online — and the battery tip only while the app is still optimised', (tester) async {
      _size(tester);
      var restricted = true, settingsOpened = 0, wentOnline = 0;
      BatteryOptimisation.isIgnoring = () async => !restricted;
      BatteryOptimisation.openSettings = () async => settingsOpened++;
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        ctx = c;
        return const Scaffold();
      })));
      unawaited(showServerOfflineDialog(ctx, appClosedOfflineText, appClosed: true, onGoOnline: () => wentOnline++));
      await tester.pumpAndSettle();
      expect(find.text(appClosedOfflineText), findsOneWidget);
      expect(find.byKey(const ValueKey('server_offline_battery_tip')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('server_offline_battery')));
      await tester.pumpAndSettle();
      expect(settingsOpened, 1);
      expect(find.byKey(const ValueKey('server_offline_dialog')), findsOneWidget, reason: 'Go online is still at hand');
      await tester.tap(find.byKey(const ValueKey('server_offline_go')));
      await tester.pumpAndSettle();
      expect(wentOnline, 1);
      expect(find.byKey(const ValueKey('server_offline_dialog')), findsNothing);

      // Battery optimisation already off: no tip.
      restricted = false;
      unawaited(showServerOfflineDialog(ctx, appClosedOfflineText, appClosed: true, onGoOnline: () {}));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('server_offline_battery_tip')), findsNothing);
      expect(find.byKey(const ValueKey('server_offline_battery')), findsNothing);
      Navigator.of(ctx).pop();
      await tester.pumpAndSettle();

      // Another reason: no tip either.
      restricted = true;
      unawaited(showServerOfflineDialog(ctx, serverOfflineText, onGoOnline: () {}));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('server_offline_battery_tip')), findsNothing);
      Navigator.of(ctx).pop();
      await tester.pumpAndSettle();
    });

    testWidgets('the dialog in Hindi at 320 px', (tester) async {
      _size(tester, const Size(320, 640));
      L10n.debugSet('hi');
      BatteryOptimisation.isIgnoring = () async => false;
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
        ctx = c;
        return const Scaffold();
      })));
      unawaited(showServerOfflineDialog(ctx, appClosedOfflineText.tr, appClosed: true, onGoOnline: () {}));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(appClosedBatteryTip.tr), findsOneWidget);
      expect(find.text('Battery settings'.tr), findsOneWidget);
      expect(find.text('Go online'.tr), findsOneWidget);
    });
  });

  // ══ Item 15: location off / not allowed during a ride ═════════════════════
  group('item 15 location during a ride', () {
    test('watched only while a ride screen is open: location off, permission off, fixed', () async {
      var on = false;
      var perm = LocationPermission.whileInUse;
      RideLocationWatch.isEnabled = () async => on;
      RideLocationWatch.permission = () async => perm;
      await RideLocationWatch.check();
      expect(RideLocationWatch.problem.value, isNull, reason: 'no ride screen: nothing watched');
      RideLocationWatch.start();
      await _wait(10);
      expect(RideLocationWatch.problem.value, RideLocationProblem.gpsOff);
      on = true;
      perm = LocationPermission.denied;
      await RideLocationWatch.check();
      expect(RideLocationWatch.problem.value, RideLocationProblem.permissionOff);
      perm = LocationPermission.deniedForever;
      await RideLocationWatch.check();
      expect(RideLocationWatch.problem.value, RideLocationProblem.permissionOff);
      perm = LocationPermission.whileInUse;
      await RideLocationWatch.check();
      expect(RideLocationWatch.problem.value, isNull, reason: 'fixed: the warning goes');
      // Two ride screens for a moment (one replacing the other).
      RideLocationWatch.start();
      on = false;
      await RideLocationWatch.check();
      RideLocationWatch.stop();
      expect(RideLocationWatch.watching, isTrue);
      expect(RideLocationWatch.problem.value, RideLocationProblem.gpsOff);
      RideLocationWatch.stop();
      expect(RideLocationWatch.watching, isFalse);
      expect(RideLocationWatch.problem.value, isNull, reason: 'ride over: no warning');
    });

    test('the location switch is followed as it changes', () async {
      final ctrl = StreamController<ServiceStatus>();
      var on = true;
      RideLocationWatch.statusStream = () => ctrl.stream;
      RideLocationWatch.isEnabled = () async => on;
      RideLocationWatch.start();
      await _wait(10);
      expect(RideLocationWatch.problem.value, isNull);
      ctrl.add(ServiceStatus.disabled);
      await _wait(10);
      expect(RideLocationWatch.problem.value, RideLocationProblem.gpsOff);
      ctrl.add(ServiceStatus.enabled);
      await _wait(10);
      expect(RideLocationWatch.problem.value, isNull);
      RideLocationWatch.stop();
      await ctrl.close();
    });

    test('the button: location settings for GPS off, the permission asked again when not allowed', () async {
      var settings = 0, asks = 0;
      var on = false;
      var perm = LocationPermission.whileInUse;
      RideLocationWatch.isEnabled = () async => on;
      RideLocationWatch.permission = () async => perm;
      RideLocationWatch.openLocationSettings = () async => settings++;
      RideLocationWatch.askPermission = () async {
        asks++;
        perm = LocationPermission.whileInUse;
      };
      RideLocationWatch.start();
      await _wait(10);
      await RideLocationWatch.fix();
      expect((settings, asks), (1, 0));
      on = true;
      perm = LocationPermission.denied;
      await RideLocationWatch.check();
      await RideLocationWatch.fix();
      expect((settings, asks), (1, 1));
      expect(RideLocationWatch.problem.value, isNull, reason: 'allowed: looked again at once');
      RideLocationWatch.stop();
    });

    test('minimised during a ride, the notification is about the rider', () {
      expect(onlineNotificationFor(gpsOff: true, onRide: true).title, rideGpsOffNotificationTitle);
      expect(onlineNotificationFor(gpsOff: true, onRide: true).text, rideGpsOffNotificationText);
      expect(onlineNotificationFor(gpsOff: true).text, gpsOffNotificationText, reason: 'off a ride: as before');
      expect(onlineNotificationFor(onRide: true).title, onlineNotificationTitle);
    });

    testWidgets('the ride screen: a warning that stays until location is back', (tester) async {
      var on = false;
      var settings = 0;
      RideLocationWatch.isEnabled = () async => on;
      RideLocationWatch.openLocationSettings = () async => settings++;
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'));
      expect(find.byKey(const ValueKey('ride_location_banner')), findsOneWidget);
      expect(find.text(rideGpsOffTitle), findsOneWidget);
      expect(find.text(rideGpsOffText), findsOneWidget);
      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('ride_location_fix')));
        await tester.pump();
      });
      expect(settings, 1);
      expect(find.byKey(const ValueKey('ride_location_banner')), findsOneWidget, reason: 'still off: it stays');
      // Location back on: the ride screen's next look clears it.
      on = true;
      await shell.act(() async {
        await tester.pump(const Duration(seconds: 6));
        await tester.pump();
      });
      expect(find.byKey(const ValueKey('ride_location_banner')), findsNothing);
      await shell.teardown(tester);
      expect(RideLocationWatch.watching, isFalse);
    });

    testWidgets('permission taken away: its own words and button; Hindi at 320 px', (tester) async {
      L10n.debugSet('hi');
      RideLocationWatch.permission = () async => LocationPermission.deniedForever;
      await shell.openScreen(tester, onRide: shell.ride(status: 'arrived'), size: shell.kSmall);
      expect(find.text(rideLocationDeniedTitle.tr), findsOneWidget);
      expect(find.text(rideLocationDeniedFix.tr), findsOneWidget);
      expect(tester.takeException(), isNull);
      await shell.teardown(tester);
    });
  });

  // ══ Item 21: registration refuses an expired document ═════════════════════
  group('item 21 expiry date at registration', () {
    test('today or earlier (India\'s day) is refused; tomorrow is the first taken', () {
      final now = DateTime.utc(2026, 12, 22, 20); // 01:30 on the 23rd in India
      expect(istToday(now), DateTime(2026, 12, 23));
      expect(firstValidExpiry(now), DateTime(2026, 12, 24));
      expect(expiryTooEarly(DateTime(2026, 12, 22), now: now), isTrue);
      expect(expiryTooEarly(DateTime(2026, 12, 23), now: now), isTrue, reason: 'today');
      expect(expiryTooEarly(DateTime(2026, 12, 24), now: now), isFalse);
      expect(expiryTooEarly(null, now: now), isFalse);
      expect(storedExpiryTooEarly('23-12-2026', now: now), isTrue);
      expect(storedExpiryTooEarly('2026-12-23', now: now), isTrue);
      expect(storedExpiryTooEarly('24-12-2026', now: now), isFalse);
      expect(storedExpiryTooEarly('', now: now), isFalse);
    });

    test('the server\'s DOC_EXPIRED_DATE in the captain\'s words', () {
      final one = {
        'error': 'Vehicle Insurance: the expiry date 22-12-2026 is today or already past.',
        'code': 'DOC_EXPIRED_DATE',
        'docs': [{'type': 'insurance', 'name': 'Vehicle Insurance', 'expiryDate': '22-12-2026'}],
        'missing': ['insurance'],
      };
      expect(isDocExpiredDateRefusal(one), isTrue);
      expect(isDocExpiredDateRefusal({'code': 'DOCS_EXPIRED'}), isFalse);
      expect(docExpiredDateTypes(one), ['insurance']);
      expect(docExpiredDateText(one),
          'Vehicle Insurance: the expiry date is today or already past. Upload the renewed document with its new expiry date.');
      final two = {
        'code': 'DOC_EXPIRED_DATE',
        'docs': [{'type': 'insurance', 'name': 'Vehicle Insurance'}, {'type': 'permit', 'name': 'Permit'}],
      };
      expect(docExpiredDateText(two), contains('Vehicle Insurance, Permit'));
      // No names in the reply: the form's own names.
      final bare = {'code': 'DOC_EXPIRED_DATE', 'missing': ['insurance']};
      expect(docExpiredDateTypes(bare), ['insurance']);
      expect(docExpiredDateText(bare, nameOf: (t) => t == 'insurance' ? 'Vehicle Insurance' : t), startsWith('Vehicle Insurance:'));
      expect(docExpiredDateText({'code': 'DOC_EXPIRED_DATE'}), expiryTooEarlyText);
      L10n.debugSet('hi');
      expect(docExpiredDateText(one), contains('एक्सपायरी'));
      expect(docExpiredDateText(one), isNot(contains('Upload the renewed')));
    });

    const insurance = DocSpec(key: 'insurance', name: 'Vehicle Insurance', numberLabel: 'Insurance Number',
        needsBack: true, needsExpiry: true, category: 'vehicle');

    testWidgets('the document form: an expiry of today is refused before anything is sent; tomorrow is taken',
        (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('HOME'))));
        DocData? result;
        Future<void> open(String expiry) async {
          unawaited(_navKey.currentState!.push<DocData>(MaterialPageRoute(builder: (_) => DocumentDetailPage(
                spec: insurance,
                initial: DocData(number: 'POL-1', expiry: expiry, frontUrl: 'https://x/f.jpg', backUrl: 'https://x/b.jpg'),
              ))).then((d) => result = d));
          await _pumpFor(tester, 600);
        }

        await open(fmtDate(istToday()));
        await tester.tap(find.text('Save'));
        await _pumpFor(tester, 300);
        expect(find.text(expiryTooEarlyText), findsOneWidget);
        expect(find.byType(DocumentDetailPage), findsOneWidget, reason: 'not saved');
        expect(result, isNull);
        _navKey.currentState!.pop();
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
        await _pumpFor(tester, 600);

        await open(fmtDate(firstValidExpiry()));
        await tester.tap(find.text('Save'));
        await _pumpFor(tester, 600);
        expect(find.byType(DocumentDetailPage), findsNothing);
        expect(result?.expiry, fmtDate(firstValidExpiry()));
        await _teardown(tester);
      }, _client);
    });

    testWidgets('a document without an expiry is not affected', (tester) async {
      _size(tester);
      const pan = DocSpec(key: 'pan', name: 'PAN Card', numberLabel: 'PAN Number', category: 'identity');
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('HOME'))));
        DocData? result;
        unawaited(_navKey.currentState!.push<DocData>(MaterialPageRoute(builder: (_) => DocumentDetailPage(
              spec: pan, initial: DocData(number: 'ABCDE1234F', frontUrl: 'https://x/pan.jpg'),
            ))).then((d) => result = d));
        await _pumpFor(tester, 600);
        await tester.tap(find.text('Save'));
        await _pumpFor(tester, 600);
        expect(result?.number, 'ABCDE1234F');
        await _teardown(tester);
      }, _client);
    });

    Future<void> uploadPage(WidgetTester tester, String expiry) async {
      await tester.pumpWidget(_app(const DocumentUploadPage()));
      await _pumpFor(tester);
      await tester.tap(find.text('Vehicle Insurance'));
      await _pumpFor(tester);
      _navKey.currentState!.pop(DocData(number: 'POL-1', expiry: expiry, frontUrl: 'https://x/f.jpg', backUrl: 'https://x/b.jpg'));
      await _pumpFor(tester);
      expect(find.text('Uploaded'), findsOneWidget);
    }

    final docTypes = _json({'documents': [
      {'key': 'insurance', 'name': 'Vehicle Insurance', 'numberLabel': 'Insurance Number', 'needsBack': true,
        'needsExpiry': true, 'required': true, 'category': 'vehicle'},
    ]});

    testWidgets('submit: a date that has passed since it was picked is refused here, named, to be filled in again',
        (tester) async {
      _size(tester);
      _api = (r) {
        if (_is(r, 'GET', '/document-types')) return docTypes;
        if (_is(r, 'POST', '/register/documents')) return _json({'success': true, 'registrationStep': 'submitted'});
        return null;
      };
      await http.runWithClient(() async {
        await uploadPage(tester, fmtDate(istToday()));
        await tester.tap(find.text('Submit documents'));
        await _pumpFor(tester);
        expect(_sent('POST', '/register/documents'), isEmpty, reason: 'nothing sent');
        expect(find.textContaining('Vehicle Insurance: the expiry date is today or already past'), findsOneWidget);
        expect(find.text('Uploaded'), findsNothing, reason: 'the document is to be filled in again');
        expect(find.text('Complete all required documents to continue'), findsOneWidget);
        await _teardown(tester);
      }, _client);
    });

    testWidgets('submit: the server\'s DOC_EXPIRED_DATE is told clearly, and that document opened up again',
        (tester) async {
      _size(tester);
      _api = (r) {
        if (_is(r, 'GET', '/document-types')) return docTypes;
        if (_is(r, 'POST', '/register/documents')) {
          return _json({
            'error': 'Vehicle Insurance: the expiry date 01-01-2027 is today or already past. Upload the renewed document with its new expiry date.',
            'code': 'DOC_EXPIRED_DATE',
            'docs': [{'type': 'insurance', 'name': 'Vehicle Insurance', 'expiryDate': '01-01-2027'}],
            'missing': ['insurance'],
          }, 400);
        }
        return null;
      };
      await http.runWithClient(() async {
        await uploadPage(tester, fmtDate(firstValidExpiry()));
        // The reply is read in Hindi.
        L10n.debugSet('hi');
        await tester.tap(find.text('Submit documents'));
        await _pumpFor(tester);
        expect(_sent('POST', '/register/documents'), hasLength(1));
        final shown = docExpiredDateText({'docs': [{'type': 'insurance', 'name': 'Vehicle Insurance'}]});
        expect(find.text(shown), findsOneWidget, reason: 'in the captain\'s language, not the server\'s English');
        expect(find.text('Uploaded'.tr), findsNothing);
        await _teardown(tester);
      }, _client);
    });
  });

  // ══ Item 23: the app's language to the server ═════════════════════════════
  group('item 23 app language', () {
    test('the push token goes with the app\'s language', () async {
      _api = (r) => _json({'success': true});
      await _withApi(() => DriverApiService.saveFcmToken('tok-1'));
      L10n.debugSet('gu');
      await _withApi(() => DriverApiService.saveFcmToken('tok-1'));
      L10n.debugSet('raj');
      await _withApi(() => DriverApiService.saveFcmToken('tok-1'));
      expect(_sent('POST', '/auth/driver/fcm-token').map(_body).toList(), [
        {'token': 'tok-1', 'language': 'en'},
        {'token': 'tok-1', 'language': 'gu'},
        {'token': 'tok-1', 'language': 'raj'},
      ]);
    });

    test('a language change is sent alone (signed in only, once per change)', () async {
      _api = (r) => _is(r, 'POST', '/auth/driver/fcm-token') ? _json({'success': true, 'language': 'hi'}) : null;
      await _withApi(() async {
        await chooseLanguage('hi');
        await _wait(50);
        await chooseLanguage('hi'); // the same again: nothing new
        await _wait(50);
      });
      expect(_sent('POST', '/auth/driver/fcm-token').map(_body).toList(), [{'language': 'hi'}]);

      // Signed out (the first-run picker): nothing sent.
      _calls.clear();
      L10n.debugSet('en');
      await DriverApiService.clearToken();
      SharedPreferences.setMockInitialValues({});
      await _withApi(() async {
        await chooseLanguage('hi');
        await _wait(50);
      });
      expect(_sent('POST', '/auth/driver/fcm-token'), isEmpty);
    });

    test('not taken (an older server, no connection): silent — the token goes again with it next time', () async {
      PushService.sentToken = 'tok-1';
      _api = (r) => _json({'error': 'Token is required'}, 400);
      expect(await _withApi(() => LanguageSync.send('hi')), isFalse);
      await _withApi(() => LanguageSync.changed('hi'));
      expect(PushService.sentToken, isNull);
      PushService.sentToken = 'tok-1';
      _api = (r) => _json({'success': true, 'language': 'hi'});
      await _withApi(() => LanguageSync.changed('hi'));
      expect(PushService.sentToken, 'tok-1', reason: 'taken: nothing to resend');
      expect(await LanguageSync.send('xx'), isFalse, reason: 'not one of the app\'s languages');
    });
  });

  // ══ Follow-up: every location ping carries the fix's accuracy ═════════════
  // The server leaves fixes worse than 50 m out of a round trip's extra km —
  // only when the app says how good the fix is.
  group('location ping accuracy', () {
    Position fix({double accuracy = 5}) => Position(
        latitude: 23.0225, longitude: 72.5714, timestamp: DateTime.now(), accuracy: accuracy, altitude: 0,
        altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0, isMocked: false);
    List<Map<String, dynamic>> pings() => _sent('POST', '/auth/driver/location').map(_body).toList();

    setUp(() {
      resetLocationThrottle();
      _api = (r) => _is(r, 'POST', '/auth/driver/location') ? _json({'success': true}) : null;
    });

    test('known: sent in metres; unknown (0, negative, NaN, infinite, none): left out', () {
      expect(DriverApiService.pingAccuracy(12.5), 12.5);
      for (final a in [null, 0.0, -3.0, double.nan, double.infinity]) {
        expect(DriverApiService.pingAccuracy(a), isNull, reason: '$a');
      }
    });

    test('the foreground pings (home, ride screen, a request): the fix\'s accuracy goes with it', () async {
      await _withApi(() => pushFreshLocation(fix(accuracy: 12.5)));
      resetLocationThrottle();
      await _withApi(() => sendLocationNow(fix(accuracy: 80)));
      expect(pings(), [
        {'lat': 23.0225, 'lng': 72.5714, 'mocked': false, 'accuracy': 12.5},
        {'lat': 23.0225, 'lng': 72.5714, 'mocked': false, 'accuracy': 80},
      ]);
    });

    test('an accuracy the phone does not know is not sent', () async {
      for (final a in [0.0, double.nan, double.infinity]) {
        resetLocationThrottle();
        await _withApi(() => pushFreshLocation(fix(accuracy: a)));
      }
      expect(pings(), hasLength(3));
      for (final b in pings()) {
        expect(b.containsKey('accuracy'), isFalse);
        expect(b, {'lat': 23.0225, 'lng': 72.5714, 'mocked': false});
      }
    });

    test('the online service\'s ping (minimised, during a ride): the fix\'s accuracy too', () async {
      final realEnabled = GpsWatch.isEnabled;
      addTearDown(() => GpsWatch.isEnabled = realEnabled);
      GpsWatch.isEnabled = () async => true;
      await _withApi(() => RideAlertTaskHandler().locateOnce());
      expect(pings().single['accuracy'], 5.0, reason: 'the position the plugin gave (accuracy 5 m)');
    });
  });

  // ══ Strings ═══════════════════════════════════════════════════════════════
  test('every new line has Hindi, placeholders survive, and none says "trip"', () {
    const lines = [
      appClosedOfflineText, appClosedBatteryTip, 'Battery settings',
      rideGpsOffTitle, rideGpsOffText, rideLocationDeniedTitle, rideLocationDeniedText, rideGpsOffFix, rideLocationDeniedFix,
      rideGpsOffNotificationTitle, rideGpsOffNotificationText,
      expiryTooEarlyText,
      '{name}: the expiry date is today or already past. Upload the renewed document with its new expiry date.',
      'These documents have already expired: {names}. Upload the renewed documents with their new expiry dates.',
    ];
    for (final en in lines) {
      expect(hiStrings[en], isNotNull, reason: 'no Hindi for "$en"');
      expect(en.toLowerCase(), isNot(contains('trip')));
      for (final p in RegExp(r'\{\w+\}').allMatches(en)) {
        expect(hiStrings[en], contains(p.group(0)), reason: 'placeholder lost in "$en"');
      }
    }
  });
}
