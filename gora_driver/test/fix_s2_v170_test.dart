import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/config/app_version.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/core/widgets/app_widgets.dart' show PrimaryButton;
import 'package:gora_driver/features/account/pages/account_page.dart';
import 'package:gora_driver/features/account/pages/face_single_capture_page.dart';
import 'package:gora_driver/features/account/pages/leaderboard_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/history/pages/trip_detail_page.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/pages/home_page.dart'
    show PreciseLocationDialog, showDocsExpiredDialog, showPreciseLocationDialog;
import 'package:gora_driver/features/notifications/pages/notification_page.dart';
import 'package:gora_driver/features/ride/bloc/ride_bloc.dart';
import 'package:gora_driver/features/ride/logic/dismissed_requests.dart';
import 'package:gora_driver/features/ride/logic/pickup_face_check.dart';
import 'package:gora_driver/features/ride/logic/ride_actions.dart';
import 'package:gora_driver/features/ride/pages/collect_fare_page.dart';
import 'package:gora_driver/features/ride/widgets/cash_not_paid_button.dart';
import 'package:gora_driver/features/ride/widgets/face_camera_view.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/active_ride.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/face_service.dart';
import 'package:gora_driver/services/location_guard.dart';
import 'package:gora_driver/services/location_ping.dart';
import 'package:gora_driver/services/location_service.dart';
import 'package:gora_driver/services/net_status.dart';
import 'package:gora_driver/services/online_seen.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/session.dart';
import 'package:gora_driver/services/temp_files.dart';
import 'package:gora_driver/widgets/status_banners.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Driver 1.7.0 — fix round s2 (CONTRACTS.md, driver side):
//   C1 face check at the pickup (never mid-trip)   C3 start only at the pickup
//   C6 no offline / logout during a ride           C7 fake GPS
//   C8 expired documents                           C9 "Rider didn't pay cash?"
// and the audit fixes: 1 precise location, 2 location switched off, 3 the
// background poll, 5 "online" restored only if recent, 6 files left on the
// phone, 7 status-bar icon, 8 manifest, 9 no internet / Retry.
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

/// [t] to the millisecond, as the server's times are.
DateTime _ms(DateTime t) => DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch);

