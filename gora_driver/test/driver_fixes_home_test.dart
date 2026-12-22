import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, HttpDate;
import 'dart:typed_data';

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
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/auth/pages/driver_otp_page.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/logic/home_sounds.dart';
import 'package:gora_driver/features/home/logic/ride_check.dart';
import 'package:gora_driver/features/home/logic/screen_awake.dart';
import 'package:gora_driver/features/home/logic/zone_map.dart';
import 'package:gora_driver/features/home/pages/home_page.dart';
import 'package:gora_driver/features/home/widgets/alert_permission_dialogs.dart';
import 'package:gora_driver/features/home/widgets/ride_check_sheet.dart';
import 'package:gora_driver/features/ride/logic/dismissed_requests.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/ride/pages/on_ride_page.dart';
import 'package:gora_driver/features/ride/widgets/swipe_to_confirm.dart';
import 'package:gora_driver/features/splash/splash_page.dart';
import 'package:gora_driver/features/wallet/pages/withdraw_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/alert_launch.dart';
import 'package:gora_driver/services/device_channel.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/location_service.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/session.dart';
import 'package:gora_driver/widgets/location_settings_dialog.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Driver fixes (Dec 2026), home and alerts: a failed accept no longer freezes
// the card; the ride alert repeats and needs notifications to go online;
// GO / Go offline show they are busy and cannot run twice; a tap on the alert
// skips the splash and reads the feed at once; requests keep the server's
// order; one keep-alive connection; countdowns on the server's clock; no
// settings screen without a word of why; a release is never debug-signed;
// withdrawal refusals in Hindi; the ride check covers the alert settings.
// Every screen runs for real against a mocked API.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200, Map<String, String> headers = const {}]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8', ...headers});

final calls = <http.Request>[];
bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => calls.where((r) => _is(r, method, pathEnd)).toList();

/// Per-test answers, before the defaults.
late Future<http.Response?> Function(http.Request) extra;
late List<Map<String, dynamic>> pending;

/// Calls that escaped the mocked client (they would have reached a real
/// server through the shared keep-alive client).
final escaped = <Uri>[];

// The phone.
var gpsOn = true;
var permission = 3; // geolocator index: 0 denied, 1 deniedForever, 2 whileInUse, 3 always
final geoCalls = <String>[];
final device = <String>[];
Map<String, Object?> deviceAnswers = {};

const _here = LatLng(23.0225, 72.5714);
List<Map<String, double>> _square(LatLng c, double d) => [
      {'lat': c.latitude - d, 'lng': c.longitude - d},
      {'lat': c.latitude - d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude - d},
    ];
final _zoneMap = {
  'zone': {'id': 'z1', 'name': 'Ahmedabad', 'polygon': _square(_here, 0.05)},
  'zoneMissing': false, 'zoneName': 'Ahmedabad', 'neighbours': [], 'refreshSec': 180,
};
final _profile = {
  '_id': 'd1', 'name': 'Suresh', 'status': 'approved', 'zoneId': 'z1', 'zoneName': 'Ahmedabad',
  'documents': [{'type': 'dl', 'status': 'verified'}], 'rating': 4.8,
};

MockClient _client() => MockClient((req) async {
      calls.add(req);
      final e = await extra(req);
      if (e != null) return e;
      final p = req.url.path;
      if (p.endsWith('/auth/driver/profile')) return _json({'driver': _profile});
      if (p.endsWith('/auth/driver/wallet')) return _json({'balance': 500, 'transactions': []});
      if (p.endsWith('/rides/driver/summary')) return _json({'today': 0, 'week': 0, 'todayRides': 0, 'totalRides': 3});
      if (p.endsWith('/rides/driver/active')) return _json({'ride': null});
      if (p.endsWith('/rides/driver/pending')) return _json({'rides': pending});
      if (p.endsWith('/rides/driver/history')) return _json({'rides': [], 'hasMore': false});
      if (p.endsWith('/auth/driver/zone-map')) return _json(_zoneMap);
      if (p.endsWith('/auth/driver/peak-areas')) return _json({'window': 'none', 'cells': [], 'cellM': 500});
      if (p.endsWith('/driver-config')) return _json({'walletBlockEnabled': true, 'maxNegativeWallet': 500});
      if (p.endsWith('/health')) return _json({'ok': true, 'db': 'up', 'ms': 2});
      if (_is(req, 'POST', '/auth/driver/online')) {
        return _json({'success': true, 'isOnline': (jsonDecode(req.body) as Map)['isOnline'] == true});
      }
      return _json({});
    });

Future<T> _api<T>(Future<T> Function() body) => http.runWithClient(body, _client);

Map<String, Object?> _posMap(LatLng p) => {
      'latitude': p.latitude, 'longitude': p.longitude,
      'timestamp': DateTime.now().millisecondsSinceEpoch.toDouble(),
      'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 0.0,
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

Widget _app(Widget home, {DriverProvider? dp, Map<String, WidgetBuilder> routes = const {}}) => MultiProvider(
      providers: [
        if (dp != null) ChangeNotifierProvider.value(value: dp) else ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          theme: AppTheme.light,
          routes: {
            ...AppRoutes.routes,
            OnRidePage.route: (_) => const Scaffold(body: Text('TRIP')),
            ...routes,
          },
          home: home,
        ),
      ),
    );

