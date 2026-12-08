import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/account_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/earnings/pages/earnings_page.dart';
import 'package:gora_driver/features/history/pages/history_page.dart';
import 'package:gora_driver/features/history/pages/trip_detail_page.dart';
import 'package:gora_driver/features/home/logic/home_map_feed.dart';
import 'package:gora_driver/features/home/logic/home_sounds.dart';
import 'package:gora_driver/features/home/logic/peak_areas.dart';
import 'package:gora_driver/features/home/logic/ride_check.dart';
import 'package:gora_driver/features/home/logic/screen_awake.dart';
import 'package:gora_driver/features/home/logic/zone_border.dart';
import 'package:gora_driver/features/home/logic/zone_map.dart';
import 'package:gora_driver/features/home/pages/account_host_page.dart';
import 'package:gora_driver/features/home/pages/home_page.dart';
import 'package:gora_driver/features/home/pages/map_placeholder.dart';
import 'package:gora_driver/features/home/widgets/ride_check_sheet.dart';
import 'package:gora_driver/features/ride/pages/emergency_actions_page.dart';
import 'package:gora_driver/features/ride/widgets/map_styles.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/features/wallet/pages/wallet_page.dart';
import 'package:gora_driver/l10n/hi_account.dart';
import 'package:gora_driver/l10n/hi_home.dart';
import 'package:gora_driver/l10n/hi_reg.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/widgets/online_bubble.dart';

// ─────────────────────────────────────────────────────────────────────────────
// v1.8 driver home: GO / offline chimes, 2-tab nav (Home + Rides) with Account
// on the avatar, the "Can I get rides?" check, SOS while online, the zone
// border + out-of-zone banner, peak areas, island taps, the screen kept on
// while online and the floating bubble in the background.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final calls = <http.Request>[];
bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => calls.where((r) => _is(r, method, pathEnd)).toList();

// The driver stands here (Ahmedabad) unless a test moves them.
const _here = LatLng(23.0225, 72.5714);
List<Map<String, double>> _square(LatLng c, double d) => [
      {'lat': c.latitude - d, 'lng': c.longitude - d},
      {'lat': c.latitude - d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude - d},
    ];

// Per-test server state.
late Map<String, dynamic> profile;
late num wallet;
late Map<String, dynamic> zoneMapRes;
late Map<String, dynamic> peakRes;
late List<Map<String, dynamic>> history;
late http.Response? Function(http.Request) extra;
// Per-test phone state.
late bool gpsOn;
late int permission; // 0 denied, 1 deniedForever, 2 whileInUse, 3 always
late LatLng position;

final played = <String>[];
final wakes = <bool>[];
final bubble = <String>[];
var bubbleGranted = true;

MockClient _client() => MockClient((req) async {
      calls.add(req);
      final e = extra(req);
      if (e != null) return e;
      final p = req.url.path;
      if (p.endsWith('/auth/driver/profile')) return _json({'driver': profile});
      if (p.endsWith('/auth/driver/wallet')) return _json({'balance': wallet, 'transactions': []});
      if (p.endsWith('/rides/driver/summary')) {
        return _json({'today': 356, 'week': 1900, 'todayRides': 2, 'totalRides': 812, 'todayDistance': 23});
      }
      if (p.endsWith('/rides/driver/active')) return _json({'ride': null});
      if (p.endsWith('/rides/driver/pending')) return _json({'rides': []});
      if (p.endsWith('/rides/driver/history')) return _json({'rides': history, 'hasMore': false});
      if (p.endsWith('/auth/driver/zone-map')) return _json(zoneMapRes);
      if (p.endsWith('/auth/driver/peak-areas')) return _json(peakRes);
      if (p.endsWith('/driver-config')) return _json({'walletBlockEnabled': true, 'maxNegativeWallet': 500});
      if (p.endsWith('/health')) return _json({'ok': true, 'db': 'up', 'ms': 2});
      if (_is(req, 'POST', '/auth/driver/online')) {
        final on = (jsonDecode(req.body) as Map)['isOnline'] == true;
        return _json({'success': true, 'isOnline': on});
      }
      return _json({});
    });

Future<T> _api<T>(Future<T> Function() body) => http.runWithClient(body, _client);

Map<String, Object?> _posMap(LatLng p) => {
      'latitude': p.latitude,
      'longitude': p.longitude,
      'timestamp': DateTime.now().millisecondsSinceEpoch.toDouble(),
      'accuracy': 5.0,
      'altitude': 0.0,
      'heading': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
    };

void _phone(WidgetTester tester, [Size size = const Size(420, 900)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home, {DriverProvider? dp, ThemeData? theme}) => MultiProvider(
      providers: [
        if (dp != null) ChangeNotifierProvider.value(value: dp) else ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          theme: theme ?? AppTheme.light,
          routes: {
            ...AppRoutes.routes,
            '/documents': (_) => const Scaffold(body: Text('DOCUMENTS PAGE')),
            '/zone': (_) => const Scaffold(body: Text('ZONE PAGE')),
            '/admin-chat': (_) => const Scaffold(body: Text('SUPPORT PAGE')),
            '/notifications': (_) => const Scaffold(body: Text('NOTIFICATIONS PAGE')),
            '/preferences': (_) => const Scaffold(body: Text('PREFS PAGE')),
            '/on-ride': (_) => const Scaffold(body: Text('RIDE PAGE')),
          },
          home: home,
        ),
      ),
    );

/// Home with a loaded profile, inside the mocked API.
Future<DriverProvider> _home(WidgetTester tester, {Size size = const Size(420, 900)}) async {
  _phone(tester, size);
  final dp = DriverProvider();
  await dp.loadProfile();
  await tester.pumpWidget(_app(const HomePage(), dp: dp));
  await _pumpFor(tester, 1200);
  return dp;
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  while (tester.takeException() != null) {}
}