Position _pos({bool mocked = false, DateTime? at}) => Position(
      latitude: 23.0225, longitude: 72.5714, timestamp: at ?? DateTime.now(), accuracy: 5, altitude: 0,
      altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0, isMocked: mocked);

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _phone(WidgetTester tester, [Size size = const Size(420, 1400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget home, {Map<String, WidgetBuilder> routes = const {}}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>(create: (_) => DriverProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(theme: AppTheme.light, routes: {...AppRoutes.routes, ...routes}, home: home),
      ),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// The active-ride answer: a ride in [status], or none.
http.Response _active([String? status]) =>
    _json({'ride': status == null ? null : {'id': 'ride-1', 'status': status}});

/// Waits for a HomeBloc's handlers to finish (real time: plain tests).
Future<void> _settle(HomeBloc b) async {
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (!b.toggling.value) break;
  }
  await Future<void>.delayed(const Duration(milliseconds: 30));
}

const _geo = MethodChannel('flutter.baseflow.com/geolocator');
const _fgTask = MethodChannel('flutter_foreground_task/methods');
const _fln = MethodChannel('dexterous.com/flutter/local_notifications');
var _fixMocked = false;
final _shown = <MethodCall>[];
final _flnCalls = <String>[];

void main() {
  final realStart = RideAlertService.startImpl;
  final realStop = RideAlertService.stopImpl;
  final realAllowed = RideAlertService.notificationsAllowedImpl;
  final realPermission = LocationService.permissionImpl;
  final realOpenSettings = PreciseLocationDialog.openSettings;
  final realCapture = PickupFaceCheck.capture;
  var starts = 0, stops = 0;

  setUp(() {
    _calls.clear();
    _api = (_) => null;
    _fixMocked = false;
    _shown.clear();
    _flnCalls.clear();
    starts = 0;
    stops = 0;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    DriverApiService.onUnauthorized = null;
    DriverApiService.resetUnauthorized();
    DriverApiService.resetServerClock();
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = () => MockClient((r) async => http.Response('{"error":"no network"}', 503));
    resetLocationThrottle();
    RideAlertService.startImpl = () async { starts++; return true; };
    RideAlertService.stopImpl = () async { stops++; };
    RideAlertService.notificationsAllowedImpl = () async => true;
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
            'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 0.0,
            'is_mocked': _fixMocked,
          };
      }
      return null;
    });
    m.setMockMethodCallHandler(_fgTask, (c) async => null);
    m.setMockMethodCallHandler(_fln, (c) async {
      _flnCalls.add(c.method);
      if (c.method == 'show') _shown.add(c);
      return null;
    });
  });

  tearDown(() {
    RideAlertService.startImpl = realStart;
    RideAlertService.stopImpl = realStop;
    RideAlertService.notificationsAllowedImpl = realAllowed;
    LocationService.permissionImpl = realPermission;
    PreciseLocationDialog.openSettings = realOpenSettings;
    PickupFaceCheck.capture = realCapture;
    FaceCameraView.debugCapture = null;
    FaceService.analyzerOverride = null;
    DismissedRequests.onDismiss = null;
    L10n.debugSet('en');
  });

  test('version 1.7.0+22, 1.7.1+23 (push + Google sign-in), 1.7.2+24 (batch), 1.7.3+25, 1.7.4+26, 1.7.5+27, 1.7.6+28, 1.7.7+29, 1.7.8+30, 1.7.9+31, now 1.8.0+32', () {
    expect(appVersion, '1.8.0');
    expect(RegExp(r'^version:\s*1\.8\.0\+32\s*$', multiLine: true).hasMatch(File('pubspec.yaml').readAsStringSync()),
        isTrue);
  });

  // ══ C1: the face check at the pickup ══════════════════════════════════════
  group('C1 face check at the pickup', () {
    test("face-respond's reply → what happens to the ride", () {
      expect(PickupFaceCheck.outcomeOf({'matched': true}), PickupFace.verified);
      expect(PickupFaceCheck.outcomeOf({'matched': false, 'reassigned': true}), PickupFace.reassigned);
      expect(PickupFaceCheck.outcomeOf({'matched': false, 'late': true}), PickupFace.late);
      expect(PickupFaceCheck.outcomeOf({'matched': false, 'timedOut': true}), PickupFace.late);
      expect(PickupFaceCheck.outcomeOf({'error': 'x', '_status': 500}), PickupFace.failed);
      expect(PickupFaceCheck.outcomeOf(null), PickupFace.failed);
    });

    test('the check is asked for with stage=pickup; the start says faceFlow pickup', () async {
      _api = (r) => _json({'required': false, 'verified': true, 'success': true});
      await _withApi(() async {
        await DriverApiService.checkFaceVerificationDue('ride-7');
        await DriverApiService.startRide('ride-7', '4821');
      });
      final q = _sent('GET', '/rides/driver/face-check').single.url.queryParameters;
      expect(q, {'rideId': 'ride-7', 'stage': 'pickup'});
      expect(_body(_sent('POST', '/rides/ride-7/start').single), {'otp': '4821', 'faceFlow': 'pickup', 'mocked': false});
    });

    /// The on-ride screen with the server's face-check replies in [checks]
    /// (one per call, the last repeated) and [capture] for the camera.
    Future<List<shell.ApiCall>> open(WidgetTester tester, {
      required String status,
      required List<Map<String, dynamic>> checks,
      Future<http.Response?> Function(http.Request)? more,
    }) async {
      final log = <shell.ApiCall>[];
      var n = 0;
      await shell.openScreen(tester, onRide: shell.ride(status: status), log: log, override: (req) async {
        if (req.url.path.endsWith('/rides/driver/face-check')) {
          return _json(checks[(n++).clamp(0, checks.length - 1)]);
        }
        return more?.call(req);
      });
      return log;
    }

    PrimaryButtonProbe otpButton(WidgetTester tester) => PrimaryButtonProbe(tester);

    testWidgets('arrived: the check opens by itself; the OTP is off until it matched', (tester) async {
      final captured = <String>[];
      final gate = Completer<Map<String, dynamic>?>();
      PickupFaceCheck.capture = (ctx, id, sec) {
        captured.add('$id/$sec');
        return gate.future;
      };
      final log = await open(tester, status: 'arrived', checks: [
        {'required': true, 'attemptId': 'att-1', 'deadlineSec': 120},
      ]);
      expect(captured, ['att-1/120']);
      expect(find.byKey(const Key('pickup-face-card')), findsOneWidget);
      expect(otpButton(tester).enabled, isFalse, reason: 'no OTP before the face matched');
      await shell.act(() async {
        gate.complete({'matched': true});
        await _pumpFor(tester, 400);
      });
      expect(find.byKey(const Key('pickup-face-card')), findsNothing);
      expect(otpButton(tester).enabled, isTrue);
      expect(log.where((c) => c.url.path.endsWith('/face-check')).single.url.queryParameters['stage'], 'pickup');
      await shell.teardown(tester);
    });

    testWidgets('no check needed (or an older server): the OTP is on at once, no camera', (tester) async {
      var cameras = 0;
      PickupFaceCheck.capture = (ctx, id, sec) async { cameras++; return {'matched': true}; };
      await open(tester, status: 'arrived', checks: [{'required': false, 'verified': true}]);
      expect(cameras, 0);
      expect(find.byKey(const Key('pickup-face-card')), findsNothing);
      expect(otpButton(tester).enabled, isTrue);
      await shell.teardown(tester);
    });

    testWidgets('mismatch: the ride went to another captain — said, and the screen closes', (tester) async {
      PickupFaceCheck.capture = (ctx, id, sec) async => {'matched': false, 'reassigned': true};
      await open(tester, status: 'arrived', checks: [{'required': true, 'attemptId': 'att-1', 'deadlineSec': 120}]);
      await shell.act(() => _pumpFor(tester, 800));
      expect(find.text(pickupFaceReassignedText), findsOneWidget);
      expect(find.byType(RideShell), findsNothing, reason: 'left the ride');
      expect(find.text('HOME'), findsWidgets);
      await shell.teardown(tester);
    });

    testWidgets('late: try again — the OTP opens after the next check matches', (tester) async {
      final answers = [
        {'matched': false, 'late': true},
        {'matched': true},
      ];
      var n = 0;
      PickupFaceCheck.capture = (ctx, id, sec) async => answers[n++];
      await open(tester, status: 'arrived', checks: [{'required': true, 'attemptId': 'att-1', 'deadlineSec': 120}]);
      await shell.act(() => _pumpFor(tester, 300));
      expect(find.text(pickupFaceLateText), findsOneWidget);
      expect(otpButton(tester).enabled, isFalse);
      expect(find.byType(RideShell), findsOneWidget, reason: 'late is not a cancel');
      await shell.act(() async {
        await tester.ensureVisible(find.byKey(const Key('pickup-face-verify')));
        await tester.tap(find.byKey(const Key('pickup-face-verify')));
        await _pumpFor(tester, 500);
      });
      expect(n, 2);
      expect(otpButton(tester).enabled, isTrue);
      await shell.teardown(tester);
    });

    testWidgets('the start refused with FACE_CHECK_REQUIRED: the check, then the same OTP again', (tester) async {
      var cameras = 0;
      PickupFaceCheck.capture = (ctx, id, sec) async { cameras++; return {'matched': true}; };
      var starts = 0;
      final log = await open(tester, status: 'arrived', checks: [
        {'required': false},
        {'required': true, 'attemptId': 'att-2', 'deadlineSec': 90},
      ], more: (req) async {
        if (req.url.path.endsWith('/start')) {
          return starts++ == 0
              ? _json({'error': 'Face check needed', 'code': 'FACE_CHECK_REQUIRED'}, 409)
              : _json({'success': true});
        }
        return null;
      });
      await shell.act(() async {
        await tester.ensureVisible(find.byKey(const Key('start-otp-button')));
        await tester.tap(find.byKey(const Key('start-otp-button')));
        await _pumpFor(tester, 500);
        await tester.enterText(find.byType(TextField), '4821');
        await tester.tap(find.text('Start'));
        await _pumpFor(tester, 1500);
      });
      final sentStarts = log.where((c) => c.url.path.endsWith('/start')).toList();
      expect(sentStarts, hasLength(2));
      expect(sentStarts.map((c) => c.body['otp']), ['4821', '4821']);
      expect(cameras, 1);
      expect(tester.widget<Text>(find.byKey(const Key('trip-phase-chip'))).data, 'ON RIDE');
      await shell.teardown(tester);
    });

    testWidgets('mid-trip: no face check at all any more (the 45 s poll is gone)', (tester) async {
      var cameras = 0;
      PickupFaceCheck.capture = (ctx, id, sec) async { cameras++; return {'matched': true}; };
      final log = await open(tester, status: 'ongoing', checks: [{'required': true, 'attemptId': 'x', 'deadlineSec': 60}]);
      await shell.act(() async {
        for (var i = 0; i < 100; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
      });
      expect(log.where((c) => c.url.path.endsWith('/face-check')), isEmpty);
      expect(cameras, 0);
      await shell.teardown(tester);
    });

    testWidgets('the trip screen shows "No internet" and the fake-location banner', (tester) async {
      PickupFaceCheck.capture = (ctx, id, sec) async => {'matched': true};
      MockLocation.blocked.value = true;
      await open(tester, status: 'ongoing', checks: [{'required': false}]);
      NetStatus.failed();
      NetStatus.failed();
      await tester.pump();
      expect(find.byKey(const ValueKey('no_internet_banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('mock_location_banner')), findsOneWidget);
      expect(find.text(mockLocationText), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ══ C3 / C7: start refusals ═══════════════════════════════════════════════
  group('C3 / C7 start refusals', () {
    test('NOT_AT_PICKUP: "Reach the pickup point first (X m away)"', () {
      expect(rideActionError({'code': 'NOT_AT_PICKUP', 'distanceM': 340}), 'Reach the pickup point first (340 m away)');
      expect(rideActionError({'code': 'NOT_AT_PICKUP', 'distanceM': 1450}), 'Reach the pickup point first (1.4 km away)');
      expect(rideActionError({'code': 'NOT_AT_PICKUP'}), 'Reach the pickup point first');
      expect(rideActionError({'code': 'MOCK_LOCATION', 'error': 'x'}), mockLocationText);
    });

    Future<List<RideState>> start(Map<String, dynamic> reply, int code) async {
      _api = (r) => _is(r, 'POST', '/start') ? _json(reply, code) : null;
      final states = <RideState>[];
      await _withApi(() async {
        final bloc = RideBloc()..currentRide = shell.ride();
        final sub = bloc.stream.listen(states.add);
        bloc.add(StartRideEvent('4821'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await sub.cancel();
        await bloc.close();
      });
      return states;
    }

    test('NOT_AT_PICKUP is a start refusal with the distance — not a wrong OTP', () async {
      final s = await start({'error': 'Not at pickup', 'code': 'NOT_AT_PICKUP', 'distanceM': 340}, 409);
      expect(s.single, isA<StartRefusedState>());
      expect((s.single as StartRefusedState).message, 'Reach the pickup point first (340 m away)');
    });

    test('MOCK_LOCATION on start: refused, and the fake-location banner goes up', () async {
      final s = await start({'error': 'Fake location', 'code': 'MOCK_LOCATION'}, 403);
      expect((s.single as StartRefusedState).message, mockLocationText);
      expect(MockLocation.blocked.value, isTrue);
    });

    test('FACE_CHECK_REQUIRED keeps the OTP for after the check', () async {
      final s = await start({'error': 'x', 'code': 'FACE_CHECK_REQUIRED'}, 409);
      expect(s.single, isA<FaceCheckRequiredState>());
      expect((s.single as FaceCheckRequiredState).otp, '4821');
    });

    test('a wrong OTP is still a wrong OTP', () async {
      final s = await start({'error': 'Invalid OTP', 'code': 'OTP_INVALID', 'attemptsLeft': 2}, 400);
      expect(s.single, isA<OtpErrorState>());
    });
  });

  // ══ C6: no offline / logout during a ride ═════════════════════════════════
  group('C6 not during a ride', () {
    test('only accepted / arrived / ongoing hold the driver', () async {
      for (final (status, busy) in [('accepted', true), ('arrived', true), ('ongoing', true), ('completed', false), (null, false)]) {
        _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active(status) : null;
        expect(await _withApi(hasActiveRide), busy, reason: '$status');
      }
      // No connection: unknown — the server decides (409 ACTIVE_RIDE).
      expect(await hasActiveRide(), isFalse);
    });

    test('Logout during a ride: refused, still signed in, the server not told offline', () async {
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active('arrived') : null;
      final why = await _withApi(() => Session.logout());
      expect(why, activeRideBlockText);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      expect(await DriverApiService.getToken(), 't');
      expect(stops, 0);
    });

    test("Logout refused by the server's 409 ACTIVE_RIDE: still signed in", () async {
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'error': 'x', 'code': 'ACTIVE_RIDE', 'rideId': 'r1'}, 409);
        return null;
      };
      expect(await _withApi(() => Session.logout()), activeRideBlockText);
      expect(await DriverApiService.getToken(), 't');
    });

    test('Logout with no ride: offline on the server, signed out', () async {
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      };
      expect(await _withApi(() => Session.logout()), isNull);
      expect(_body(_sent('POST', '/auth/driver/online').single)['isOnline'], false);
      expect(await DriverApiService.getToken(), isNull);
    });

    test('"Log out from all devices" during a ride: refused before anything is sent', () async {
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active('ongoing') : null;
      final res = await _withApi(() => Session.logoutAll());
      expect(res, {'error': activeRideBlockText, 'code': activeRideCode});
      expect(_sent('POST', '/auth/driver/logout-all'), isEmpty);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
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

    test('Go offline during a ride: refused and still online', () async {
      final (bloc, states) = await goOffline((r) => _is(r, 'GET', '/rides/driver/active') ? _active('ongoing') : null);
      expect(states.whereType<ActiveRideBlockedState>(), hasLength(1));
      expect(states.whereType<OnlineStatusChanged>(), isEmpty);
      expect(bloc.isOnline, isTrue);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      expect(stops, 0, reason: 'the online service keeps running');
      await bloc.close();
    });

    test("Go offline refused by the server's 409: still online", () async {
      final (bloc, states) = await goOffline((r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'error': 'x', 'code': 'ACTIVE_RIDE'}, 409);
        return null;
      });
      expect(states.whereType<ActiveRideBlockedState>(), hasLength(1));
      expect(bloc.isOnline, isTrue);
      await bloc.close();
    });

    test('Go offline with no ride: offline as before', () async {
      final (bloc, states) = await goOffline((r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      });
      expect(states.whereType<OnlineStatusChanged>().single.isOnline, isFalse);
      expect(bloc.isOnline, isFalse);
      expect(stops, 1);
      await bloc.close();
    });

    testWidgets('Account → Logout during a ride: the dialog says why; still on Account', (tester) async {
      _phone(tester, const Size(400, 2400));
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active('ongoing') : _json({});
      await _withApi(() async {
        await tester.pumpWidget(_app(const AccountPage(), routes: {'/login': (_) => const Scaffold(body: Text('LOGIN'))}));
        await tester.pump();
        await tester.ensureVisible(find.text('Logout'));
        await tester.tap(find.text('Logout'));
        await _pumpFor(tester, 300);
        await tester.tap(find.widgetWithText(ElevatedButton, 'Logout'));
        await _pumpFor(tester, 500);
      });
      expect(find.byKey(const ValueKey('active_ride_blocked')), findsOneWidget);
      expect(find.text(activeRideBlockText), findsOneWidget);
      expect(find.text('LOGIN'), findsNothing);
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      await _teardown(tester);
    });
  });

  // ══ C7: fake GPS ══════════════════════════════════════════════════════════
  group('C7 fake GPS', () {
    test('every position sent says whether it is fake', () async {
      _api = (r) => _json({'success': true});
      await _withApi(() async {
        await DriverApiService.updateLocation(23.0, 72.5, mocked: true);
        await DriverApiService.setOnline(true, 23.0, 72.5, true);
        await DriverApiService.setOnline(false);
        MockLocation.note(_pos(mocked: true));
        await arriveAtPickup('ride-1', at: null);
        await DriverApiService.completeRide('ride-1');
        await DriverApiService.startRide('ride-1', '1234');
      });
      expect(_body(_sent('POST', '/auth/driver/location').single), {'lat': 23.0, 'lng': 72.5, 'mocked': true});
      final online = _sent('POST', '/auth/driver/online').map(_body).toList();
      expect(online.first, {'isOnline': true, 'lat': 23.0, 'lng': 72.5, 'mocked': true});
      expect(online.last, {'isOnline': false}, reason: 'no position, nothing to flag');
      expect(_body(_sent('POST', '/rides/ride-1/arrived').single), {'mocked': true});
      expect(_body(_sent('POST', '/rides/ride-1/complete').single), {'mocked': true});
      expect(_body(_sent('POST', '/rides/ride-1/start').single)['mocked'], isTrue);
    });

    test('the background / trip ping sends the fix\'s own flag', () async {
      _api = (r) => _json({'success': true});
      await _withApi(() => pushFreshLocation(_pos(mocked: true)));
      expect(_body(_sent('POST', '/auth/driver/location').single)['mocked'], isTrue);
      expect(MockLocation.lastMocked, isTrue);
      resetLocationThrottle();
      await _withApi(() => pushFreshLocation(_pos()));
      expect(_body(_sent('POST', '/auth/driver/location').last)['mocked'], isFalse);
      expect(MockLocation.lastMocked, isFalse);
    });

    test('403 MOCK_LOCATION raises the banner; a real position taken clears it', () async {
      _api = (r) => _body(r)['mocked'] == true
          ? _json({'error': 'Fake location', 'code': 'MOCK_LOCATION'}, 403)
          : _json({'success': true});
      await _withApi(() => DriverApiService.updateLocation(23, 72, mocked: true));
      expect(MockLocation.blocked.value, isTrue);
      await _withApi(() => DriverApiService.updateLocation(23, 72, mocked: false));
      expect(MockLocation.blocked.value, isFalse);
    });

    testWidgets('the banner: shown while blocked, gone after', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Column(children: [MockLocationBanner()]))));
      expect(find.text(mockLocationText), findsNothing);
      MockLocation.blocked.value = true;
      await tester.pump();
      expect(find.text(mockLocationText), findsOneWidget);
      MockLocation.blocked.value = false;
      await tester.pump();
      expect(find.text(mockLocationText), findsNothing);
    });

    test('the online notification says so while blocked', () {
      final n = onlineNotificationFor(mocked: true);
      expect(n.title, mockNotificationTitle);
      expect(n.text, mockLocationText);
    });
  });

  // ══ Batch D8: daily ride-cancel limit ══════════════════════════════════════
  group('D8 daily cancel limit', () {
    test('the refusal text: counts in the driver\'s words, Hindi too', () {
      final res = {'error': 'x', 'code': 'CANCEL_LIMIT', 'cancelsToday': 3, 'limit': 3};
      expect(cancelLimitText(res), 'You cancelled 3 rides today. The daily limit is 3. You can go online again tomorrow.');
      expect(goOnlineRefusedText(Map.of(res)), cancelLimitText(res));
      // Numbers missing: the plain line.
      expect(cancelLimitText({'code': 'CANCEL_LIMIT'}), cancelLimitOfflineText);
      L10n.debugSet('hi');
      try {
        expect(cancelLimitText(res), contains('3'));
        expect(cancelLimitText(res), isNot(contains('You cancelled')));
        expect(cancelLimitOfflineText.tr, isNot(cancelLimitOfflineText));
        expect('Daily cancel limit reached'.tr, isNot('Daily cancel limit reached'));
      } finally {
        L10n.debugSet('en');
      }
    });

    test('GO refused with CANCEL_LIMIT: still offline, nothing started, the reason', () async {
      _api = (r) {
        if (_is(r, 'POST', '/auth/driver/online')) {
          return _json({'error': 'limit', 'code': 'CANCEL_LIMIT', 'cancelsToday': 4, 'limit': 3}, 409);
        }
        return null;
      };
      final states = <HomeState>[];
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc();
        bloc.stream.listen(states.add);
        bloc.add(ToggleOnlineEvent(true));
        await _settle(bloc);
      });
      final f = states.whereType<GoOnlineFailedState>().single;
      expect(f.code, cancelLimitCode);
      expect(f.message, contains('4 rides today'));
      expect(bloc.isOnline, isFalse);
      expect(starts, 0);
      await bloc.close();
    });
  });

  // ══ C8: expired documents ═════════════════════════════════════════════════
  group('C8 expired documents', () {
    test('the refusal is read: name (or type) and expiry', () {
      final docs = expiredDocsOf({
        'code': 'DOCS_EXPIRED',
        'docs': [
          {'type': 'dl', 'name': 'Driving licence', 'expiry': '2026-12-10T00:00:00.000Z'},
          {'type': 'puc', 'expiry': null},
          'junk',
        ],
      });
      expect(docs.map((d) => d.name), ['Driving licence', 'puc']);
      expect(docs.first.expiry, isNotNull);
      expect(docs.last.expiry, isNull);
      expect(expiredDocsOf({'code': 'DOCS_EXPIRED'}), isEmpty);
    });

    test('GO refused with DOCS_EXPIRED: still offline, nothing started, the list for the dialog', () async {
      _api = (r) {
        if (_is(r, 'POST', '/auth/driver/online')) {
          return _json({'error': 'Documents expired', 'code': 'DOCS_EXPIRED', 'docs': [
            {'type': 'rc', 'name': 'RC', 'expiry': '2026-12-01T00:00:00.000Z'},
          ]}, 409);
        }
        return null;
      };
      final states = <HomeState>[];
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc();
        bloc.stream.listen(states.add);
        bloc.add(ToggleOnlineEvent(true));
        await _settle(bloc);
      });
      expect(states.whereType<DocsExpiredState>().single.docs.single.name, 'RC');
      expect(bloc.isOnline, isFalse);
      expect(starts, 0);
      expect((await SharedPreferences.getInstance()).getBool('driver_online'), isNot(true));
      await bloc.close();
    });

    testWidgets('the dialog lists them, and "Update documents" opens the documents page', (tester) async {
      _phone(tester, const Size(400, 900));
      await tester.pumpWidget(MaterialApp(
        routes: {'/documents': (_) => const Scaffold(body: Text('DOCUMENTS'))},
        home: Builder(builder: (context) => Scaffold(body: ElevatedButton(
          onPressed: () => showDocsExpiredDialog(context, [
            ExpiredDoc(type: 'dl', name: 'Driving licence', expiry: DateTime(2026, 12, 10)),
            const ExpiredDoc(type: 'insurance', name: 'Insurance'),
          ]),
          child: const Text('open'),
        ))),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('docs_expired_dialog')), findsOneWidget);
      expect(find.text('Driving licence'), findsOneWidget);
      expect(find.text('Insurance'), findsOneWidget);
      expect(find.text('Expired on 10 Dec 2026'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('docs_expired_open')));
      await tester.pumpAndSettle();
      expect(find.text('DOCUMENTS'), findsOneWidget);
    });
  });

  // ══ C9: "Rider didn't pay cash?" ══════════════════════════════════════════
  group('C9 cash not paid', () {
    test('offered for completed cash rides within 48 hours', () {
      final now = DateTime(2026, 12, 14, 12);
      bool open(String mode, Duration ago, {bool completed = true}) =>
          cashReportOpen(completed: completed, paymentMode: mode, completedAt: now.subtract(ago), now: now);
      expect(open('cash', const Duration(hours: 2)), isTrue);
      expect(open('cash', const Duration(hours: 47, minutes: 59)), isTrue);
      expect(open('cash', const Duration(hours: 49)), isFalse);
      expect(open('online', const Duration(hours: 2)), isFalse);
      expect(open('cash', const Duration(hours: 2), completed: false), isFalse);
      expect(cashReportOpen(completed: true, paymentMode: 'cash', completedAt: null), isTrue, reason: 'the server checks');
    });

    Future<void> openButton(WidgetTester tester, {bool already = false}) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
          child: CashNotPaidButton(rideId: 'ride-9', alreadyReported: already)))));
    }

    testWidgets('confirm → POST → "Reported. Our team will contact you."', (tester) async {
      _api = (r) => _is(r, 'POST', '/rides/ride-9/cash-not-paid') ? _json({'ok': true, 'ticketId': 't1'}) : null;
      await _withApi(() async {
        await openButton(tester);
        await tester.tap(find.text("Rider didn't pay cash?"));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('cash_not_paid_confirm')), findsOneWidget);
        expect(_calls, isEmpty, reason: 'nothing before the driver confirms');
        await tester.tap(find.byKey(const ValueKey('cash_not_paid_send')));
        await _pumpFor(tester, 400);
      });
      expect(_sent('POST', '/rides/ride-9/cash-not-paid'), hasLength(1));
      expect(find.descendant(of: find.byType(SnackBar), matching: find.text(cashNotPaidDoneText)), findsOneWidget);
      expect(find.byKey(const ValueKey('cash_not_paid_reported')), findsOneWidget);
      expect(find.byKey(const ValueKey('cash_not_paid_button')), findsNothing, reason: 'once');
    });

    testWidgets('a second report: "Already reported"', (tester) async {
      _api = (r) => _json({'ok': true, 'already': true});
      await _withApi(() async {
        await openButton(tester);
        await tester.tap(find.byKey(const ValueKey('cash_not_paid_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cash_not_paid_send')));
        await _pumpFor(tester, 400);
      });
      expect(find.text(cashNotPaidAlreadyText), findsOneWidget);
    });

    testWidgets('refused (past 48 h): the reason, and the button stays', (tester) async {
      _api = (r) => _json({'error': 'Reports are accepted for 48 hours after the ride'}, 400);
      await _withApi(() async {
        await openButton(tester);
        await tester.tap(find.byKey(const ValueKey('cash_not_paid_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('cash_not_paid_send')));
        await _pumpFor(tester, 400);
      });
      expect(find.text('Reports are accepted for 48 hours after the ride'), findsOneWidget);
      expect(find.byKey(const ValueKey('cash_not_paid_button')), findsOneWidget);
    });

    testWidgets('Cancel sends nothing', (tester) async {
      await _withApi(() async {
        await openButton(tester);
        await tester.tap(find.byKey(const ValueKey('cash_not_paid_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      });
      expect(_calls, isEmpty);
    });

    Map<String, dynamic> rec(String mode, Duration ago, [Map<String, dynamic> extra = const {}]) => {
          '_id': 'ride-9', 'status': 'completed', 'service': 'taxi', 'paymentMode': mode,
          'completedAt': DateTime.now().subtract(ago).toUtc().toIso8601String(),
          'createdAt': DateTime.now().subtract(ago + const Duration(minutes: 30)).toUtc().toIso8601String(),
          'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar', 'totalFare': 120, 'fare': 120, ...extra,
        };

    testWidgets('ride history: on a recent cash ride only; "reported" once it is', (tester) async {
      _phone(tester, const Size(420, 2400));
      for (final (raw, shown, reported) in [
        (rec('cash', const Duration(hours: 3)), true, false),
        (rec('online', const Duration(hours: 3)), false, false),
        (rec('cash', const Duration(hours: 60)), false, false),
        (rec('cash', const Duration(hours: 3), {'cashDispute': {'status': 'open'}}), true, true),
      ]) {
        await _withApi(() async {
          await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(raw))));
          await tester.pump();
        });
        expect(find.byType(CashNotPaidButton), shown ? findsOneWidget : findsNothing, reason: '$raw');
        if (shown) {
          expect(find.byKey(const ValueKey('cash_not_paid_reported')), reported ? findsOneWidget : findsNothing);
        }
      }
      await _teardown(tester);
    });

    testWidgets('the collect screen offers it only for a completed ride (with its id)', (tester) async {
      _phone(tester, const Size(420, 1600));
      await _withApi(() async {
        await tester.pumpWidget(_app(const CollectFarePage(amount: 120, rideId: 'ride-9')));
        await tester.pump();
      });
      expect(find.byType(CashNotPaidButton), findsOneWidget);
      await _withApi(() async {
        await tester.pumpWidget(_app(const CollectFarePage(amount: 120)));
        await tester.pump();
      });
      expect(find.byType(CashNotPaidButton), findsNothing);
      await _teardown(tester);
    });
  });

  // ══ Fix 1: precise location ═══════════════════════════════════════════════
  group('fix 1 precise location', () {
    test('"Approximate" is caught; precise, no permission or an error is not', () async {
      LocationService.permissionImpl = () async => LocationPermission.whileInUse;
      LocationService.accuracyImpl = () async => LocationAccuracyStatus.reduced;
      expect(await LocationService.isApproximate(), isTrue);
      LocationService.accuracyImpl = () async => LocationAccuracyStatus.precise;
      expect(await LocationService.isApproximate(), isFalse);
      LocationService.permissionImpl = () async => LocationPermission.denied;
      LocationService.accuracyImpl = () async => LocationAccuracyStatus.reduced;
      expect(await LocationService.isApproximate(), isFalse);
      LocationService.permissionImpl = () async => LocationPermission.always;
      LocationService.accuracyImpl = () async => throw PlatformException(code: 'x');
      expect(await LocationService.isApproximate(), isFalse);
    });

    test('GO with "Approximate": not online, the server not told, the explanation', () async {
      LocationService.accuracyImpl = () async => LocationAccuracyStatus.reduced;
      final states = <HomeState>[];
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc();
        bloc.stream.listen(states.add);
        bloc.add(ToggleOnlineEvent(true));
        await _settle(bloc);
      });
      expect(states.whereType<PreciseLocationNeededState>(), hasLength(1));
      expect(_sent('POST', '/auth/driver/online'), isEmpty);
      expect(starts, 0);
      expect(bloc.isOnline, isFalse);
      await bloc.close();
    });

    testWidgets('the dialog explains and opens the app settings', (tester) async {
      var opened = 0;
      PreciseLocationDialog.openSettings = () async => opened++;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
          body: ElevatedButton(onPressed: () => showPreciseLocationDialog(context), child: const Text('open'))))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(preciseLocationText), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('precise_location_settings')));
      await tester.pumpAndSettle();
      expect(opened, 1);
    });
  });

  // ══ Fix 2: location switched off while online ═════════════════════════════
  group('fix 2 location off', () {
    test('the switch is followed while online; stopped, no banner', () async {
      final ctrl = StreamController<ServiceStatus>();
      GpsWatch.statusStream = () => ctrl.stream;
      GpsWatch.isEnabled = () async => true;
      await GpsWatch.start();
      expect(GpsWatch.watching, isTrue);
      expect(GpsWatch.off.value, isFalse);
      ctrl.add(ServiceStatus.disabled);
      await Future<void>.delayed(Duration.zero);
      expect(GpsWatch.off.value, isTrue);
      ctrl.add(ServiceStatus.enabled);
      await Future<void>.delayed(Duration.zero);
      expect(GpsWatch.off.value, isFalse);
      ctrl.add(ServiceStatus.disabled);
      await Future<void>.delayed(Duration.zero);
      GpsWatch.stop();
      expect(GpsWatch.off.value, isFalse);
      expect(GpsWatch.watching, isFalse);
      await ctrl.close();
    });

    test('already off when going online: off at once', () async {
      GpsWatch.isEnabled = () async => false;
      await GpsWatch.start();
      expect(GpsWatch.off.value, isTrue);
      GpsWatch.stop();
    });

    testWidgets('the red banner', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Column(children: [GpsOffBanner()]))));
      expect(find.text(gpsOffText), findsNothing);
      GpsWatch.off.value = true;
      await tester.pump();
      expect(find.text(gpsOffText), findsOneWidget);
      GpsWatch.off.value = false;
      await tester.pump();
      expect(find.text(gpsOffText), findsNothing);
    });

    test('the online notification says so; back to normal after', () {
      expect(onlineNotificationFor(gpsOff: true).title, gpsOffText);
      expect(onlineNotificationFor(gpsOff: true).text, gpsOffNotificationText);
      expect(onlineNotificationFor().title, onlineNotificationTitle);
    });

    test('minimised with location off: no position tried, the task knows', () async {
      GpsWatch.isEnabled = () async => false;
      final h = RideAlertTaskHandler();
      await _withApi(() => h.locateOnce());
      expect(h.gpsOff, isTrue);
      expect(_sent('POST', '/auth/driver/location'), isEmpty);
      GpsWatch.isEnabled = () async => true;
      await _withApi(() => h.locateOnce());
      expect(h.gpsOff, isFalse);
      expect(_sent('POST', '/auth/driver/location'), hasLength(1));
    });
  });

  // ══ Fix 3: the background poll ════════════════════════════════════════════
  group('fix 3 background poll', () {
    Map<String, dynamic> req(String id, DateTime offer) => {
          'id': id, 'service': 'taxi', 'riderName': 'Rahul', 'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar',
          'fare': 85, 'totalFare': 85, 'distance': 6.2, 'paymentMode': 'cash', 'status': 'pending',
          'offeredToMe': true, 'offerExpiresAt': offer.toUtc().toIso8601String(),
        };

    test('backoff: 4 s, then 8, 16, capped at 30', () {
      expect([for (var i = 0; i <= 5; i++) backgroundPollDelay(i).inSeconds], [4, 8, 16, 30, 30, 30]);
    });

    test('one poll at a time: a second tick while one is out sends nothing', () async {
      final gate = Completer<http.Response>();
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? gate.future : null;
      final h = RideAlertTaskHandler();
      await _withApi(() async {
        final first = h.pollOnce();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(h.polling, isTrue);
        await h.pollOnce();
        expect(_sent('GET', '/rides/driver/pending'), hasLength(1));
        gate.complete(_json({'rides': []}));
        await first;
      });
      expect(h.polling, isFalse);
    });

    test('failures back off; a good answer resets it', () async {
      var fail = true;
      _api = (r) => _is(r, 'GET', '/rides/driver/pending')
          ? (fail ? _json({'error': 'down'}, 503) : _json({'rides': []}))
          : null;
      final h = RideAlertTaskHandler();
      await _withApi(() async {
        await h.pollOnce();
        expect(h.pollFailures, 1);
        expect(h.nextPollAt!.difference(DateTime.now()).inSeconds, inInclusiveRange(7, 8));
        // A tick inside the backoff does not poll.
        h.onRepeatEvent(DateTime.now());
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(_sent('GET', '/rides/driver/pending'), hasLength(1));
        await h.pollOnce();
        expect(h.pollFailures, 2);
        fail = false;
        await h.pollOnce();
      });
      expect(h.pollFailures, 0);
      expect(h.nextPollAt, isNull);
    });

    test('a request declined / timed out in the app never rings from the background', () async {
      final offer = _ms(DateTime.now().add(const Duration(seconds: 20)));
      final msg = DismissedRequests.messageFor('r1', offer);
      DismissedRequests.clear(); // the background isolate has its own copy
      final h = RideAlertTaskHandler();
      h.onReceiveData(msg);
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': [req('r1', offer)]}) : null;
      await _withApi(() => h.pollOnce());
      expect(_shown, isEmpty);
    });

    test('the app sends each dismissal to the background task', () {
      final sent = <String>[];
      DismissedRequests.onDismiss = (id, at) => sent.add(DismissedRequests.messageFor(id, at));
      DismissedRequests.dismiss('r2', offerExpiresAt: DateTime.fromMillisecondsSinceEpoch(1765700000000));
      expect(sent, ['dismissed|r2|1765700000000']);
    });

    test('an offer already rung that comes back is shown again silently; a new offer rings', () async {
      final a = _ms(DateTime.now().add(const Duration(seconds: 20)));
      var rides = [req('r1', a)];
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': rides}) : null;
      final h = RideAlertTaskHandler();
      Map specifics(MethodCall c) => (c.arguments as Map)['platformSpecifics'] as Map;
      await _withApi(() async {
        await h.pollOnce();
        expect(_shown, hasLength(1));
        expect(specifics(_shown.last)['silent'], isFalse);
        expect(specifics(_shown.last)['fullScreenIntent'], isTrue);
        rides = [];
        await h.pollOnce(); // gone for a moment: taken down
        rides = [req('r1', a)];
        await h.pollOnce();
        expect(_shown, hasLength(2));
        expect(specifics(_shown.last)['silent'], isTrue, reason: 'not rung twice');
        expect(specifics(_shown.last)['fullScreenIntent'], isFalse);
        rides = [];
        await h.pollOnce();
        rides = [req('r1', a.add(const Duration(seconds: 30)))]; // offered again
        await h.pollOnce();
      });
      expect(_shown, hasLength(3));
      expect(specifics(_shown.last)['silent'], isFalse);
      expect(specifics(_shown.last)['icon'], statusBarIcon, reason: 'fix 7');
    });

    test('on a ride (the feed says busy, or the trip screen opens): the position every tick', () async {
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': [], 'busy': true}) : null;
      final h = RideAlertTaskHandler();
      await _withApi(() => h.pollOnce());
      expect(h.tripActive, isTrue);
      _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': []}) : null;
      await _withApi(() => h.pollOnce());
      expect(h.tripActive, isFalse);
      h.onReceiveData(tripOnMessage);
      expect(h.tripActive, isTrue);
      h.onReceiveData(tripOffMessage);
      expect(h.tripActive, isFalse);
      expect(tripLocationEveryTicks, 1);
      expect(locationEveryTicks, 4, reason: 'idle rate unchanged');
    });
  });

  // ══ Fix 5: "online" restored only if recent ═══════════════════════════════
  group('fix 5 online only if recent', () {
    test('recent = within 30 minutes (a stamp from the future is not trusted)', () {
      final now = DateTime(2026, 12, 14, 12);
      int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
      expect(OnlineSeen.recentAt(null, now), isFalse);
      expect(OnlineSeen.recentAt(ago(const Duration(minutes: 10)), now), isTrue);
      expect(OnlineSeen.recentAt(ago(const Duration(minutes: 30)), now), isTrue);
      expect(OnlineSeen.recentAt(ago(const Duration(minutes: 31)), now), isFalse);
      expect(OnlineSeen.recentAt(ago(const Duration(minutes: -2)), now), isTrue);
      expect(OnlineSeen.recentAt(ago(const Duration(minutes: -10)), now), isFalse);
    });

    test('touch / clear', () async {
      await OnlineSeen.touch();
      expect(await OnlineSeen.isRecent(), isTrue);
      await OnlineSeen.clear();
      expect(await OnlineSeen.isRecent(), isFalse);
    });

    Future<(HomeBloc, List<HomeState>)> reopen({required Duration lastOnline, String? ride}) async {
      SharedPreferences.setMockInitialValues({
        'driver_token': 't', 'driver_online': true,
        OnlineSeen.key: DateTime.now().subtract(lastOnline).millisecondsSinceEpoch,
      });
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active(ride);
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      };
      final states = <HomeState>[];
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc();
        bloc.stream.listen(states.add);
        bloc.add(LoadHomeDataEvent());
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      return (bloc, states);
    }

    test('reopened 2 hours later: offline (here and on the server), and said', () async {
      final (bloc, states) = await reopen(lastOnline: const Duration(hours: 2));
      expect(states.whereType<OnlineRestoreExpiredState>(), hasLength(1));
      expect(bloc.isOnline, isFalse);
      expect(starts, 0);
      expect(_sent('POST', '/auth/driver/online').map(_body).single, {'isOnline': false});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('driver_online'), isFalse);
      await bloc.close();
    });

    test('reopened 10 minutes later: online again, as before', () async {
      final (bloc, states) = await reopen(lastOnline: const Duration(minutes: 10));
      expect(states.whereType<OnlineRestoreExpiredState>(), isEmpty);
      expect(bloc.isOnline, isTrue);
      expect(starts, 1);
      expect(_body(_sent('POST', '/auth/driver/online').single)['isOnline'], isTrue);
      await bloc.close();
    });

    test('a ride in progress always resumes, however long ago', () async {
      final (bloc, states) = await reopen(lastOnline: const Duration(hours: 5), ride: 'ongoing');
      expect(states.whereType<OnlineRestoreExpiredState>(), isEmpty);
      expect(bloc.isOnline, isTrue);
      expect(starts, 1);
      await bloc.close();
    });

    test('back in front after a long time with the service gone: offline', () async {
      final (bloc, _) = await reopen(lastOnline: const Duration(minutes: 5));
      expect(bloc.isOnline, isTrue);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(OnlineSeen.key, DateTime.now().subtract(const Duration(hours: 1)).millisecondsSinceEpoch);
      final states = <HomeState>[];
      bloc.stream.listen(states.add);
      await _withApi(() async {
        bloc.add(ResumeCheckEvent());
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      expect(states.whereType<OnlineRestoreExpiredState>(), hasLength(1));
      expect(bloc.isOnline, isFalse);
      await bloc.close();
    });

    test('resumed: the online service restarts only if online recently', () async {
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true,
          OnlineSeen.key: DateTime.now().subtract(const Duration(hours: 3)).millisecondsSinceEpoch});
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _active() : _json({});
      await _withApi(() => Session.onResumed());
      expect(starts, 0);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true,
          OnlineSeen.key: DateTime.now().millisecondsSinceEpoch});
      await _withApi(() => Session.onResumed());
      expect(starts, 1);
    });

    test('going online stamps it; going offline clears it', () async {
      _api = (r) {
        if (_is(r, 'GET', '/rides/driver/active')) return _active();
        if (_is(r, 'POST', '/auth/driver/online')) return _json({'success': true});
        return null;
      };
      late HomeBloc bloc;
      await _withApi(() async {
        bloc = HomeBloc();
        bloc.add(ToggleOnlineEvent(true));
        await _settle(bloc);
      });
      expect(bloc.isOnline, isTrue);
      expect(await OnlineSeen.isRecent(), isTrue);
      await _withApi(() async {
        bloc.add(ToggleOnlineEvent(false));
        await _settle(bloc);
      });
      expect(bloc.isOnline, isFalse);
      expect((await SharedPreferences.getInstance()).getInt(OnlineSeen.key), isNull);
      await bloc.close();
    });
  });

  // ══ Fix 6: files left on the phone ════════════════════════════════════════
  group('fix 6 files', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('gora_fix6_'));
    tearDown(() {
      try { root.deleteSync(recursive: true); } catch (_) {}
    });

    test('a photo is deleted once used', () async {
      final f = File('${root.path}/face.jpg')..writeAsBytesSync([1, 2, 3]);
      await TempFiles.delete(XFile(f.path));
      expect(f.existsSync(), isFalse);
      await TempFiles.delete(XFile('${root.path}/missing.jpg')); // never throws
      await TempFiles.delete(null);
    });

    test('sign-out clears the cache folder and the saved invoices, nothing else', () async {
      final cache = Directory('${root.path}/cache')..createSync();
      final docs = Directory('${root.path}/docs')..createSync();
      File('${cache.path}/face_123.jpg').writeAsBytesSync([1]);
      Directory('${cache.path}/image_picker').createSync();
      File('${cache.path}/image_picker/dl_front.jpg').writeAsBytesSync([1]);
      File('${cache.path}/chat_1.m4a').writeAsBytesSync([1]);
      final invoice = File('${docs.path}/Gora_ride_invoice_ABC123.pdf')..writeAsBytesSync([1]);
      final other = File('${docs.path}/settings.json')..writeAsStringSync('{}');
      TempFiles.cacheDir = () async => cache;
      TempFiles.documentsDir = () async => docs;
      await Session.clearSession();
      expect(cache.existsSync(), isTrue);
      expect(cache.listSync(), isEmpty);
      expect(invoice.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
    });

    testWidgets('the face photo is deleted after it is sent — and when the upload fails', (tester) async {
      _phone(tester, const Size(411, 914));
      for (final uploadWorks in [true, false]) {
        final path = '${root.path}/shot_$uploadWorks.jpg';
        File(path).writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);
        FaceCameraView.debugCapture = () async =>
            XFile.fromData(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]), name: 'face.jpg', path: path);
        FaceService.analyzerOverride = (p) async => FaceShot(
              faces: 1, yaw: 2, pitch: 1, leftEyeOpen: 0.95, rightEyeOpen: 0.93,
              box: const Rect.fromLTWH(140, 180, 200, 260), image: const Size(480, 640),
              vector: List<double>.generate(20, (i) => (i - 10) / 10),
            );
        _api = (r) => _is(r, 'POST', '/upload')
            ? (uploadWorks ? _json({'url': '/api/files/f.jpg'}) : _json({'error': 'too big'}, 413))
            : _json({'matched': true});
        await _withApi(() async {
          await tester.pumpWidget(MaterialApp(home: FaceSingleCapturePage(
            title: 'Identity check', subtitle: 'x',
            submit: (v, u) async => {'matched': true},
          )));
          await _pumpFor(tester, 300);
          await tester.tap(find.byKey(const ValueKey('face_shutter')));
          await _pumpFor(tester, 1200);
        });
        expect(File(path).existsSync(), isFalse, reason: 'upload ${uploadWorks ? 'ok' : 'failed'}');
        await _teardown(tester);
      }
    });
  });

  // ══ Fix 7 / 8: status-bar icon, manifest ══════════════════════════════════
  group('fix 7 / 8 Android', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync().replaceAll('\r\n', '\n');

    test('library permissions nothing uses are removed; a camera is not required', () {
      for (final p in ['NFC', 'USE_BIOMETRIC', 'USE_FINGERPRINT', 'READ_BASIC_PHONE_STATE']) {
        expect(manifest, matches(RegExp('android\\.permission\\.$p"\\s+tools:node="remove"')), reason: p);
      }
      expect(manifest, matches(RegExp(r'android\.hardware\.camera\.any"\s+android:required="false"\s+tools:replace="android:required"')));
    });

    test('a one-colour status-bar icon, kept from resource shrinking, used by both notifications', () {
      final icon = File('android/app/src/main/res/drawable/ic_stat_gora.xml').readAsStringSync();
      expect(icon, contains('<vector'));
      final fills = RegExp(r'android:fillColor="([^"]+)"').allMatches(icon).map((m) => m.group(1)).toSet();
      expect(fills, {'#FFFFFFFF'});
      expect(manifest, contains('android:name="$statusBarIconMetaData"'));
      expect(manifest, contains('android:resource="@drawable/ic_stat_gora"'));
      expect(File('android/app/src/main/res/raw/keep.xml').readAsStringSync(), contains('@drawable/ic_stat_gora'));
      expect(statusBarIcon, '@drawable/ic_stat_gora');
      // The service and its restart / boot receivers are as before.
      expect(manifest, contains('RestartReceiver"\n            tools:node="remove"'));
      expect(manifest, isNot(contains('android:stopWithTask')), reason: 'the default (false) on purpose');
    });
  });

  // ══ Fix 9: no internet, Retry ═════════════════════════════════════════════
  group('fix 9 no internet', () {
    test('two calls without a reply: offline; any reply: back', () async {
      Future<void> callDown() => http.runWithClient(
          () => DriverApiService.getActiveRide().catchError((_) => <String, dynamic>{}),
          () => MockClient((r) async => throw http.ClientException('no route')));
      await callDown();
      expect(NetStatus.offline.value, isFalse, reason: 'one blip is not "no internet"');
      await callDown();
      expect(NetStatus.offline.value, isTrue);
      _api = (r) => _json({'error': 'refused'}, 403);
      await _withApi(() => DriverApiService.getActiveRide());
      expect(NetStatus.offline.value, isFalse, reason: 'a refusal is still a reply');
    });

    testWidgets('the banner', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Column(children: [NoInternetBanner()]))));
      expect(find.text(noInternetText), findsNothing);
      NetStatus.failed();
      NetStatus.failed();
      await tester.pump();
      expect(find.text(noInternetText), findsOneWidget);
      NetStatus.reached();
      await tester.pump();
      expect(find.text(noInternetText), findsNothing);
    });

    testWidgets('leaderboard: an error is not "No data" — Retry loads it', (tester) async {
      var up = false;
      _api = (r) => _is(r, 'GET', '/rides/driver/leaderboard')
          ? (up
              ? _json({'zone': 'Ahmedabad', 'entries': [{'rank': 1, 'name': 'Suresh', 'rides': 12, 'earnings': 2400, 'isMe': true}]})
              : _json({'error': 'down'}, 503))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const LeaderboardPage()));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('load_failed')), findsOneWidget);
        expect(find.text('No data yet'), findsNothing);
        up = true;
        await tester.tap(find.byKey(const ValueKey('load_retry')));
        await _pumpFor(tester, 300);
      });
      expect(find.byKey(const ValueKey('load_failed')), findsNothing);
      expect(find.text('Suresh (You)'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('notifications: an error is not "No notifications" — Retry loads them', (tester) async {
      var up = false;
      _api = (r) => _is(r, 'GET', '/auth/driver/notifications')
          ? (up
              ? _json({'notifications': [{'id': 'n1', 'title': 'Welcome', 'body': 'Hello', 'type': 'broadcast'}]})
              : _json({'error': 'down'}, 503))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const NotificationPage()));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('load_failed')), findsOneWidget);
        expect(find.text('No notifications'), findsNothing);
        up = true;
        await tester.tap(find.byKey(const ValueKey('load_retry')));
        await _pumpFor(tester, 300);
      });
      expect(find.text('Welcome'), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ Hindi for every new line ══════════════════════════════════════════════
  test('every new line has Hindi (the constants shown through .tr too)', () {
    final lines = [
      mockLocationText, gpsOffText, gpsOffNotificationText, mockNotificationTitle, preciseLocationText,
      onlineRestoreExpiredText, activeRideBlockText, noInternetText, noInternetDetail, loadFailedTitle, loadFailedText,
      pickupFaceReassignedText, pickupFaceLateText, pickupFaceFailedText, pickupFaceNeededText, pickupFaceNeededDetail,
      cashNotPaidLabel, cashNotPaidDoneText, cashNotPaidAlreadyText, cashNotPaidConfirmTitle, cashNotPaidConfirmBody,
      'Reach the pickup point first ({d} away)', 'Expired on {date}',
    ];
    for (final l in lines) {
      expect(hiStrings[l], isNotNull, reason: l);
      expect(hiStrings[l]!.contains('ट्रिप') || hiStrings[l]!.contains('यात्रा'), isFalse, reason: l);
    }
    L10n.debugSet('hi');
    expect(activeRideBlockText.tr, 'पहले अपनी मौजूदा राइड पूरी या कैंसिल करें');
    expect('Reach the pickup point first ({d} away)'.trf({'d': '340 m'}), 'पहले पिकअप पॉइंट पर पहुँचें (340 m दूर)');
  });
}

/// The start / OTP button on the trip sheet, and whether it can be tapped.
class PrimaryButtonProbe {
  final WidgetTester tester;
  PrimaryButtonProbe(this.tester);
  bool get enabled => tester.widget<PrimaryButton>(find.byKey(const Key('start-otp-button'))).onTap != null;
}
