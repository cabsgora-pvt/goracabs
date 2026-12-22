import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/documents_page.dart' show DocumentsPage;
import 'package:gora_driver/features/account/pages/help_center_page.dart' show HelpCenterPage;
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/pages/home_page.dart' show HomePage;
import 'package:gora_driver/features/onboarding/language_pick_page.dart' show FirstRunLanguage;
import 'package:gora_driver/features/onboarding/onboarding_page.dart' show OnboardingPage;
import 'package:gora_driver/features/registration/kyc_pending_page.dart' show KycPendingPage;
import 'package:gora_driver/features/splash/splash_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/active_ride.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/online_seen.dart';
import 'package:gora_driver/services/push_open.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/session.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Captain app — review of 2026-12-22, bugs 2 and 3:
//   2 a push tapped with the app closed (Documents, Help Center) waits for
//     home and opens on top of it: no dead splash left under home, never over
//     onboarding / KYC pending, forgotten on sign-out; with home up, at once
//   3 a booking accepted for later is not "a ride in progress": it does not
//     block Go offline / Logout / Log out everywhere, nor restore "online";
//     a ride due within the hour, at the pickup or under way still does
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

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Pumps [app], and takes it down after the test even when the test fails:
/// a tree left mounted keeps Session.navigatorKey, and the plain tests'
/// sign-outs would then navigate in it.
Future<void> _mount(WidgetTester tester, Widget app) async {
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    while (tester.takeException() != null) {}
  });
  await tester.pumpWidget(app);
}

/// Waits for a HomeBloc's handlers to finish (real time: plain tests).
Future<void> _settle(HomeBloc b) async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (!b.toggling.value) break;
  }
  await Future<void>.delayed(const Duration(milliseconds: 30));
}

Future<void> _wait([int ms = 300]) => Future<void>.delayed(Duration(milliseconds: ms));

// ── Bug 2 helpers ────────────────────────────────────────────────────────────

/// Stands in for HomePage with exactly its push contract (home_page.dart):
/// PushOpen.homeReady(this) after its first frame, homeGone(this) on dispose.
class _Home extends StatefulWidget {
  const _Home();
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) PushOpen.homeReady(this);
    });
  }

  @override
  void dispose() {
    PushOpen.homeGone(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('home'));
}

final _standIns = <String, WidgetBuilder>{
  HomePage.route: (_) => const _Home(),
  DocumentsPage.route: (_) => const Scaffold(body: Text('documents')),
  HelpCenterPage.route: (_) => const Scaffold(body: Text('help centre')),
  KycPendingPage.route: (_) => const Scaffold(body: Text('kyc pending')),
  OnboardingPage.route: (_) => const Scaffold(body: Text('onboarding')),
  Session.loginRoute: (_) => const Scaffold(body: Text('login')),
};

/// The app's navigator as lib/app/app.dart builds it: the real SplashPage,
/// alone at the bottom, on Session.navigatorKey (where pushes open).
Widget _coldApp() => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          navigatorKey: Session.navigatorKey,
          theme: AppTheme.light,
          initialRoute: SplashPage.route,
          onGenerateInitialRoutes: (_) => [
            MaterialPageRoute(builder: (_) => const SplashPage(), settings: const RouteSettings(name: SplashPage.route)),
          ],
          routes: _standIns,
        ),
      ),
    );

/// Home already up (the app in front, or brought back from the background).
Widget _warmApp() => MaterialApp(
      navigatorKey: Session.navigatorKey,
      theme: AppTheme.light,
      routes: {..._standIns}..remove(HomePage.route),
      home: const _Home(),
    );

Map<String, dynamic> _profile(Map<String, dynamic> driver) => {'driver': {'_id': 'd1', 'name': 'Ravi', 'phone': '9000000002', ...driver}};

const _docPush = {'type': 'doc_expiry', 'docType': 'dl', 'expiry': '2026-12-31'};
const _helpPush = {'type': 'help_request', 'helpId': 'h1'};

// ── Bug 3 helpers ────────────────────────────────────────────────────────────

String _inFromNow(Duration d) => DateTime.now().add(d).toUtc().toIso8601String();

/// GET /rides/driver/active: a ride in [status] (with its due fields), or none.
http.Response _active([String? status, Map<String, dynamic> extra = const {}]) =>
    _json({'ride': status == null ? null : {'id': 'ride-1', 'status': status, 'service': 'outstation', ...extra}});

/// Tomorrow's outstation trip, accepted tonight.
http.Response _bookingTomorrow() => _active('accepted', {'departureAt': _inFromNow(const Duration(days: 1))});