Future<void> _goOnline(WidgetTester tester) async {
  await tester.tap(find.text('GO'));
  await _pumpFor(tester, 1200);
}

void main() {
  testWidgets('Rides tab: the embedded rides list has no back arrow', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (ctx) => TextButton(
      onPressed: () => Navigator.push(ctx, MaterialPageRoute(builder: (_) => const Scaffold(body: HistoryPage(embedded: true)))),
      child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byIcon(Icons.arrow_back), findsNothing);
    expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    while (tester.takeException() != null) {}
  });

  test('bubble window is sized in physical pixels (76 dp x device ratio)', () {
    expect(OnlineBubbleController.windowPx(2.625), 200);
    expect(OnlineBubbleController.windowPx(1), 76);
    expect(OnlineBubbleController.windowPx(0), 76);
  });

  setUp(() {
    calls.clear();
    played.clear();
    wakes.clear();
    bubble.clear();
    bubbleGranted = true;
    extra = (_) => null;
    profile = {
      '_id': 'd1', 'name': 'Suresh', 'status': 'approved', 'zoneId': 'z1', 'zoneName': 'Ahmedabad',
      'documents': [{'type': 'dl', 'status': 'verified'}],
      'dispatchStats': {'offers': 10, 'accepts': 8},
      'rating': 4.8,
    };
    wallet = 500;
    zoneMapRes = {
      'zone': {'id': 'z1', 'name': 'Ahmedabad', 'polygon': _square(_here, 0.05)},
      'zoneMissing': false, 'zoneName': 'Ahmedabad',
      'neighbours': [{'id': 'z2', 'name': 'Gandhinagar', 'polygon': _square(const LatLng(23.2156, 72.6369), 0.04)}],
      'refreshSec': 180,
    };
    peakRes = {'window': 'none', 'cells': [], 'cellM': 500};
    history = [];
    gpsOn = true;
    permission = 3;
    position = _here;
    SharedPreferences.setMockInitialValues({'driver_token': 't', 'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (c) async {
      switch (c.method) {
        case 'isLocationServiceEnabled':
          return gpsOn;
        case 'checkPermission':
        case 'requestPermission':
          return permission;
        case 'getLastKnownPosition':
        case 'getCurrentPosition':
          return gpsOn ? _posMap(position) : null;
      }
      return null;
    });
    for (final ch in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global']) {
      m.setMockMethodCallHandler(MethodChannel(ch), (c) async => null);
    }
    m.setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'),
        (c) async => throw PlatformException(code: 'unavailable'));
    RideAlertService.startImpl = () async => true;
    RideAlertService.stopImpl = () async {};
    HomeSounds.playImpl = (a) async => played.add(a);
    ScreenAwake.reset();
    ScreenAwake.setImpl = (on) async => wakes.add(on);
    OnlineBubbleController.reset();
    OnlineBubbleController.supported = () => true;
    OnlineBubbleController.isGranted = () async => bubbleGranted;
    OnlineBubbleController.requestPermission = () async {
      bubble.add('request');
      return true;
    };
    OnlineBubbleController.showImpl = () async => bubble.add('show');
    OnlineBubbleController.closeImpl = () async => bubble.add('close');
    L10n.debugSet('en');
  });

  // ── 1. Sounds ─────────────────────────────────────────────────────────────
  group('online / offline chimes', () {
    testWidgets('GO plays go_online.wav once online; Go offline plays go_offline.wav', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(played, isEmpty, reason: 'no chime just for opening home');
        await _goOnline(tester);
        expect(find.text("You're online"), findsOneWidget);
        expect(played, [HomeSounds.online]);
        await tester.tap(find.text('Go offline'));
        await _pumpFor(tester, 800);
        expect(find.text("You're offline"), findsOneWidget);
        expect(played, [HomeSounds.online, HomeSounds.offline]);
        expect(HomeSounds.online, 'sounds/go_online.wav');
        expect(HomeSounds.offline, 'sounds/go_offline.wav');
        await _teardown(tester);
      });
    });

    testWidgets('a refused GO (account on hold) plays nothing', (tester) async {
      extra = (r) => _is(r, 'POST', '/auth/driver/online')
          ? _json({'error': 'On hold', 'accountHold': true, 'holdKind': 'manual'}, 403)
          : null;
      await _api(() async {
        await _home(tester);
        await _goOnline(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(played, isEmpty);
        await _teardown(tester);
      });
    });

    test('the real player never throws', () async {
      HomeSounds.playImpl = (_) async => throw Exception('no audio');
      await HomeSounds.playOnline();
    });
  });

  // ── 2. Ride preferences card shows the chosen services ───────────────────
  group('ride preferences card', () {
    String subtitle(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('home_prefs_subtitle'))).data!;

    testWidgets('shows the active service, not the old "Rental, outstation…" text', (tester) async {
      profile['activeService'] = 'outstation';
      await _api(() async {
        await _home(tester);
        expect(subtitle(tester), 'Now: Outstation');
        expect(find.textContaining('Rental, outstation'), findsNothing);
        await _teardown(tester);
      });
    });

    testWidgets('several services (1.6.5) are all named; Taxi barred and none on → asks to choose; Hindi reads right', (tester) async {
      profile['activeServices'] = ['taxi', 'rental'];
      await _api(() async {
        await _home(tester);
        expect(subtitle(tester), 'Now: Taxi / Cab, Rental');
        await _teardown(tester);
      });
      profile.remove('activeServices');
      profile['allowTaxi'] = false;
      await _api(() async {
        await _home(tester);
        expect(subtitle(tester), 'Choose your services');
        await _teardown(tester);
      });
      profile.remove('allowTaxi');
      L10n.debugSet('hi');
      profile['activeService'] = 'taxi';
      await _api(() async {
        await _home(tester);
        expect(subtitle(tester), 'अभी: टैक्सी / कैब');
        await _teardown(tester);
      });
    });
  });

  // ── Active ride under home ───────────────────────────────────────────────
  // Home stays alive under a ride screen (one splash route, see app.dart), so
  // its active-ride check must neither stack a second ride screen nor leave a
  // stale "Ride in progress" banner after the ride is cancelled.
  group('active ride resumer', () {
    final active = {'id': 'r1', 'status': 'accepted', 'service': 'taxi', 'riderName': 'Meera',
      'pickupAddress': 'Sardarpura', 'dropAddress': 'Fort', 'fare': 210};
    late Map<String, dynamic>? ride;
    setUp(() {
      HomePage.resetRideResume();
      RideShell.debugSetOpen(0);
      ride = active;
      extra = (r) => r.url.path.endsWith('/rides/driver/active') ? _json({'ride': ride}) : null;
    });
    tearDown(() => RideShell.debugSetOpen(0));

    testWidgets('no ride screen open: the active ride opens once on launch', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(find.text('RIDE PAGE'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('ride already on screen (accepted from the request page): no second copy', (tester) async {
      RideShell.debugSetOpen(1);
      await _api(() async {
        await _home(tester);
        await _pumpFor(tester, 11000); // past the 10 s re-check
        expect(find.text('RIDE PAGE'), findsNothing);
        await _teardown(tester);
      });
    });

    testWidgets('ride cancelled: the banner goes as soon as the ride screen closes', (tester) async {
      RideShell.debugSetOpen(1);
      await _api(() async {
        await _home(tester);
        expect(find.text('Ride in progress — tap to resume'), findsOneWidget);
        ride = null; // cancelled on the server
        RideShell.debugSetOpen(0); // the ride screen closed
        await _pumpFor(tester, 800);
        expect(find.text('Ride in progress — tap to resume'), findsNothing);
        await _teardown(tester);
      });
    });
  });

  // ── 4. Two tabs, Account on the avatar, Rides tab ────────────────────────
  group('navigation', () {
    testWidgets('bottom nav: Home + Rides only; Earnings and Account are not tabs', (tester) async {
      await _api(() async {
        await _home(tester);
        final nav = tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar));
        expect(nav.items.map((i) => i.label), ['Home', 'Rides']);
        expect(find.byType(AccountPage), findsNothing, reason: 'Account is no longer built as a tab');
        expect(find.byType(EarningsPage), findsNothing);
        await _teardown(tester);
      });
    });

    testWidgets('the avatar opens Account (with a back button); back returns home', (tester) async {
      await _api(() async {
        await _home(tester);
        await tester.tap(find.byKey(const ValueKey('home_avatar')));
        await _pumpFor(tester, 800);
        expect(find.byType(AccountHostPage), findsOneWidget);
        expect(find.byType(AccountPage), findsOneWidget);
        expect(find.text('Earnings'), findsWidgets, reason: 'Account links to Earnings');
        await tester.tap(find.byKey(const ValueKey('account_back')));
        await _pumpFor(tester, 800);
        expect(find.byType(AccountHostPage), findsNothing);
        expect(find.text('GO'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('Rides tab: the rides list under a "Check if I can get rides" button; back → Home', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(find.byType(HistoryPage), findsNothing, reason: 'built on first visit');
        await tester.tap(find.text('Rides'));
        await _pumpFor(tester, 800);
        expect(find.byType(HistoryPage), findsOneWidget);
        expect(find.byKey(const ValueKey('rides_check_button')), findsOneWidget);
        expect(find.text('Check if I can get rides'), findsOneWidget);
        final btn = tester.getRect(find.byKey(const ValueKey('rides_check_button')));
        final list = tester.getRect(find.byType(HistoryPage));
        expect(btn.bottom, lessThanOrEqualTo(list.top + 1), reason: 'the button is at the top of the tab');
        final historyCalls = _sent('GET', '/rides/driver/history').length;
        // Leaving and coming back loads the list again (a ride finished since shows).
        await tester.tap(find.text('Home'));
        await _pumpFor(tester, 400);
        await tester.tap(find.text('Rides'));
        await _pumpFor(tester, 800);
        expect(_sent('GET', '/rides/driver/history').length, greaterThan(historyCalls));
        await _teardown(tester);
      });
    });
  });

  // ── 4. The "Can I get rides?" check ──────────────────────────────────────
  group('ride check (pure steps)', () {
    test('internet: up and quick, slow, or down', () {
      expect(internetCheck(const HealthResult(true, 120)).state, CheckState.pass);
      expect(internetCheck(const HealthResult(true, 120)).detail, 'Connected · 120 ms');
      final slow = internetCheck(const HealthResult(true, 4200));
      expect(slow.state, CheckState.fail);
      expect(slow.detail, 'Internet is slow (4.2 s) — ride requests may come late');
      expect(internetCheck(const HealthResult(false, 8000)).fix, CheckFix.retry);
    });

    test('location: blocked, not allowed, GPS off, while-in-use (warn), always', () {
      expect(locationCheck(const LocationState(true, LocationPermission.deniedForever)).fix, CheckFix.appSettings);
      expect(locationCheck(const LocationState(true, LocationPermission.denied)).fix, CheckFix.allowLocation);
      final off = locationCheck(const LocationState(false, LocationPermission.always));
      expect(off.state, CheckState.fail);
      expect(off.fix, CheckFix.locationSettings);
      expect(locationCheck(const LocationState(true, LocationPermission.whileInUse)).state, CheckState.warn);
      expect(locationCheck(const LocationState(true, LocationPermission.always)).state, CheckState.pass);
    });

    test('online: offline → Go online; server says offline; busy / cooldown are warnings', () {
      expect(onlineCheck(online: false).fix, CheckFix.goOnline);
      expect(onlineCheck(online: true, feedBlockKind: 'offline').state, CheckState.fail);
      expect(onlineCheck(online: true, feedBlockKind: 'busy').state, CheckState.warn);
      expect(onlineCheck(online: true).state, CheckState.pass);
    });

    test('documents / face from the profile', () {
      expect(documentsCheck({'status': 'approved'}).state, CheckState.pass);
      expect(documentsCheck({'status': 'pending'}).fix, CheckFix.documents);
      final rej = documentsCheck({'status': 'pending', 'documents': [{'type': 'rc', 'status': 'rejected'}]});
      expect(rej.state, CheckState.fail);
      expect(rej.detail, 'RC was rejected — upload it again');
      expect(documentsCheck({'status': 'approved', 'hold': {'kind': 'manual', 'message': 'Held by admin'}}).detail, 'Held by admin');
      expect(documentsCheck(null).fix, CheckFix.retry);
      expect(faceCheck({'status': 'approved'}).state, CheckState.pass);
      expect(faceCheck({'faceVerificationRequired': true}).fix, CheckFix.face);
    });

    test('wallet against the admin block limit', () {
      const rule = WalletRule(maxNegative: 500);
      expect(walletCheck(540, rule).state, CheckState.pass);
      expect(walletCheck(540, rule).detail, '₹540 balance');
      final neg = walletCheck(-42, rule);
      expect(neg.state, CheckState.warn, reason: 'cash paused, online rides still come');
      expect(neg.fix, CheckFix.topUp);
      final blocked = walletCheck(-650, rule);
      expect(blocked.state, CheckState.fail);
      expect(blocked.detail, 'Wallet −₹650 is below the −₹500 limit — no ride requests until you top up');
      expect(walletCheck(-650, const WalletRule(blockEnabled: false)).state, CheckState.warn);
      expect(WalletRule.fromApi({'walletBlockEnabled': true, 'maxNegativeWallet': 200}).maxNegative, 200);
      expect(walletCheck(null, rule).fix, CheckFix.retry);
    });

    test('zone: inside own, in another zone, outside every zone, no zone', () {
      final m = ZoneMapData.fromApi(zoneMapRes)!;
      expect(zoneCheck(status: zoneStatusAt(_here, m), map: m).state, CheckState.pass);
      final other = zoneCheck(status: zoneStatusAt(const LatLng(23.2156, 72.6369), m), map: m);
      expect(other.detail, "You're in Gandhinagar — your zone is Ahmedabad");
      expect(other.fix, CheckFix.myZone);
      final out = zoneCheck(status: zoneStatusAt(const LatLng(19.07, 72.87), m), map: m);
      expect(out.detail, 'Ride service not available here — move into your zone');
      expect(out.fix, CheckFix.showMap);
      expect(zoneCheck(status: ZoneStatus.unknown, map: const ZoneMapData()).fix, CheckFix.myZone);
      expect(zoneCheck(status: ZoneStatus.unknown, map: const ZoneMapData(zoneMissing: true)).fix, CheckFix.support);
      expect(zoneCheck(status: ZoneStatus.unknown, map: null).fix, CheckFix.retry);
    });
  });

  group('ride check (animated sheet)', () {
    RideCheckEnv env({
      bool internet = true,
      bool gps = true,
      bool online = true,
      double? balance = 500,
      LatLng at = _here,
    }) {
      final m = ZoneMapData.fromApi(zoneMapRes)!;
      return RideCheckEnv(
        health: () async => HealthResult(internet, 90),
        location: () async => LocationState(gps, LocationPermission.always),
        isOnline: () => online,
        feedBlockKind: () => null,
        profile: () async => {'status': 'approved'},
        walletBalance: () => balance,
        walletRule: () async => const WalletRule(),
        zone: () async => (status: zoneStatusAt(at, m), map: m, hasPosition: true),
      );
    }

    Future<void> open(WidgetTester tester, RideCheckEnv e, {RideCheckActions actions = const RideCheckActions()}) async {
      _phone(tester, const Size(420, 1100));
      await tester.pumpWidget(_app(Scaffold(body: Builder(builder: (ctx) => Center(
        child: ElevatedButton(onPressed: () => showRideCheck(ctx, env: e, actions: actions), child: const Text('open')),
      )))));
      await tester.tap(find.text('open'));
      await tester.pump();
    }

    Finder inStep(String id, Finder f) => find.descendant(of: find.byKey(ValueKey('check_step_$id')), matching: f);

    testWidgets('ticks animate in one step at a time, ending "All good"', (tester) async {
      await open(tester, env());
      await tester.pump(const Duration(milliseconds: 100));
      expect(inStep('internet', find.byType(CircularProgressIndicator)), findsOneWidget, reason: 'first step running');
      expect(inStep('zone', find.text('7')), findsOneWidget, reason: 'later steps still pending (numbered)');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 100));
      expect(inStep('internet', find.byKey(const ValueKey('tick'))), findsOneWidget);
      expect(inStep('location', find.byType(CircularProgressIndicator)), findsOneWidget, reason: 'next step running');
      await _pumpFor(tester, 4000);
      for (final id in rideCheckSteps) {
        expect(inStep(id, find.byKey(const ValueKey('tick'))), findsOneWidget, reason: id);
      }
      expect(find.text("All good — you'll get rides"), findsOneWidget);
      expect(find.text('Inside Ahmedabad'), findsOneWidget);
      expect(find.byKey(const ValueKey('ride_check_again')), findsOneWidget);
    });

    testWidgets('failures show ✗ with the fix, and the verdict lists what to fix', (tester) async {
      await open(tester, env(gps: false, online: false, balance: -800, at: const LatLng(19.07, 72.87)));
      await _pumpFor(tester, 5000);
      expect(inStep('internet', find.byKey(const ValueKey('tick'))), findsOneWidget);
      for (final id in ['location', 'online', 'wallet', 'zone']) {
        expect(inStep(id, find.byKey(const ValueKey('cross'))), findsOneWidget, reason: id);
      }
      expect(inStep('location', find.text('Turn on location')), findsOneWidget);
      expect(inStep('online', find.text('Go online')), findsOneWidget);
      expect(inStep('wallet', find.text('Top up')), findsOneWidget);
      expect(inStep('zone', find.text('Show map')), findsOneWidget);
      expect(find.text('Ride service not available here — move into your zone'), findsOneWidget);
      expect(find.text('Fix 4 things to get rides'), findsOneWidget);
      expect(find.text("All good — you'll get rides"), findsNothing);
    });

    testWidgets('a fix button closes the sheet and runs the action', (tester) async {
      var topUps = 0;
      await open(tester, env(balance: -800), actions: RideCheckActions(topUp: () => topUps++));
      await _pumpFor(tester, 5000);
      expect(find.text('Fix 1 thing to get rides'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('check_fix_topUp')));
      await _pumpFor(tester, 600);
      expect(topUps, 1);
      expect(find.byKey(const ValueKey('ride_check_sheet')), findsNothing);
    });

    testWidgets('Rides tab button runs the real check (API + phone); "Go online" from it goes online', (tester) async {
      await _api(() async {
        await _home(tester, size: const Size(420, 1100));
        await tester.tap(find.text('Rides'));
        await _pumpFor(tester, 600);
        await tester.tap(find.byKey(const ValueKey('rides_check_button')));
        await _pumpFor(tester, 5000);
        expect(_sent('GET', '/health'), isNotEmpty, reason: 'a real round trip to /api/health');
        expect(_sent('GET', '/driver-config'), isNotEmpty, reason: 'wallet against the admin limit');
        expect(find.textContaining('Connected · '), findsOneWidget);
        expect(find.text('GPS on · allowed all the time'), findsOneWidget);
        expect(find.text('Inside Ahmedabad'), findsOneWidget);
        expect(find.text('₹500 balance'), findsOneWidget);
        expect(find.text('Fix 1 thing to get rides'), findsOneWidget, reason: 'only: offline');
        await tester.tap(find.byKey(const ValueKey('check_fix_goOnline')));
        await _pumpFor(tester, 1500);
        expect(find.text("You're online"), findsOneWidget);
        expect(find.byType(HistoryPage), findsNothing, reason: 'back on the Home tab');
        expect(played, [HomeSounds.online]);
        await _teardown(tester);
      });
    });

    testWidgets('home: the "Ride check" chip opens the same check', (tester) async {
      await _api(() async {
        await _home(tester, size: const Size(420, 1100));
        await tester.tap(find.byKey(const ValueKey('home_ride_check_chip')));
        await _pumpFor(tester, 600);
        expect(find.byKey(const ValueKey('ride_check_sheet')), findsOneWidget);
        expect(find.text('Can I get rides?'), findsOneWidget);
        await _pumpFor(tester, 4000);
        await _teardown(tester);
      });
    });
  });

  // ── 5. SOS ────────────────────────────────────────────────────────────────
  testWidgets('SOS: only while online, beside (not over) GO and the island; opens emergency actions', (tester) async {
    await _api(() async {
      await _home(tester);
      expect(find.byKey(const ValueKey('home_sos')), findsNothing, reason: 'offline: no SOS');
      await _goOnline(tester);
      final sos = find.byKey(const ValueKey('home_sos'));
      expect(sos, findsOneWidget);
      final r = tester.getRect(sos);
      final island = tester.getRect(find.byKey(const ValueKey('driver_island')));
      expect(r.overlaps(island), isFalse);
      expect(r.bottom, lessThan(tester.getRect(find.text("You're online")).top), reason: 'above the status sheet');
      // Off a ride it asks first (opening the emergency screen alerts the
      // safety team at once): Cancel opens nothing.
      await tester.tap(sos);
      await _pumpFor(tester, 600);
      expect(find.byKey(const ValueKey('home_sos_confirm')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _pumpFor(tester, 600);
      expect(find.byType(EmergencyActionsPage), findsNothing);
      await tester.tap(sos);
      await _pumpFor(tester, 600);
      await tester.tap(find.byKey(const ValueKey('home_sos_send')));
      await _pumpFor(tester, 800);
      expect(find.byType(EmergencyActionsPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(EmergencyActionsPage))).pop();
      await _pumpFor(tester, 600);
      await tester.tap(find.text('Go offline'));
      await _pumpFor(tester, 800);
      expect(find.byKey(const ValueKey('home_sos')), findsNothing);
      await _teardown(tester);
    });
  });

  // ── 6. Zone border + out-of-zone banner ──────────────────────────────────
  group('zone map', () {
    test('point in polygon (same rule as the server)', () {
      final poly = [for (final p in _square(_here, 0.05)) LatLng(p['lat']!, p['lng']!)];
      expect(pointInPolygon(_here, poly), isTrue);
      expect(pointInPolygon(const LatLng(23.0225, 72.70), poly), isFalse);
      expect(pointInPolygon(_here, poly.take(2).toList()), isFalse);
    });

    test('the feed: fetched around the driver, status from polygon + position, refetched on schedule', () async {
      var fetches = 0;
      double? lastLat;
      final feed = HomeMapFeed(
        zoneMapApi: ({lat, lng}) async {
          fetches++;
          lastLat = lat;
          return zoneMapRes;
        },
        peakApi: () async => peakRes,
      );
      TestWidgetsFlutterBinding.ensureInitialized();
      feed.start();
      await Future<void>.delayed(Duration.zero);
      expect(fetches, 1);
      expect(feed.zoneStatus, ZoneStatus.unknown, reason: 'no position yet');
      feed.setPosition(const LatLng(19.07, 72.87));
      await Future<void>.delayed(Duration.zero);
      expect(fetches, 2, reason: 'the first fix fetches the zones around the driver');
      expect(lastLat, 19.07);
      expect(feed.zoneStatus.isOutside, isTrue);
      feed.setPosition(_here);
      expect(feed.zoneStatus.where, ZoneWhere.ownZone);
      feed.setPosition(const LatLng(23.2156, 72.6369));
      expect(feed.zoneStatus.where, ZoneWhere.otherZone);
      expect(feed.zoneStatus.here?.name, 'Gandhinagar');
      feed.dispose();
    });

    testWidgets('outside every active zone: amber banner offline, red warning online', (tester) async {
      position = const LatLng(23.30, 72.20); // inside no zone
      await _api(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('out_of_zone_banner')), findsOneWidget);
        expect(find.text('Ride service not available here — move into your zone'), findsOneWidget);
        expect(find.text("You're online, but no ride requests come outside the service zones."), findsNothing);
        await _goOnline(tester);
        expect(find.text("You're online, but no ride requests come outside the service zones."), findsOneWidget);
        expect(find.byKey(const ValueKey('online_outside_zone')), findsOneWidget, reason: 'a clear warning on going online');
        final banner = tester.widget<Material>(find.byKey(const ValueKey('out_of_zone_banner')));
        expect(banner.color, isNot(Colors.white));
        await _teardown(tester);
      });
    });

    testWidgets('dark mode: the night basemap; light mode: the plain Google map', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(tester.widget<GoogleMap>(find.byType(GoogleMap)).style, isNull);
        await _teardown(tester);
        final dp = DriverProvider();
        await dp.loadProfile();
        await tester.pumpWidget(_app(const HomePage(), dp: dp, theme: AppTheme.dark));
        await _pumpFor(tester, 1200);
        expect(tester.widget<GoogleMap>(find.byType(GoogleMap)).style, kMapStyleNight);
        await _teardown(tester);
      });
    });

    testWidgets('inside the zone: no banner; the own border and the neighbour are drawn', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('out_of_zone_banner')), findsNothing);
        final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
        // Jagged border lines, no fill.
        expect(map.polygons, isEmpty);
        expect(map.polylines.map((p) => p.polylineId.value).toSet(), {'zone_own', 'zone_z2'});
        final own = map.polylines.firstWhere((p) => p.polylineId.value == 'zone_own');
        final next = map.polylines.firstWhere((p) => p.polylineId.value == 'zone_z2');
        expect(own.points.length, greaterThan(zigzagMinTeeth), reason: 'the 4 corners became teeth');
        expect(own.points.first, own.points.last, reason: 'a closed ring');
        expect(own.width, greaterThan(next.width), reason: 'own zone strong, neighbours lighter');
        expect(_sent('GET', '/auth/driver/zone-map').any((r) => r.url.queryParameters['lat'] != null), isTrue,
            reason: 'fetched around the driver');
        await _teardown(tester);
      });
    });

    testWidgets('an admin edit to the zone shows on the next fetch (resume)', (tester) async {
      await _api(() async {
        await _home(tester);
        // The zone moved away from the driver.
        zoneMapRes = {...zoneMapRes, 'zone': {'id': 'z1', 'name': 'Ahmedabad', 'polygon': _square(const LatLng(23.4, 72.9), 0.05)}, 'neighbours': []};
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('out_of_zone_banner')), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ── 7. Peak areas ─────────────────────────────────────────────────────────
  group('peak areas', () {
    testWidgets('drawn from the API as orange glow circles, with the legend', (tester) async {
      peakRes = {
        'window': 'live', 'cellM': 500,
        'cells': [
          {'lat': 23.03, 'lng': 72.58, 'count': 6, 'intensity': 1, 'radiusM': 300},
          {'lat': 23.01, 'lng': 72.55, 'count': 3, 'intensity': 0.5, 'radiusM': 238},
        ],
      };
      await _api(() async {
        await _home(tester);
        final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
        expect(map.circles, hasLength(6), reason: 'three nested circles per cell');
        final halo0 = map.circles.firstWhere((c) => c.circleId.value == 'peak_0_halo');
        final halo1 = map.circles.firstWhere((c) => c.circleId.value == 'peak_1_halo');
        expect(halo0.center, const LatLng(23.03, 72.58));
        expect(halo0.radius, 300);
        expect(halo0.fillColor.a, greaterThan(halo1.fillColor.a), reason: 'busier = stronger');
        expect(halo0.fillColor.r, closeTo(const Color(0xFFFF7603).r, 0.01), reason: 'orange');
        expect(find.byKey(const ValueKey('peak_legend')), findsOneWidget);
        expect(find.text('Peak areas'), findsOneWidget);
        expect(find.text('Most bookings, last hour'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('none → no circles and no legend', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(tester.widget<GoogleMap>(find.byType(GoogleMap)).circles, isEmpty);
        expect(find.byKey(const ValueKey('peak_legend')), findsNothing);
        await _teardown(tester);
      });
    });

    test('parsing keeps intensity in 0..1 and skips junk', () {
      final p = PeakAreas.fromApi({'window': 'week', 'cells': [
        {'lat': 23.0, 'lng': 72.0, 'count': 2, 'intensity': 3, 'radiusM': 200},
        {'lat': 'x'},
      ]})!;
      expect(p.cells, hasLength(1));
      expect(p.cells.single.intensity, 1.0);
      expect(PeakAreas.fromApi({'error': 'x'}), isNull);
      expect(peakCircles(p), hasLength(3));
    });
  });

  // ── 3. Map follows the driver ─────────────────────────────────────────────
  group('map follow', () {
    testWidgets('touching the map stops following; ~8 s idle re-centres; the button re-centres at once', (tester) async {
      final f = MapFollow();
      addTearDown(f.dispose);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: RecenterButton(follow: f)))));
      expect(f.following, isTrue);
      f.touchStart();
      await tester.pump();
      expect(f.following, isFalse);
      f.touchEnd();
      await tester.pump(const Duration(seconds: 7));
      expect(f.following, isFalse, reason: 'still within the idle wait');
      await tester.pump(const Duration(seconds: 2));
      expect(f.following, isTrue);
      expect(f.recenters, 1);
      f.touchStart();
      f.touchEnd();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('map_recenter')));
      await tester.pump();
      expect(f.following, isTrue);
      expect(f.recenters, 2);
      await tester.pump(const Duration(seconds: 10));
      expect(f.recenters, 2, reason: 'the idle timer was cancelled');
    });

    testWidgets('home: a finger on the map shows the re-centre button', (tester) async {
      await _api(() async {
        await _home(tester);
        final btn = find.byKey(const ValueKey('map_recenter'));
        double scale() => tester.widget<AnimatedScale>(find.ancestor(of: btn, matching: find.byType(AnimatedScale))).scale;
        expect(scale(), 0);
        final g = await tester.startGesture(tester.getCenter(find.byType(MapPlaceholder)));
        await tester.pump(const Duration(milliseconds: 300));
        await g.up();
        await tester.pump(const Duration(milliseconds: 300));
        expect(scale(), 1);
        await tester.pump(const Duration(seconds: 9));
        expect(scale(), 0, reason: 're-centred by itself after the idle wait');
        await _teardown(tester);
      });
    });
  });

  // ── 8. Dynamic Island taps ────────────────────────────────────────────────
  group('island taps', () {
    Future<void> openIsland(WidgetTester tester) async {
      await tester.tap(find.text('Today'));
      await _pumpFor(tester, 900);
      expect(find.byKey(const ValueKey('island_expanded')), findsOneWidget);
    }

    Future<void> back(WidgetTester tester, Type page) async {
      Navigator.of(tester.element(find.byType(page))).pop();
      await _pumpFor(tester, 800);
    }

    testWidgets('earnings, rides, wallet, last ride, acceptance each go somewhere', (tester) async {
      history = [
        {'_id': 'r9', 'status': 'completed', 'driverEarning': 164, 'totalFare': 200, 'riderName': 'Asha',
          'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar', 'service': 'taxi',
          'completedAt': DateTime.now().toUtc().toIso8601String(), 'createdAt': DateTime.now().toUtc().toIso8601String()},
      ];
      await _api(() async {
        await _home(tester, size: const Size(900, 1000));
        // Today's earnings → Earnings.
        await openIsland(tester);
        await tester.tap(find.byKey(const ValueKey('island_today')));
        await _pumpFor(tester, 900);
        expect(find.byType(EarningsPage), findsOneWidget);
        await back(tester, EarningsPage);
        expect(find.byKey(const ValueKey('island_expanded')), findsNothing, reason: 'the island closed on the way');
        // "2 rides" → the Rides tab.
        await openIsland(tester);
        await tester.tap(find.byKey(const ValueKey('island_rides')));
        await _pumpFor(tester, 900);
        expect(find.byType(HistoryPage), findsOneWidget);
        await tester.tap(find.text('Home'));
        await _pumpFor(tester, 500);
        // Wallet pill → Wallet.
        await openIsland(tester);
        await tester.tap(find.byKey(const ValueKey('island_stat_wallet')));
        await _pumpFor(tester, 900);
        expect(find.byType(WalletPage), findsOneWidget);
        await back(tester, WalletPage);
        // Last ride → that ride's detail.
        await openIsland(tester);
        expect(find.text('₹164'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('island_stat_last')));
        await _pumpFor(tester, 900);
        expect(find.byType(TripDetailPage), findsOneWidget);
        expect(find.textContaining('Asha'), findsWidgets);
        await back(tester, TripDetailPage);
        // Acceptance → a short explainer.
        await openIsland(tester);
        await tester.tap(find.byKey(const ValueKey('island_stat_accept')));
        await _pumpFor(tester, 900);
        expect(find.byKey(const ValueKey('island_explainer_accept')), findsOneWidget);
        expect(find.text('Acceptance rate: 80%'), findsOneWidget);
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 600);
        // Top up → the top-up sheet's flow (here: a tap is taken).
        await _teardown(tester);
      });
    });

    testWidgets('the capsule shows a green dot while online', (tester) async {
      await _api(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('island_online_dot')), findsNothing);
        await _goOnline(tester);
        expect(find.byKey(const ValueKey('island_online_dot')), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ── 22. Screen kept on + floating bubble ──────────────────────────────────
  group('screen on while online, bubble in the background', () {
    test('wanted: online or on a ride, and the app in front', () {
      expect(ScreenAwake.wanted(online: true, onRide: false, lifecycle: AppLifecycleState.resumed), isTrue);
      expect(ScreenAwake.wanted(online: false, onRide: true, lifecycle: AppLifecycleState.resumed), isTrue);
      expect(ScreenAwake.wanted(online: false, onRide: false, lifecycle: AppLifecycleState.resumed), isFalse);
      expect(ScreenAwake.wanted(online: true, onRide: false, lifecycle: AppLifecycleState.paused), isFalse);
      expect(OnlineBubbleController.wanted(online: true, lifecycle: AppLifecycleState.paused), isTrue);
      expect(OnlineBubbleController.wanted(online: true, lifecycle: AppLifecycleState.resumed), isFalse);
      expect(OnlineBubbleController.wanted(online: false, lifecycle: AppLifecycleState.paused), isFalse);
    });

    testWidgets('wake lock follows online + foreground; the bubble floats only online in the background', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'bg_location_disclosure_seen': true,
        'battery_opt_asked': true, 'online_bubble_asked': true});
      await _api(() async {
        await _home(tester);
        expect(bubble, ['close'], reason: 'a bubble left from an earlier run is taken down');
        bubble.clear();
        expect(wakes.where((w) => w), isEmpty, reason: 'offline: the screen may sleep');
        await _goOnline(tester);
        expect(wakes.last, isTrue, reason: 'online: keep the screen on');
        // Minimised while online.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFor(tester, 300);
        expect(wakes.last, isFalse, reason: 'background: released');
        expect(bubble, ['show']);
        // Back in front.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 300);
        expect(wakes.last, isTrue);
        expect(bubble, ['show', 'close']);
        // Offline: released, and no bubble when minimised.
        await tester.tap(find.text('Go offline'));
        await _pumpFor(tester, 800);
        expect(wakes.last, isFalse);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFor(tester, 300);
        expect(bubble, ['show', 'close'], reason: 'offline: no bubble');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 300);
        await _teardown(tester);
      });
    });

    testWidgets('no "display over other apps" permission: no bubble, no error', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      bubbleGranted = false;
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'bg_location_disclosure_seen': true,
        'battery_opt_asked': true, 'online_bubble_asked': true});
      await _api(() async {
        await _home(tester);
        bubble.clear();
        await _goOnline(tester);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFor(tester, 300);
        expect(bubble, isEmpty);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 300);
        await _teardown(tester);
      });
    });

    testWidgets('first time online: the bubble is explained, then Android is asked — once', (tester) async {
      bubbleGranted = false;
      await _api(() async {
        await _home(tester);
        bubble.clear();
        await _goOnline(tester);
        expect(find.byKey(const ValueKey('bubble_explainer')), findsOneWidget);
        expect(find.text('Show the Gora Captain bubble?'), findsOneWidget);
        await tester.tap(find.text('Allow'));
        await _pumpFor(tester, 600);
        expect(bubble, ['request']);
        await tester.tap(find.text('Go offline'));
        await _pumpFor(tester, 800);
        await _goOnline(tester);
        expect(find.byKey(const ValueKey('bubble_explainer')), findsNothing, reason: 'asked once');
        await _teardown(tester);
      });
      final prefs = await tester.runAsync(SharedPreferences.getInstance);
      expect(prefs!.getBool(OnlineBubbleController.askedKey), isTrue);
    });

    testWidgets('"Not now": nothing is requested', (tester) async {
      bubbleGranted = false;
      await _api(() async {
        await _home(tester);
        bubble.clear();
        await _goOnline(tester);
        await tester.tap(find.text('Not now'));
        await _pumpFor(tester, 600);
        expect(bubble, isEmpty);
        await _teardown(tester);
      });
    });

    testWidgets('the bubble: round logo with a green dot; tap opens the app', (tester) async {
      var taps = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: OnlineBubble(onTap: () => taps++)))));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('online_bubble')));
      expect(taps, 1);
    });

    test('the online notification says so and says a tap opens the app', () {
      expect(onlineNotificationTitle, "You're online");
      expect(onlineNotificationText, startsWith('Tap to open Gora Captain'));
      expect(hiHome[onlineNotificationText], isNotNull);
    });
  });

  // ── Language ──────────────────────────────────────────────────────────────
  group('Hindi', () {
    test('every hiHome key agrees with hiCore, and nothing says "trip"', () {
      for (final e in hiHome.entries) {
        if (hiCore.containsKey(e.key)) expect(hiCore[e.key], e.value, reason: e.key);
        expect(e.key.toLowerCase().contains('trip'), isFalse, reason: e.key);
        // Placeholders survive translation.
        for (final m in RegExp(r'\{(\w+)\}').allMatches(e.key)) {
          expect(e.value, contains('{${m.group(1)}}'), reason: e.key);
        }
      }
    });

    test('a key shared with another area has the same Hindi there', () {
      final others = {'hiRide': hiRide, 'hiAccount': hiAccount, 'hiReg': hiReg};
      for (final e in hiHome.entries) {
        others.forEach((name, m) {
          if (m.containsKey(e.key)) expect(m[e.key], e.value, reason: '"${e.key}" differs in $name');
        });
      }
    });

    testWidgets('the upcoming-ride chip on home reads right in Hindi (scheduledWhen, not a stripped English prefix)',
        (tester) async {
      addTearDown(() => L10n.debugSet('en'));
      final now = DateTime.now();
      final at = DateTime(now.year, now.month, now.day + 1, 9, 5);
      extra = (r) => r.url.path.endsWith('/rides/driver/active')
          ? _json({'ride': {
              'id': 'up1', '_id': 'up1', 'status': 'accepted', 'service': 'taxi', 'riderName': 'Asha',
              'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar', 'fare': 200, 'totalFare': 200,
              'scheduledAt': at.toUtc().toIso8601String(),
            }})
          : null;
      L10n.debugSet('hi');
      await _api(() async {
        await _home(tester);
        expect(find.text('आने वाली राइड · कल, 9:05 AM'), findsOneWidget);
        expect(find.textContaining('Scheduled for'), findsNothing);
        expect(find.textContaining('के लिए बुक'), findsNothing, reason: 'no "Scheduled for" left in the chip');
        await _teardown(tester);
      });
      L10n.debugSet('en');
      await _api(() async {
        await _home(tester);
        expect(find.text('Upcoming ride · Tomorrow, 9:05 AM'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('home in Hindi', (tester) async {
      addTearDown(() => L10n.debugSet('en'));
      L10n.debugSet('hi');
      await _api(() async {
        await _home(tester);
        expect(find.text('आप ऑफ़लाइन हैं'), findsOneWidget);
        expect(find.text('राइड्स'), findsOneWidget, reason: 'the Rides tab');
        expect(find.text('राइड चेक'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });
}