Future<DriverProvider> _home(WidgetTester tester) async {
  _phone(tester);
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

Map<String, dynamic> _request(String id, {DateTime? expires, String? createdAt}) => {
      'id': id, 'service': 'taxi', 'riderName': 'Rahul Mehta', 'vehicleType': 'Bike',
      'pickupAddress': 'Law Garden, Ellisbridge, Ahmedabad', 'dropAddress': 'Prahlad Nagar, Ahmedabad',
      'pickupLat': 23.0266, 'pickupLng': 72.5609, 'dropLat': 23.0120, 'dropLng': 72.5108,
      'fare': 85, 'totalFare': 85, 'distance': 6.2, 'paymentMode': 'cash', 'status': 'pending',
      if (expires != null) 'offeredToMe': true,
      if (expires != null) 'offerExpiresAt': expires.toUtc().toIso8601String(),
      if (createdAt != null) 'createdAt': createdAt,
    };

Future<void> _slide(WidgetTester tester) async {
  final track = find.byWidgetPredicate((w) => w is SwipeToConfirm && w.label == 'Slide to accept');
  expect(track, findsOneWidget);
  await tester.ensureVisible(track);
  await tester.pump();
  final rect = tester.getRect(track);
  final g = await tester.startGesture(Offset(rect.left + 29, rect.center.dy));
  for (var i = 0; i < 10; i++) {
    await g.moveBy(Offset(rect.width / 10, 0));
    await tester.pump(const Duration(milliseconds: 30));
  }
  await g.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  final realAllowed = RideAlertService.notificationsAllowedImpl;
  final realEnabled = RideAlertService.notificationsEnabledImpl;
  final realFullScreenApply = fullScreenAlertsApply;
  final realAlertsApply = rideCheckAlertsApply;
  final realIsIgnoring = BatteryOptimisation.isIgnoring;
  final realOpenSettings = BatteryOptimisation.openSettings;

  setUp(() {
    calls.clear();
    escaped.clear();
    geoCalls.clear();
    device.clear();
    deviceAnswers = {};
    extra = (_) async => null;
    pending = [];
    gpsOn = true;
    permission = 3;
    DismissedRequests.clear();
    AlertLaunch.reset();
    resetFullScreenAsk();
    DriverApiService.resetServerClock();
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = () => MockClient((r) async {
          escaped.add(r.url);
          return http.Response('{"error":"no network in tests"}', 503);
        });
    SharedPreferences.setMockInitialValues({'driver_token': 't', 'battery_opt_asked': true});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (c) async {
      geoCalls.add(c.method);
      switch (c.method) {
        case 'isLocationServiceEnabled':
          return gpsOn;
        case 'checkPermission':
          return permission;
        case 'requestPermission':
          return permission;
        case 'getLastKnownPosition':
        case 'getCurrentPosition':
          return gpsOn ? _posMap(_here) : null;
      }
      return null;
    });
    m.setMockMethodCallHandler(const MethodChannel('gora/device'), (c) async {
      device.add(c.method);
      return deviceAnswers[c.method];
    });
    for (final ch in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global']) {
      m.setMockMethodCallHandler(MethodChannel(ch), (c) async => null);
    }
    // No service here. 'sendData' (the in-front heartbeat, sent without
    // waiting) answers like the real plugin does.
    m.setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'),
        (c) async => c.method == 'sendData' ? null : throw PlatformException(code: 'unavailable'));
    RideAlertService.startImpl = () async => true;
    RideAlertService.stopImpl = () async {};
    RideAlertService.lastStartFailure = null;
    HomeSounds.playImpl = (_) async {};
    ScreenAwake.reset();
    ScreenAwake.setImpl = (_) async {};
    L10n.debugSet('en');
  });

  tearDown(() {
    RideAlertService.notificationsAllowedImpl = realAllowed;
    RideAlertService.notificationsEnabledImpl = realEnabled;
    fullScreenAlertsApply = realFullScreenApply;
    rideCheckAlertsApply = realAlertsApply;
    BatteryOptimisation.isIgnoring = realIsIgnoring;
    BatteryOptimisation.openSettings = realOpenSettings;
    LocationService.explainSettings = null;
    AlertLaunch.reset();
    DriverApiService.resetServerClock();
    L10n.debugSet('en');
    expect(escaped, isEmpty, reason: 'every call goes to the mocked API');
    DriverApiService.closeSharedClient();
  });

  // ── 2. A failed accept ───────────────────────────────────────────────────
  group('2 a failed accept leaves the card live', () {
    Future<void> openRequests(WidgetTester tester) async {
      _phone(tester, const Size(360, 800));
      await tester.pumpWidget(_app(const IncomingRequestsPage()));
      await _pumpFor(tester, 500);
    }

    testWidgets('dropped connection: said so, and a second slide accepts', (tester) async {
      pending = [_request('r1')];
      var accepts = 0;
      extra = (r) async {
        if (r.url.path.endsWith('/rides/r1/accept')) {
          accepts++;
          if (accepts == 1) throw http.ClientException('Connection reset by peer');
          return _json({'success': true, 'ride': _request('r1')});
        }
        return null;
      };
      await _api(() async {
        await openRequests(tester);
        await _slide(tester);
        await _pumpFor(tester, 600);
        expect(accepts, 1);
        expect(find.text('Could not reach the server — the ride was not accepted. Try again.'), findsOneWidget);
        expect(find.text('Law Garden, Ellisbridge, Ahmedabad'), findsOneWidget, reason: 'the card stays');
        await _pumpFor(tester, 600);
        await _slide(tester);
        await _pumpFor(tester, 800);
        expect(accepts, 2, reason: 'the card took the second slide');
        expect(find.text('TRIP'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('after a failed accept the decline still works', (tester) async {
      pending = [_request('r1')];
      extra = (r) async => r.url.path.endsWith('/rides/r1/accept')
          ? _json({'error': 'Still confirming', 'code': 'ACCEPT_IN_PROGRESS'}, 409)
          : null;
      await _api(() async {
        await openRequests(tester);
        await _slide(tester);
        await _pumpFor(tester, 600);
        expect(find.text('Still confirming this ride — try again in a moment.'), findsOneWidget);
        await tester.tap(find.byTooltip('Decline'));
        await _pumpFor(tester, 500);
        expect(_sent('POST', '/rides/r1/reject'), hasLength(1));
        await _teardown(tester);
      });
    });

    testWidgets('LOCATION_STALE: why, a fresh position goes at once, and the next slide accepts', (tester) async {
      pending = [_request('r1')];
      var accepts = 0;
      extra = (r) async {
        if (r.url.path.endsWith('/rides/r1/accept')) {
          accepts++;
          return accepts == 1
              ? _json({'error': 'Your location is not updating. Turn on location (GPS) to take rides near you.',
                  'code': 'LOCATION_STALE'}, 403)
              : _json({'success': true, 'ride': _request('r1')});
        }
        return null;
      };
      await _api(() async {
        await openRequests(tester);
        expect(_sent('POST', '/auth/driver/location'), isEmpty);
        await _slide(tester);
        await _pumpFor(tester, 600);
        expect(find.text('Your location is not updating. Turn on location (GPS) and wait a moment for it to find you, '
            'then slide again.'), findsOneWidget);
        expect(find.text('Law Garden, Ellisbridge, Ahmedabad'), findsOneWidget, reason: 'the card stays');
        final sent = _sent('POST', '/auth/driver/location');
        expect(sent, hasLength(1), reason: 'a fresh position, before the driver retries');
        // 1.7.0 (C7): with whether the fix is fake; review 2026-12-22: and its accuracy.
        expect(jsonDecode(sent.single.body),
            {'lat': _here.latitude, 'lng': _here.longitude, 'mocked': false, 'accuracy': 5.0});
        await _pumpFor(tester, 600);
        await _slide(tester);
        await _pumpFor(tester, 800);
        expect(accepts, 2);
        expect(find.text('TRIP'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ── Auto offline: the server set the driver offline ─────────────────────
  group('taken offline by the server while the app said online', () {
    /// The server: offline (autoOffline when [auto]) until a location ping
    /// brings the driver back ([restores]) or they go online again.
    Future<({List<bool> online})> run(WidgetTester tester, {required bool auto, required bool restores}) async {
      var serverOnline = true;
      final online = <bool>[];
      extra = (r) async {
        if (_is(r, 'POST', '/auth/driver/online')) {
          final on = (jsonDecode(r.body) as Map)['isOnline'] == true;
          online.add(on);
          serverOnline = on;
          return _json({'success': true, 'isOnline': on});
        }
        if (_is(r, 'GET', '/rides/driver/pending') && !serverOnline) {
          return _json({'rides': [], 'offline': true, if (auto) 'autoOffline': true});
        }
        if (_is(r, 'POST', '/auth/driver/location')) {
          final back = auto && restores && !serverOnline;
          if (back) serverOnline = true;
          return _json({'success': true, if (back) 'backOnline': true});
        }
        return null;
      };
      await _home(tester);
      await tester.tap(find.text('GO'));
      await _pumpFor(tester, 1200);
      expect(find.text("You're online"), findsOneWidget);
      // 15 min without a location (the server's sweep).
      serverOnline = false;
      return (online: online);
    }

    testWidgets('set offline for no location, back within the hour: a fresh position brings them back', (tester) async {
      await _api(() async {
        final s = await run(tester, auto: true, restores: true);
        calls.clear();
        await _pumpFor(tester, 9000);
        expect(_sent('POST', '/auth/driver/location'), hasLength(1));
        expect(s.online, [true], reason: 'nothing else sent');
        expect(find.byKey(const ValueKey('server_offline_dialog')), findsNothing);
        expect(find.text("You're online"), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('no way back (more than an hour): offline here too, why, and GO from the notice', (tester) async {
      await _api(() async {
        final s = await run(tester, auto: true, restores: false);
        await _pumpFor(tester, 9000);
        expect(s.online, [true, false], reason: 'told to the server, so no later position puts them back');
        expect(find.byKey(const ValueKey('server_offline_dialog')), findsOneWidget);
        expect(find.text('Your location stopped reaching Gora for a while, so you were taken offline. '
            'Turn on location, then press GO to get rides again.'), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('driver_online'), isFalse);
        await tester.tap(find.byKey(const ValueKey('server_offline_go')));
        await _pumpFor(tester, 1200);
        expect(s.online, [true, false, true]);
        expect(find.text("You're online"), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('offline for another reason (an older server): no position tried; never back online by itself',
        (tester) async {
      await _api(() async {
        final s = await run(tester, auto: false, restores: false);
        calls.clear();
        await _pumpFor(tester, 9000);
        expect(_sent('POST', '/auth/driver/location'), isEmpty);
        expect(find.text('You were taken offline. Press GO to get rides again.'), findsOneWidget);
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 400);
        expect(find.text("You're offline"), findsOneWidget);
        await _pumpFor(tester, 10000);
        expect(s.online, [true, false], reason: 'GO is the driver\'s');
        L10n.debugSet('hi');
        expect(serverOfflineText.tr, 'आपको ऑफ़लाइन कर दिया गया है। राइड पाने के लिए फिर से GO दबाएं।');
        await _teardown(tester);
      });
    });
  });

  // ── 3. Ride alerts ───────────────────────────────────────────────────────
  group('3 ride alerts', () {
    test('the background alert keeps ringing until dealt with (FLAG_INSISTENT)', () async {
      final shown = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'), (c) async {
        if (c.method == 'show') shown.add(c);
        return null;
      });
      pending = [_request('r1', expires: DateTime.now().add(const Duration(seconds: 20)))];
      await _api(() => RideAlertTaskHandler().pollOnce());
      final specifics = (shown.single.arguments as Map)['platformSpecifics'] as Map;
      expect(specifics['additionalFlags'], isA<Int32List>());
      expect(specifics['additionalFlags'] as Int32List, contains(insistentFlag));
      expect(insistentFlag, 4, reason: "Android's Notification.FLAG_INSISTENT");
      expect(specifics['fullScreenIntent'], isTrue);
    });

    testWidgets('GO with notifications blocked: still offline, why, and Open settings', (tester) async {
      RideAlertService.notificationsAllowedImpl = () async => false;
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 800);
        expect(_sent('POST', '/auth/driver/online'), isEmpty, reason: 'the server is not told');
        expect(find.byKey(const ValueKey('notifications-off-dialog')), findsOneWidget);
        expect(find.text(notificationsOffText), findsOneWidget);
        expect(find.text("You're online"), findsNothing);
        await tester.tap(find.byKey(const ValueKey('notifications-open-settings')));
        await _pumpFor(tester, 300);
        expect(device, contains('openNotificationSettings'));
        await _teardown(tester);
      });
    });

    testWidgets('notifications allowed: GO goes online as before', (tester) async {
      RideAlertService.notificationsAllowedImpl = () async => true;
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(find.text("You're online"), findsOneWidget);
        expect(find.byKey(const ValueKey('notifications-off-dialog')), findsNothing);
        await _teardown(tester);
      });
    });

    testWidgets('the online service refused for notifications: the same way out', (tester) async {
      RideAlertService.notificationsAllowedImpl = () async => true;
      RideAlertService.startImpl = () async {
        RideAlertService.lastStartFailure = notificationsOffStartText;
        return false;
      };
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(find.byKey(const ValueKey('notifications-off-dialog')), findsOneWidget);
        expect(find.text("You're online"), findsNothing);
        final online = _sent('POST', '/auth/driver/online').map((r) => (jsonDecode(r.body) as Map)['isOnline']).toList();
        expect(online, [true, false], reason: 'the server is put back offline');
        await _teardown(tester);
      });
    });

    testWidgets('Android 14+ full-screen alerts off: asked once after going online; Open settings goes there',
        (tester) async {
      fullScreenAlertsApply = () => true;
      deviceAnswers = {'canUseFullScreenIntent': false};
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(find.byKey(const ValueKey('fullscreen-alerts-dialog')), findsOneWidget);
        expect(find.text('Show ride requests on a locked phone'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('fullscreen-open-settings')));
        await _pumpFor(tester, 300);
        expect(device, contains('openFullScreenIntentSettings'));
        await tester.tap(find.text('Go offline'));
        await _pumpFor(tester, 800);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(find.byKey(const ValueKey('fullscreen-alerts-dialog')), findsNothing, reason: 'once per app run');
        await _teardown(tester);
      });
    });

    testWidgets('full-screen alerts allowed: nothing asked', (tester) async {
      fullScreenAlertsApply = () => true;
      deviceAnswers = {'canUseFullScreenIntent': true};
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(device, contains('canUseFullScreenIntent'));
        expect(find.byKey(const ValueKey('fullscreen-alerts-dialog')), findsNothing);
        await _teardown(tester);
      });
    });
  });

  // ── 4. GO / Go offline while busy ────────────────────────────────────────
  group('4 GO and Go offline show they are busy and run once', () {
    testWidgets('a spinner while the server answers; more taps send nothing', (tester) async {
      extra = (r) async {
        if (_is(r, 'POST', '/auth/driver/online')) {
          await Future<void>.delayed(const Duration(seconds: 2));
          return _json({'success': true, 'isOnline': (jsonDecode(r.body) as Map)['isOnline'] == true});
        }
        return null;
      };
      await _api(() async {
        await _home(tester);
        await tester.tap(find.byKey(const ValueKey('go_button')));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('go_busy')), findsOneWidget);
        expect(tester.widget<InkWell>(find.byKey(const ValueKey('go_button'))).onTap, isNull);
        await tester.tap(find.byKey(const ValueKey('go_button')), warnIfMissed: false);
        await _pumpFor(tester, 2500);
        expect(find.text("You're online"), findsOneWidget);
        expect(_sent('POST', '/auth/driver/online'), hasLength(1));

        await tester.tap(find.byKey(const ValueKey('go_offline_button')));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('go_offline_busy')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('go_offline_button')), warnIfMissed: false);
        await _pumpFor(tester, 2500);
        expect(find.text("You're offline"), findsOneWidget);
        expect(_sent('POST', '/auth/driver/online'), hasLength(2), reason: 'one online, one offline');
        await _teardown(tester);
      });
    });

    testWidgets('two GO events at once (a double tap): one go-online flow', (tester) async {
      await _api(() async {
        final bloc = HomeBloc();
        bloc.add(ToggleOnlineEvent(true));
        bloc.add(ToggleOnlineEvent(true));
        expect(bloc.toggling.value, isTrue);
        await _pumpFor(tester, 1500);
        expect(_sent('POST', '/auth/driver/online'), hasLength(1));
        expect(bloc.toggling.value, isFalse);
        bloc.add(ToggleOnlineEvent(false));
        await _pumpFor(tester, 1000);
        expect(_sent('POST', '/auth/driver/online'), hasLength(2), reason: 'free again once answered');
        // Not awaited: closing settles over a few (fake-time) frames.
        unawaited(bloc.close());
        await _pumpFor(tester, 500);
      });
    });
  });

  // ── 5. Opened from the alert ─────────────────────────────────────────────
  group('5 opened from the ride alert', () {
    Future<void> splash(WidgetTester tester) async {
      _phone(tester);
      await tester.pumpWidget(_app(const SplashPage()));
    }

    testWidgets('no splash pause: the session check starts at once', (tester) async {
      AlertLaunch.noteTap();
      await _api(() async {
        await splash(tester);
        await _pumpFor(tester, 300);
        expect(_sent('GET', '/auth/driver/profile'), isNotEmpty);
        await _teardown(tester);
      });
    });

    testWidgets('control: an ordinary launch keeps the 2 s logo', (tester) async {
      await _api(() async {
        await splash(tester);
        await _pumpFor(tester, 1500);
        expect(_sent('GET', '/auth/driver/profile'), isEmpty);
        await _pumpFor(tester, 1000);
        expect(_sent('GET', '/auth/driver/profile'), isNotEmpty);
        await _teardown(tester);
      });
    });

    Future<void> untilPolled(WidgetTester tester) async {
      for (var i = 0; i < 80 && _sent('GET', '/rides/driver/pending').isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(_sent('GET', '/rides/driver/pending'), isNotEmpty);
    }

    testWidgets('a tap on the alert while online and in front: the feed is read at once', (tester) async {
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        await untilPolled(tester);
        calls.clear();
        AlertLaunch.noteTap();
        await _pumpFor(tester, 300);
        expect(_sent('GET', '/rides/driver/pending'), hasLength(1), reason: 'not up to 4 s later');
        await _teardown(tester);
      });
    });

    testWidgets('tapped while minimised: read the moment the app is back', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        await untilPolled(tester);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFor(tester, 300);
        AlertLaunch.noteTap();
        calls.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 300);
        expect(_sent('GET', '/rides/driver/pending'), hasLength(1));
        await _teardown(tester);
      });
    });

    testWidgets('launched from the alert: the first feed read does not wait', (tester) async {
      AlertLaunch.noteTap();
      await _api(() async {
        await _home(tester);
        calls.clear();
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 900);
        expect(find.text("You're online"), findsOneWidget);
        expect(_sent('GET', '/rides/driver/pending'), isNotEmpty, reason: 'read straight away, not 4 s after');
        expect(AlertLaunch.pending, isFalse, reason: 'acted on once');
        await _teardown(tester);
      });
    });

    // 1.6.8: opened over the lock screen by an alert whose request is already
    // gone — the app does not stay showing over the keyguard.
    testWidgets('a request in the feed: the lock screen stays for it', (tester) async {
      pending = [_request('r1')];
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        await untilPolled(tester);
        expect(device, isNot(contains('releaseLockScreen')), reason: 'a request is waiting');
        await _teardown(tester);
      });
    });

    testWidgets('an empty feed lets go of the lock screen', (tester) async {
      await _api(() async {
        await _home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        await untilPolled(tester);
        await _pumpFor(tester, 200);
        expect(device, contains('releaseLockScreen'));
        await _teardown(tester);
      });
    });
  });

  // ── 6. The server's order ────────────────────────────────────────────────
  test("6 requests keep the server's order (nearest pickup first), not newest first", () {
    final rides = [
      _request('near', createdAt: '2026-12-10T10:00:00.000Z'),
      _request('newer', createdAt: '2026-12-10T10:05:00.000Z'),
      _request('undated'),
    ];
    expect([for (final p in pendingRequestsOf(rides)) p.model.id], ['near', 'newer', 'undated']);
  });

  // ── 7. Connections ───────────────────────────────────────────────────────
  group('7 connections', () {
    test('every API call shares one keep-alive client; a supplied client is used as before', () async {
      var made = 0;
      final shared = <String>[];
      DriverApiService.sharedClientFactory = () {
        made++;
        return MockClient((r) async {
          shared.add(r.url.path);
          return _json({'success': true});
        });
      };
      await DriverApiService.get('/rides/driver/pending');
      await DriverApiService.post('/auth/driver/location', {'lat': 23.02, 'lng': 72.57});
      await DriverApiService.get('/rides/driver/active');
      expect(made, 1, reason: 'one connection pool');
      expect(shared, ['/api/rides/driver/pending', '/api/auth/driver/location', '/api/rides/driver/active']);
      final zone = <String>[];
      await http.runWithClient(() => DriverApiService.get('/health'), () => MockClient((r) async {
            zone.add(r.url.path);
            return _json({'ok': true});
          }));
      expect(zone, ['/api/health']);
      expect(made, 1);
    });

    testWidgets('the ride-in-progress check runs only while the app is in front', (tester) async {
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      await _api(() async {
        await _home(tester);
        int checks() => _sent('GET', '/rides/driver/active').length;
        await _pumpFor(tester, 10500);
        final inFront = checks();
        expect(inFront, greaterThan(0));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFor(tester, 300);
        final atPause = checks();
        await _pumpFor(tester, 25000);
        expect(checks(), atPause, reason: 'minimised: not read every 10 s');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFor(tester, 300);
        expect(checks(), atPause + 1, reason: 'read at once on coming back');
        await _teardown(tester);
      });
    });
  });

  // ── 8. The server's clock ────────────────────────────────────────────────
  group("8 the offer countdown runs on the server's clock", () {
    test('the Date header sets the offset; a second or two is ignored', () {
      final t = DateTime.utc(2026, 12, 10, 10, 0, 0);
      DriverApiService.noteServerDate(HttpDate.format(t.add(const Duration(seconds: 60))), receivedAt: t);
      expect(DriverApiService.serverClockOffset.inMilliseconds, closeTo(60500, 1));
      DriverApiService.noteServerDate('not a date', receivedAt: t);
      expect(DriverApiService.serverClockOffset.inMilliseconds, closeTo(60500, 1), reason: 'unreadable: unchanged');
      DriverApiService.noteServerDate(HttpDate.format(t.add(const Duration(seconds: 1))), receivedAt: t);
      expect(DriverApiService.serverClockOffset, Duration.zero);
      DriverApiService.noteServerDate(HttpDate.format(t.subtract(const Duration(seconds: 45))), receivedAt: t);
      expect(DriverApiService.serverClockOffset.inSeconds, -44);
    });

    test("every reply's Date header is read", () async {
      final ahead = DateTime.now().toUtc().add(const Duration(minutes: 2));
      await http.runWithClient(() => DriverApiService.get('/rides/driver/active'),
          () => MockClient((r) async => _json({'ride': null}, 200, {'date': HttpDate.format(ahead)})));
      expect(DriverApiService.serverClockOffset.inSeconds, closeTo(120, 2));
    });

    testWidgets('phone clock 25 s slow: a 30 s offer (by the phone) runs out in about 5 s', (tester) async {
      _phone(tester, const Size(360, 1200));
      // offerExpiresAt is server time: 30 s on the phone's clock is 5 s on
      // the server's, which is 25 s ahead.
      final expires = DateTime.now().add(const Duration(seconds: 30));
      pending = [_request('r1', expires: expires)];
      extra = (r) async => r.url.path.endsWith('/rides/driver/pending')
          ? _json({'rides': pending}, 200, {'date': HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 25)))})
          : null;
      await _api(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: Center(child: ElevatedButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const IncomingRequestsPage())),
            child: const Text('HOME')))))));
        // The home poller's read sets the clock before the page opens.
        await DriverApiService.getPendingRequests();
        await tester.tap(find.text('HOME'));
        await _pumpFor(tester, 500);
        expect(find.text('Law Garden, Ellisbridge, Ahmedabad'), findsOneWidget);
        await _pumpFor(tester, 7000);
        expect(find.text('Law Garden, Ellisbridge, Ahmedabad'), findsNothing, reason: 'lapsed by the server clock');
        expect(find.text('HOME'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ── 11. Explained before Settings; OTP errors in plain words ─────────────
  group('11 location settings open only after a word of why', () {
    Future<void> button(WidgetTester tester, Future<void> Function() onPressed) async {
      _phone(tester);
      await tester.pumpWidget(MaterialApp(navigatorKey: Session.navigatorKey,
          home: Scaffold(body: Center(child: ElevatedButton(onPressed: onPressed, child: const Text('locate'))))));
    }

    testWidgets('GPS off: the reason first; "Not now" opens nothing, "Open settings" opens Location settings',
        (tester) async {
      gpsOn = false;
      LocationService.explainSettings = explainLocationSettings;
      await button(tester, () => LocationService.getCurrentLocation());
      await tester.tap(find.text('locate'));
      await _pumpFor(tester, 300);
      expect(find.byKey(const ValueKey('location-settings-explainer')), findsOneWidget);
      expect(find.textContaining("Your phone's location (GPS) is off"), findsOneWidget);
      expect(geoCalls, isNot(contains('openLocationSettings')));
      await tester.tap(find.text('Not now'));
      await _pumpFor(tester, 300);
      expect(geoCalls, isNot(contains('openLocationSettings')));

      await tester.tap(find.text('locate'));
      await _pumpFor(tester, 300);
      await tester.tap(find.byKey(const ValueKey('location-settings-open')));
      await _pumpFor(tester, 300);
      expect(geoCalls, contains('openLocationSettings'));
    });

    testWidgets('permission refused for good: explained, then app settings', (tester) async {
      permission = 1; // deniedForever
      LocationService.explainSettings = explainLocationSettings;
      await button(tester, () => LocationService.getCurrentLocation());
      await tester.tap(find.text('locate'));
      await _pumpFor(tester, 300);
      expect(find.textContaining('Location permission is off for Gora Captain'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('location-settings-open')));
      await _pumpFor(tester, 300);
      expect(geoCalls, contains('openAppSettings'));
    });

    test('a periodic or background caller (ask: false) never prompts or opens settings', () async {
      gpsOn = false;
      var explained = 0;
      LocationService.explainSettings = (_) async {
        explained++;
        return true;
      };
      expect(await LocationService.getCurrentLocation(ask: false), isNull);
      gpsOn = true;
      permission = 0; // denied
      expect(await LocationService.getCurrentLocation(ask: false), isNull);
      expect(explained, 0);
      expect(geoCalls, isNot(contains('openLocationSettings')));
      expect(geoCalls, isNot(contains('requestPermission')));
    });

    testWidgets('a ringing request page with GPS off: no explanation, no Settings', (tester) async {
      gpsOn = false;
      var explained = 0;
      LocationService.explainSettings = (_) async {
        explained++;
        return true;
      };
      pending = [_request('r1')];
      await _api(() async {
        _phone(tester, const Size(360, 800));
        await tester.pumpWidget(_app(const IncomingRequestsPage()));
        await _pumpFor(tester, 800);
        expect(find.text('Law Garden, Ellisbridge, Ahmedabad'), findsOneWidget);
        expect(explained, 0);
        expect(geoCalls, isNot(contains('openLocationSettings')));
        await _teardown(tester);
      });
    });

    testWidgets('OTP check that cannot reach the server: a plain line, not the exception', (tester) async {
      _phone(tester);
      SharedPreferences.setMockInitialValues({});
      extra = (r) async {
        if (r.url.path.endsWith('/auth/driver/verify-otp')) throw http.ClientException('Connection timed out');
        return null;
      };
      await _api(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => DriverProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: BlocProvider(create: (_) => AuthBloc(), child: MaterialApp(
            theme: AppTheme.light, routes: {...AppRoutes.routes},
            onGenerateRoute: (s) => MaterialPageRoute(
                settings: RouteSettings(name: s.name, arguments: '9876543210'),
                builder: (_) => const DriverOtpPage()),
          )),
        ));
        await _pumpFor(tester, 300);
        final boxes = find.byType(TextFormField);
        for (var i = 0; i < 6; i++) {
          await tester.enterText(boxes.at(i), '${i + 1}');
          await tester.pump();
        }
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('otp-verify-failed')), findsOneWidget);
        expect(find.text('Could not verify the OTP. Check your internet and try again.'), findsOneWidget);
        expect(find.textContaining('ClientException'), findsNothing);
        expect(find.textContaining('Error:'), findsNothing);
        await _teardown(tester);
      });
    });
  });

  // ── 12. Build settings ───────────────────────────────────────────────────
  test('12 no CALL_PHONE permission; a release without the upload key stops', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, isNot(contains('CALL_PHONE')), reason: 'calls open the dialer (ACTION_DIAL)');
    expect(manifest, contains('android.permission.RECORD_AUDIO'), reason: 'the rest is untouched');
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, isNot(contains('signingConfigs.getByName("debug")')), reason: 'a release is never debug-signed');
    expect(gradle, contains('signingConfig = signingConfigs.getByName("release")'));
    expect(gradle, contains('gradle.taskGraph.whenReady'));
    expect(gradle, contains('!keystorePropertiesFile.exists()'));
    expect(gradle, contains('throw GradleException('));
  });

  // ── 13. Withdrawal refusals in the driver's language ─────────────────────
  testWidgets("13 a withdrawal refusal in Hindi, not the server's English", (tester) async {
    L10n.debugSet('hi');
    _phone(tester, const Size(400, 1000));
    extra = (r) async {
      if (r.url.path.endsWith('/auth/driver/banks')) {
        return _json({'driverName': 'Suresh', 'banks': [
          {'_id': 'acc1', 'accountHolderName': 'Suresh', 'bankName': 'SBI', 'accountNumber': '12345678', 'ifscCode': 'SBIN0001'},
        ]});
      }
      if (_is(r, 'POST', '/auth/driver/withdraw')) {
        return _json({'error': 'Insufficient wallet balance', 'balance': 120}, 402);
      }
      return null;
    };
    await _api(() async {
      await tester.pumpWidget(_app(const WithdrawPage(balance: 1000)));
      await _pumpFor(tester, 500);
      await tester.enterText(find.byType(TextField).first, '500');
      final submit = find.text('Withdraw now'.tr);
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await _pumpFor(tester, 500);
      expect(_sent('POST', '/auth/driver/withdraw'), hasLength(1));
      expect(find.text('आपके वॉलेट में पर्याप्त बैलेंस नहीं है।'), findsOneWidget);
      expect(find.text('Insufficient wallet balance'), findsNothing);
      await _teardown(tester);
    });
  });

  // ── 16. The ride check covers the alert settings ─────────────────────────
  group('16 ride check: notifications, full-screen, battery, location while in use', () {
    test('the steps and their fixes', () {
      expect(notificationsCheck(false).state, CheckState.fail);
      expect(notificationsCheck(false).fix, CheckFix.notificationSettings);
      expect(notificationsCheck(true).state, CheckState.pass);
      expect(fullScreenCheck(false).state, CheckState.warn);
      expect(fullScreenCheck(false).fix, CheckFix.fullScreenSettings);
      expect(batteryCheck(false).fix, CheckFix.batterySettings);
      expect(locationCheck(const LocationState(true, LocationPermission.whileInUse)).state, CheckState.pass,
          reason: 'while in use is all the app needs — there is no "all the time" step');
      expect(locationCheck(const LocationState(true, LocationPermission.always)).state, CheckState.pass);
      expect(rideCheckStepsWithAlerts, isNot(contains('background')));
      expect(checkFixLabel(CheckFix.notificationSettings), 'Turn on notifications');
      expect(checkFixLabel(CheckFix.batterySettings), 'Open battery settings');
    });

    RideCheckEnv env({Future<AlertSettings> Function()? alerts, LocationPermission perm = LocationPermission.always}) {
      final m = ZoneMapData.fromApi(_zoneMap)!;
      return RideCheckEnv(
        health: () async => const HealthResult(true, 90),
        location: () async => LocationState(true, perm),
        isOnline: () => true,
        feedBlockKind: () => null,
        profile: () async => {'status': 'approved'},
        walletBalance: () => 500,
        walletRule: () async => const WalletRule(),
        zone: () async => (status: zoneStatusAt(_here, m), map: m, hasPosition: true),
        alertSettings: alerts,
      );
    }

    test('the alert steps run only where the phone can be read', () async {
      final without = await runRideCheck(env(), onStep: (_, __, ___) {});
      expect(without.keys, rideCheckSteps);
      final withAlerts = await runRideCheck(env(alerts: () async => const AlertSettings(notifications: false)),
          onStep: (_, __, ___) {});
      expect(withAlerts.keys, rideCheckStepsWithAlerts);
      expect(withAlerts['notifications']!.state, CheckState.fail);
    });

    Future<void> open(WidgetTester tester, RideCheckEnv e) async {
      _phone(tester, const Size(420, 1400));
      await tester.pumpWidget(_app(Scaffold(body: Builder(builder: (ctx) => Center(
        child: ElevatedButton(onPressed: () => showRideCheck(ctx, env: e), child: const Text('open')),
      )))));
      await tester.tap(find.text('open'));
      await tester.pump();
      await _pumpFor(tester, 9000);
    }

    Finder inStep(String id, Finder f) => find.descendant(of: find.byKey(ValueKey('check_step_$id')), matching: f);

    testWidgets('each alert setting shows its state and a fix that goes there', (tester) async {
      var notificationsOn = false;
      var batteryOpened = 0;
      RideAlertService.notificationsAllowedImpl = () async => notificationsOn;
      BatteryOptimisation.openSettings = () async {
        batteryOpened++;
      };
      permission = 2; // while in use
      await open(tester, env(perm: LocationPermission.whileInUse,
          alerts: () async => AlertSettings(notifications: notificationsOn, fullScreen: false, batteryUnrestricted: false)));
      expect(inStep('location', find.byKey(const ValueKey('tick'))), findsOneWidget);
      expect(find.byKey(const ValueKey('check_step_background')), findsNothing);
      expect(inStep('notifications', find.byKey(const ValueKey('cross'))), findsOneWidget);
      expect(inStep('fullscreen', find.byKey(const ValueKey('warn'))), findsOneWidget);
      expect(inStep('battery', find.byKey(const ValueKey('warn'))), findsOneWidget);
      expect(find.text('Notifications are off — ride requests cannot ring'), findsOneWidget);
      expect(find.text('Fix 1 thing to get rides'), findsOneWidget);

      // Notifications: not allowed when asked → the app's notification settings.
      await tester.tap(find.byKey(const ValueKey('check_fix_notificationSettings')));
      await _pumpFor(tester, 300);
      expect(device, contains('openNotificationSettings'));
      // Turned on there: the check runs again and it passes.
      notificationsOn = true;
      await _pumpFor(tester, 9000);

      await tester.tap(find.byKey(const ValueKey('check_fix_fullScreenSettings')));
      await _pumpFor(tester, 300);
      expect(device, contains('openFullScreenIntentSettings'));

      // Battery: an explanation first, then the system's battery settings
      // list (the app never asks Android directly to exempt it).
      await tester.tap(find.byKey(const ValueKey('check_fix_batterySettings')));
      await _pumpFor(tester, 300);
      expect(find.byKey(const ValueKey('battery_explainer')), findsOneWidget);
      expect(batteryOpened, 0);
      await tester.tap(find.byKey(const ValueKey('battery_open_settings')));
      await _pumpFor(tester, 300);
      expect(batteryOpened, 1);
      await _pumpFor(tester, 9000);

      expect(find.byKey(const ValueKey('check_fix_backgroundLocation')), findsNothing);
      expect(find.text('Allow all the time'), findsNothing);
      expect(geoCalls, isNot(contains('requestPermission')));
      expect(tester.takeException(), isNull, reason: 'the longer fix labels fit (no overflow)');
      await _teardown(tester);
    });

    testWidgets("home's check includes the alert steps on an Android phone", (tester) async {
      rideCheckAlertsApply = () => true;
      RideAlertService.notificationsEnabledImpl = () async => false;
      BatteryOptimisation.isIgnoring = () async => true;
      deviceAnswers = {'canUseFullScreenIntent': true};
      await _api(() async {
        _phone(tester, const Size(420, 1400));
        final dp = DriverProvider();
        await dp.loadProfile();
        await tester.pumpWidget(_app(const HomePage(), dp: dp));
        await _pumpFor(tester, 1200);
        await tester.tap(find.text('Rides'));
        await _pumpFor(tester, 600);
        await tester.tap(find.byKey(const ValueKey('rides_check_button')));
        await _pumpFor(tester, 9000);
        for (final id in rideCheckStepsWithAlerts) {
          expect(find.byKey(ValueKey('check_step_$id')), findsOneWidget, reason: id);
        }
        expect(inStep('notifications', find.byKey(const ValueKey('cross'))), findsOneWidget);
        expect(inStep('fullscreen', find.byKey(const ValueKey('tick'))), findsOneWidget);
        expect(inStep('battery', find.byKey(const ValueKey('tick'))), findsOneWidget);
        await _teardown(tester);
      });
    });
  });
}