const _geo = MethodChannel('flutter.baseflow.com/geolocator');
const _fgTask = MethodChannel('flutter_foreground_task/methods');

void main() {
  final realStart = RideAlertService.startImpl;
  final realStop = RideAlertService.stopImpl;
  final realAllowed = RideAlertService.notificationsAllowedImpl;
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
    PushOpen.reset();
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
    PushOpen.reset();
    L10n.debugSet('en');
  });

  // ══ Bug 2: a push tapped with the app closed ═════════════════════════════
  group('bug 2 a tapped push waits for home', () {
    /// A cold start opened by a tap on [push]: the push is read while the
    /// splash is up (PushService.register's getInitialMessage), then the
    /// session check takes the splash to home.
    Future<void> coldStart(WidgetTester tester, Map<String, dynamic> push, String screen) async {
      _api = (r) => _is(r, 'GET', '/auth/driver/profile') ? _json(_profile({'status': 'approved'})) : null;
      await _withApi(() async {
        await _mount(tester, _coldApp());
        // Read twice before home (the initial message, and a second tap):
        // one screen, not two.
        PushOpen.open(push);
        PushOpen.open(push);
        await _pumpFor(tester, 300);
        expect(find.text(screen), findsNothing, reason: 'not over the splash: the splash replaces the top route');
        expect(find.byType(SplashPage), findsOneWidget);
        expect(PushOpen.pending, isNotNull, reason: 'waiting for home');
        // The 2 s logo, the session check, home.
        await _pumpFor(tester, 3500);
      });
      expect(find.text(screen), findsOneWidget, reason: 'opened on top of home');
      expect(PushOpen.pending, isNull);
      expect(find.byType(SplashPage, skipOffstage: false), findsNothing, reason: 'no splash left under home');
      expect(find.text('home', skipOffstage: false), findsOneWidget, reason: 'home kept under it');
      // The global Back (and a cancelled ride, a booking accepted for later)
      // goes to the first route: home, not a splash stuck on its spinner.
      final nav = Session.navigatorKey.currentState!;
      nav.popUntil((r) => r.isFirst);
      await _pumpFor(tester, 600);
      expect(find.text('home'), findsOneWidget);
      expect(find.text(screen), findsNothing);
      expect(nav.canPop(), isFalse, reason: 'home is the first route');
    }

    testWidgets('a document expiry push at a cold start: Documents on top of home', (tester) async {
      await coldStart(tester, _docPush, 'documents');
    });

    testWidgets('a Help Center push at a cold start: Help Center on top of home', (tester) async {
      await coldStart(tester, _helpPush, 'help centre');
    });

    testWidgets('with home up (app in front or in the background): opens at once, once', (tester) async {
      await _mount(tester, _warmApp());
      await tester.pump();
      PushOpen.open(_docPush);
      expect(PushOpen.pending, isNull, reason: 'nothing to wait for');
      await _pumpFor(tester, 600);
      expect(find.text('documents'), findsOneWidget);
      // Tapped again while it is open: not a second copy.
      PushOpen.open(_docPush);
      await _pumpFor(tester, 600);
      final nav = Session.navigatorKey.currentState!;
      nav.pop();
      await _pumpFor(tester, 600);
      expect(find.text('home'), findsOneWidget, reason: 'one Documents, then home');
      PushOpen.open(_helpPush);
      await _pumpFor(tester, 600);
      expect(find.text('help centre'), findsOneWidget);
      nav.popUntil((r) => r.isFirst);
      await _pumpFor(tester, 600);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('KYC pending: never opened over it, and signing out forgets it', (tester) async {
      _api = (r) => _is(r, 'GET', '/auth/driver/profile')
          ? _json(_profile({'status': 'pending', 'registrationStep': 'submitted'}))
          : null;
      await _withApi(() async {
        await _mount(tester, _coldApp());
        PushOpen.open(_docPush);
        await _pumpFor(tester, 3500);
      });
      expect(find.text('kyc pending'), findsOneWidget);
      expect(find.text('documents', skipOffstage: false), findsNothing);
      expect(PushOpen.pending, const PushTarget('route', '/documents'), reason: 'still waiting for a home');
      // The session ends on KYC pending: its clean-up.
      await tester.runAsync(Session.clearSession);
      expect(PushOpen.pending, isNull);
      // A later home (another sign-in) does not open the old tap.
      Session.navigatorKey.currentState!.pushNamedAndRemoveUntil(HomePage.route, (_) => false);
      await _pumpFor(tester, 800);
      expect(find.text('home'), findsOneWidget);
      expect(find.text('documents', skipOffstage: false), findsNothing);
    });

    testWidgets('signed out at the splash (onboarding): not opened over it', (tester) async {
      SharedPreferences.setMockInitialValues({FirstRunLanguage.key: true});
      await _withApi(() async {
        await _mount(tester, _coldApp());
        PushOpen.open(_helpPush);
        await _pumpFor(tester, 3500);
      });
      expect(find.text('onboarding'), findsOneWidget);
      expect(find.text('help centre', skipOffstage: false), findsNothing);
    });

    testWidgets('a session that expires at the splash forgets the waiting tap', (tester) async {
      _api = (r) => _is(r, 'GET', '/auth/driver/profile') ? _json(_profile({'status': 'approved'})) : null;
      await _withApi(() async {
        await _mount(tester, _coldApp());
        PushOpen.open(_docPush);
        await _pumpFor(tester, 300);
        expect(PushOpen.pending, const PushTarget('route', '/documents'));
        await tester.runAsync(Session.clearSession);
        expect(PushOpen.pending, isNull);
        await _pumpFor(tester, 3500);
      });
      expect(find.text('documents', skipOffstage: false), findsNothing);
    });
  });

  // ══ Bug 3: a booking accepted for later ══════════════════════════════════
  group('bug 3 a booking accepted for later is not a ride in progress', () {
    test('hasActiveRide: the server\'s busy rule — not just the status', () async {
      final cases = <(String, http.Response, bool)>[
        ('a ride for now, accepted', _active('accepted'), true),
        ('accepted, departs in 30 min', _active('accepted', {'departureAt': _inFromNow(const Duration(minutes: 30))}), true),
        ('accepted, scheduled in 30 min', _active('accepted', {'scheduledAt': _inFromNow(const Duration(minutes: 30))}), true),
        ('accepted, overdue', _active('accepted', {'scheduledAt': _inFromNow(const Duration(minutes: -20))}), true),
        ('at the pickup', _active('arrived'), true),
        ('under way', _active('ongoing', {'departureAt': _inFromNow(const Duration(days: 1))}), true),
        ('outstation tomorrow', _bookingTomorrow(), false),
        ('scheduled tomorrow', _active('accepted', {'scheduledAt': _inFromNow(const Duration(days: 1))}), false),
        ('hire in 3 hours', _active('accepted', {'hireStartAt': _inFromNow(const Duration(hours: 3))}), false),
        ('no ride', _active(), false),
        ('an error reply', _json({'error': 'Server error'}, 500), false),
      ];
      for (final (name, res, busy) in cases) {
        _api = (r) => _is(r, 'GET', '/rides/driver/active') ? res : null;
        expect(await _withApi(hasActiveRide), busy, reason: name);
      }
      // No connection: unknown — the server decides (409 ACTIVE_RIDE).
      expect(await hasActiveRide(), isFalse);
    });

    Future<(HomeBloc, List<HomeState>)> goOffline(http.Response? Function(http.Request) api) async {
      _api = api;
      final states = <HomeState>[];
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc()..isOnline = true;
        bloc.stream.listen(states.add);
        bloc.add(ToggleOnlineEvent(false));
        await _settle(bloc);
      });
      return (bloc, states);
    }

    test('Go offline with tomorrow\'s booking: offline, here and on the server', () async {
      final (bloc, states) = await goOffline((r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _bookingTomorrow();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      });
      expect(states.whereType<ActiveRideBlockedState>(), isEmpty);
      expect(states.whereType<OnlineStatusChanged>().single.isOnline, isFalse);
      expect(bloc.isOnline, isFalse);
      expect(_body(_sent('POST', '/auth/driver/online').single)['isOnline'], false);
      expect(stops, 1, reason: 'the online service stops');
      await bloc.close();
    });

    test('Go offline: a ride due within the hour, at the pickup or under way still blocks', () async {
      for (final (name, res) in [
        ('due in 30 min', _active('accepted', {'departureAt': _inFromNow(const Duration(minutes: 30))})),
        ('arrived', _active('arrived')),
        ('ongoing', _active('ongoing')),
      ]) {
        _calls.clear();
        stops = 0;
        final (bloc, states) = await goOffline((r) => _is(r, 'GET', '/rides/driver/active') ? res : null);
        expect(states.whereType<ActiveRideBlockedState>(), hasLength(1), reason: name);
        expect(bloc.isOnline, isTrue, reason: name);
        expect(_sent('POST', '/auth/driver/online'), isEmpty, reason: name);
        expect(stops, 0, reason: name);
        await bloc.close();
      }
    });

    test('Go offline: the server\'s 409 ACTIVE_RIDE still blocks (it knows of a ride the app does not)', () async {
      final (bloc, states) = await goOffline((r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _bookingTomorrow();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'error': 'x', 'code': 'ACTIVE_RIDE', 'rideId': 'r2'}, 409);
        return null;
      });
      expect(states.whereType<ActiveRideBlockedState>(), hasLength(1));
      expect(bloc.isOnline, isTrue);
      await bloc.close();
    });

    test('Logout with tomorrow\'s booking: signed out (offline on the server first)', () async {
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _bookingTomorrow();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      };
      expect(await _withApi(() => Session.logout()), isNull);
      expect(_body(_sent('POST', '/auth/driver/online').single)['isOnline'], false);
      expect(await DriverApiService.getToken(), isNull);
    });

    test('Logout with a ride due within the hour: refused, still signed in', () async {
      _api = (r) => _is(r, 'GET', '/rides/driver/active')
          ? _active('accepted', {'scheduledAt': _inFromNow(const Duration(minutes: 30))})
          : null;
      expect(await _withApi(() => Session.logout()), activeRideBlockText);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      expect(await DriverApiService.getToken(), 't');
    });

    test('"Log out from all devices" with tomorrow\'s booking: goes ahead; under way: refused', () async {
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _bookingTomorrow();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        if (_is(r, 'POST', '/auth/driver/logout-all')) return _json({'success': true});
        return null;
      };
      final res = await _withApi(() => Session.logoutAll());
      expect(res['success'], isTrue);
      expect(_sent('POST', '/auth/driver/logout-all'), hasLength(1));
      expect(await DriverApiService.getToken(), isNull);

      _calls.clear();
      SharedPreferences.setMockInitialValues({'driver_token': 't'});
      await DriverApiService.saveToken('t');
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active('ongoing') : null;
      final busy = await _withApi(() => Session.logoutAll());
      expect(busy, {'error': activeRideBlockText, 'code': activeRideCode});
      expect(_sent('POST', '/auth/driver/logout-all'), isEmpty);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
    });

    /// A home reopened with "online" saved 3 hours ago (too long to restore
    /// by itself), the server still listing the captain online.
    Future<(HomeBloc, List<HomeState>)> reopen(http.Response activeRide) async {
      SharedPreferences.setMockInitialValues({
        'driver_token': 't', 'driver_online': true,
        OnlineSeen.key: DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch,
      });
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/profile')) return _json(_profile({'status': 'approved', 'isOnline': true}));
        if (_is(r, 'GET', '/rides/driver/active')) return activeRide;
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      };
      final states = <HomeState>[];
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc(rideScreens: ValueNotifier(false));
        bloc.stream.listen(states.add);
        bloc.add(LoadHomeDataEvent());
        await _wait();
      });
      return (bloc, states);
    }

    test('reopened long after going online, with only tomorrow\'s booking: not put back online', () async {
      final (bloc, states) = await reopen(_bookingTomorrow());
      expect(states.whereType<OnlineRestoreExpiredState>(), hasLength(1));
      expect(bloc.isOnline, isFalse);
      expect(starts, 0);
      expect(_sent('POST', '/auth/driver/online').map(_body).toList(), [{'isOnline': false}]);
      await bloc.close();
    });

    test('control: reopened with a ride due within the hour: online restored, as before', () async {
      final (bloc, states) = await reopen(_active('accepted', {'departureAt': _inFromNow(const Duration(minutes: 30))}));
      expect(states.whereType<OnlineRestoreExpiredState>(), isEmpty);
      expect(bloc.isOnline, isTrue);
      expect(starts, greaterThanOrEqualTo(1));
      expect(_body(_sent('POST', '/auth/driver/online').first)['isOnline'], isTrue);
      await bloc.close();
    });

    test('back in front long after going online: the online service restarts for a ride in progress only', () async {
      Future<void> resume(http.Response activeRide) async {
        SharedPreferences.setMockInitialValues({
          'driver_token': 't', 'driver_online': true,
          OnlineSeen.key: DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch,
        });
        _api = (r) => _is(r, 'GET', '/rides/driver/active') ? activeRide : null;
        await _withApi(() async {
          await Session.onResumed();
          await _wait(100);
        });
      }

      await resume(_bookingTomorrow());
      expect(starts, 0, reason: 'a booking for tomorrow needs no online service');
      await resume(_active('arrived'));
      expect(starts, 1, reason: 'a ride at the pickup: its location is carried');
    });
  });
}
