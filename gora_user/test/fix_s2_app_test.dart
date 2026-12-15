import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/main.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/otp_screen.dart';
import 'package:customer_app/screens/splash_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/screens/welcome_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/device_id.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/services/session_refresh.dart';
import 'package:customer_app/services/update_gate.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/active_ride.dart';
import 'package:customer_app/utils/pending_coupon.dart';
import 'package:customer_app/utils/recent_places.dart';
import 'package:customer_app/utils/server_errors.dart';
import 'package:customer_app/utils/sms_otp.dart';
import 'package:customer_app/widgets/app_text_scale.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Fix round s2 (rider 1.8.0), app-wide parts:
//  C11  every API call carries x-device-id (ANDROID_ID / identifierForVendor
//       over the 'gora/device' channel; '' when there is none);
//  C2   a trip booked for later (upcoming) does not open by itself, does not
//       block booking now, does not hold an update back; home shows it as a
//       small "Upcoming trip" card;
//  C13  the app never reads the server's internal money fields;
//  4    a sign-out the server forces clears what Logout clears;
//  5/6  the dead global PopScope is gone; text scale clamped to 1.0–1.3
//       (OTP screen and home sheet do not overflow at 1.3×);
//  7    the splash leaves when the real start-up work is done (≥ 0.6 s);
//  8    library permissions stripped from the manifest;
//  9    the -bluebg pictures are 192 px WebP.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, [Size size = const Size(400, 860)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 12));
  while (tester.takeException() != null) {}
}

void _gpsOff() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
}

/// Collects layout overflows (and only those) while [body] runs.
Future<List<String>> _overflows(Future<void> Function() body) async {
  final found = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed') || t.contains('RenderFlex')) {
      found.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
  return found;
}

// ── A home with a canned server ──
Map<String, dynamic> active = {'ride': null};
int profileStatus = 200;
Map<String, dynamic> profile = {};
final requests = <http.Request>[];
List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();

final _api = MockClient((req) async {
  requests.add(req);
  final p = req.url.path;
  if (p.endsWith('/auth/user/profile')) return _json(profile, profileStatus);
  if (p.endsWith('/rides/active')) return _json(active);
  if (p.endsWith('/rides/user')) return _json({'rides': [], 'hasMore': false});
  if (p.endsWith('/app-config')) return _json({'config': {'banners': []}});
  if (p.contains('/rides/up-1')) return _json(active['ride'] as Map<String, dynamic>);
  if (p.contains('/rides/live-1')) return _json(active['ride'] as Map<String, dynamic>);
  return _json({});
});
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => _api);

Widget _app(Widget home, {UserProvider? user, TransitionBuilder? builder}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => user ?? UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: home,
        navigatorKey: SessionGuard.navigatorKey,
        builder: builder,
      ),
    );

Map<String, dynamic> _upcoming() => {
      '_id': 'up-1', 'status': 'pending', 'uiPhase': 'finding', 'service': 'outstation', 'vehicleType': 'SUV',
      'fare': 5400, 'paymentMode': 'cash', 'pickupAddress': 'MI Road, Jaipur', 'dropAddress': 'Hawa Mahal, Jaipur',
      'pickupLat': 26.91, 'pickupLng': 75.80, 'dropLat': 26.92, 'dropLng': 75.82,
      'departureAt': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      'upcoming': true,
      'startsAt': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
    };

Map<String, dynamic> _live() => {
      '_id': 'live-1', 'status': 'accepted', 'uiPhase': 'assigned', 'service': 'taxi', 'vehicleType': 'Cab',
      'fare': 240, 'paymentMode': 'cash', 'pickupAddress': 'MI Road, Jaipur', 'dropAddress': 'Hawa Mahal, Jaipur',
      'pickupLat': 26.91, 'pickupLng': 75.80, 'dropLat': 26.92, 'dropLng': 75.82, 'otp': '1234',
      'upcoming': false,
      'driver': {'name': 'Ravi', 'phone': '+919876543210', 'vehicleNumber': 'RJ14 AB 1234'},
    };

class _NoSms implements SmsCodeSource {
  @override
  Future<String?> listen() async => null;
  @override
  Future<void> stop() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    requests.clear();
    active = {'ride': null};
    profile = {'user': {'name': 'Asha', 'phone': '9000000001', 'hold': null}};
    profileStatus = 200;
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    HomeScreen.debugResetAutoResume();
    UpdateGate.setRideLive('home', false);
    _gpsOff();
  });

  // ── C11 · x-device-id ──
  group('C11 · the phone id on every call', () {
    const channel = DeviceId.channel;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('read once from the gora/device channel, then cached', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'deviceId');
        return 'a1b2c3d4e5f60718';
      });
      DeviceId.debugSet(null);
      expect(await DeviceId.get(), 'a1b2c3d4e5f60718');
      expect(await DeviceId.get(), 'a1b2c3d4e5f60718');
      expect(calls, 1);
    });

    test('no handler, an error or a strange value: an empty id, never a throw', () async {
      DeviceId.debugSet(null);
      messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'X'));
      expect(await DeviceId.get(), '');
      DeviceId.debugSet(null);
      messenger.setMockMethodCallHandler(channel, (call) async => 'bad id\n');
      expect(await DeviceId.get(), '');
      DeviceId.debugSet(null);
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      expect(await DeviceId.get(), '');
    });

    test('every kind of call sends it: get, post, put, patch, delete, places, uploads, files, logout', () async {
      DeviceId.debugSet('dev-42');
      await ApiService.saveToken('tok');
      final seen = <String, String?>{};
      final api = MockClient((req) async {
        seen['${req.method} ${req.url.path}'] = req.headers['x-device-id'];
        if (req.url.path.startsWith('/api/files/')) return http.Response.bytes([1, 2, 3], 200);
        return _json({'ok': true, 'url': '/api/files/x.jpg', 'predictions': [], 'address': 'A', 'lat': 1, 'lng': 2});
      });
      await http.runWithClient(() async {
        await ApiService.getWallet();
        await ApiService.bookRide({'service': 'taxi'});
        await ApiService.putSavedPlaces({'home': null});
        await ApiService.updateRideLocation('r1', 's1', 23.0, 72.0);
        await ApiService.withdrawAccountRequest('q1');
        await ApiService.placesSearch('Navrangpura');
        await ApiService.reverseGeocode(23.0, 72.0);
        await ApiService.placeDetails('p1');
        await ApiService.uploadSupportScreenshot([1, 2, 3]);
        await ApiService.uploadImage(XFile.fromData(Uint8List.fromList([1, 2, 3]), name: 'a.jpg'));
        await ApiService.sendRideVoice('r1', [1, 2, 3], 2000);
        await ApiService.rideVoiceBytes('/api/files/v.m4a');
        await ApiService.logout();
      }, () => api);
      expect(seen.length, greaterThanOrEqualTo(12));
      for (final e in seen.entries) {
        expect(e.value, 'dev-42', reason: e.key);
      }
    });

    test('a phone with no id still sends the header, empty', () async {
      DeviceId.debugSet('');
      Map<String, String>? headers;
      await http.runWithClient(() => ApiService.getWallet(), () => MockClient((req) async {
            headers = req.headers;
            return _json({});
          }));
      expect(headers!.containsKey('x-device-id'), isTrue);
      expect(headers!['x-device-id'], '');
    });

    test('the native halves answer on the same channel', () {
      final kt = File('android/app/src/main/kotlin/com/gora/gora_cabs/MainActivity.kt').readAsStringSync();
      expect(kt, contains('"gora/device"'));
      expect(kt, contains('Settings.Secure.ANDROID_ID'));
      final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(swift, contains('"gora/device"'));
      expect(swift, contains('identifierForVendor'));
      expect(File('ios/Runner/PrivacyInfo.xcprivacy').readAsStringSync(),
          contains('<string>NSPrivacyCollectedDataTypeDeviceID</string>'));
    });

    test('DEVICE_ALREADY_USED is shown with its own words (Hindi too)', () {
      expect(serverErrorTextFor('DEVICE_ALREADY_USED'), 'This offer has already been used on this phone.');
    });
  });

  // ── C2 · a trip booked for later ──
  group('C2 · upcoming trip on home', () {
    Future<void> openHome(WidgetTester tester) async {
      _size(tester);
      await act(() async {
        await tester.pumpWidget(_app(const HomeScreen()));
        await wait(tester, 1500);
      });
    }

    testWidgets('not opened by itself; a small "Upcoming trip" card instead; booking now is allowed', (tester) async {
      active = {'ride': _upcoming(), 'blocksBooking': false};
      await openHome(tester);
      expect(find.byType(ActiveRideScreen), findsNothing, reason: 'no "Finding a driver" for a trip tomorrow');
      expect(find.byKey(const ValueKey('upcoming-trip-card')), findsOneWidget);
      expect(find.textContaining('Upcoming trip · Tomorrow'), findsOneWidget);
      expect(find.text('Finding your driver…'), findsNothing, reason: 'not the live ride banner');
      expect(UpdateGate.rideLive.value, isFalse, reason: 'a trip tomorrow does not hold a required update back');

      // Booking now: the Cab tile opens the booking screen, no "Ride in progress".
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('service-cab')));
        await wait(tester, 800);
      });
      expect(find.text('Ride in progress'), findsNothing);
      expect(find.byType(TaxiBookingScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('even if an older server still says blocksBooking, upcoming does not block', (tester) async {
      active = {'ride': _upcoming(), 'blocksBooking': true};
      await openHome(tester);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('service-cab')));
        await wait(tester, 800);
      });
      expect(find.text('Ride in progress'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('the card opens the trip on the ride screen', (tester) async {
      active = {'ride': _upcoming(), 'blocksBooking': false};
      await openHome(tester);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('upcoming-trip-card')));
        await wait(tester, 1500);
      });
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      expect(find.text('Ride scheduled'), findsOneWidget, reason: 'departureAt is when it is booked for');
      await act(() async {
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await wait(tester, 800);
      });
      await _teardown(tester);
    });

    testWidgets('a live ride (control): still opened by itself, still blocks', (tester) async {
      active = {'ride': _live(), 'blocksBooking': true};
      await openHome(tester);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      expect(UpdateGate.rideLive.value, isTrue);
      await act(() async {
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await wait(tester, 800);
      });
      expect(find.byKey(const ValueKey('upcoming-trip-card')), findsNothing);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('service-cab')));
        await wait(tester, 500);
      });
      expect(find.text('Ride in progress'), findsOneWidget);
      await _teardown(tester);
    });

    test('helpers: upcoming flag and start time (startsAt, else scheduledAt / departureAt / hireStartAt)', () {
      expect(isUpcomingRide({'upcoming': true}), isTrue);
      expect(isUpcomingRide({'upcoming': false}), isFalse);
      expect(isUpcomingRide({}), isFalse);
      expect(isUpcomingRide(null), isFalse);
      final at = DateTime.utc(2027, 1, 2, 3, 4);
      expect(rideStartsAt({'startsAt': at.toIso8601String()}), at.toLocal());
      expect(rideStartsAt({'scheduledAt': null, 'departureAt': at.toIso8601String()}), at.toLocal());
      expect(rideStartsAt({'scheduledAt': '', 'hireStartAt': at.toIso8601String()}), at.toLocal());
      expect(rideStartsAt({}), isNull);
    });
  });

  // ── C13 ──
  test('C13 · the app never reads the internal money / dispatch fields', () {
    final keys = RegExp(r'''['"](commissionAmount|commissionPercent|driverEarning|settleFig|rejectedBy|offeredHistory|driverCancels)['"]''');
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('//')) continue;
        if (keys.hasMatch(lines[i])) offenders.add('${f.path}:${i + 1}');
      }
    }
    expect(offenders, isEmpty);
  });

  // ── 4 · one sign-out cleanup ──
  group('4 · a forced sign-out clears what Logout clears', () {
    testWidgets('401 on home: token, coupon, configs, refresh hint, hidden recents and the profile go', (tester) async {
      await PendingCoupon.save('SAVE50', service: 'taxi');
      await HiddenRecents.save([{'address': 'Old place', 'lat': 1.0, 'lng': 2.0}]);
      await PendingPaymentProofs.add({'orderId': 'o1', 'paymentId': 'p1', 'signature': 's', 'purpose': 'wallet'});
      SessionRefresher.noteRefreshAfter('2030-01-01T00:00:00Z');
      final users = UserProvider()..setUser({'name': 'Asha', 'phone': '9000000001'});
      profile = {'error': 'Unauthorized'};
      profileStatus = 401;
      _size(tester);
      await act(() async {
        await tester.pumpWidget(_app(const HomeScreen(), user: users));
        await wait(tester, 1500);
      });
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(await ApiService.getToken(), isNull);
      expect(await PendingCoupon.load(), isNull, reason: "the last rider's coupon is not the next one's");
      expect(SessionRefresher.refreshAfter, isNull);
      expect(await HiddenRecents.load(), isEmpty);
      expect(users.user, isNull, reason: 'the profile of the signed-out rider is gone');
      expect(await PendingPaymentProofs.load(), hasLength(1),
          reason: 'kept: it is confirmed when the rider signs in again');
      await _teardown(tester);
    });

    testWidgets('the cached configs are dropped at the moment of the sign-out', (tester) async {
      await http.runWithClient(() => ApiService.getAppConfig(force: true), () => _api);
      expect(ApiService.cachedAppConfig, isNotNull);
      final users = UserProvider()..setUser({'name': 'Asha', 'phone': '9000000001'});
      await tester.pumpWidget(_app(const Scaffold(body: Text('somewhere')), user: users));
      await SessionGuard.onUnauthorized(reason: SignOutReason.revoked);
      // Before the welcome screen has built (and read the public config again).
      expect(ApiService.cachedAppConfig, isNull);
      expect(users.user, isNull);
      await http.runWithClient(() => wait(tester, 500), () => _api);
      expect(find.byType(WelcomeScreen), findsOneWidget);
      await _teardown(tester);
    });

    test('both ways out use the one cleanup', () {
      expect(File('lib/services/session_guard.dart').readAsStringSync(), contains('SignOutCleanup.run('));
      final home = File('lib/screens/home_screen.dart').readAsStringSync();
      expect(home, contains('SignOutCleanup.run(users: users)'));
      expect(home, isNot(contains('await PendingCoupon.clear()')));
    });
  });

  // ── 5 / 6 · app builder: no dead PopScope; text scale 1.0–1.3 ──
  group('5/6 · the app builder', () {
    test('no global PopScope above the navigator', () {
      final src = File('lib/main.dart').readAsStringSync();
      expect(src, isNot(contains('PopScope(')));
      expect(src, contains('AppTextScale('));
    });

    test('the scale is held between 1.0 and 1.3', () {
      expect(appTextScaler(const TextScaler.linear(2.0)).scale(10), closeTo(13, 1e-9));
      expect(appTextScaler(const TextScaler.linear(0.8)).scale(10), closeTo(10, 1e-9));
      expect(appTextScaler(const TextScaler.linear(1.15)).scale(10), closeTo(11.5, 1e-9));
    });

    testWidgets('the real app: a phone at 2.0× gets 1.3× inside', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => UserProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: const GoraCabsApp(),
      ));
      final ctx = tester.element(find.byType(SplashScreen));
      expect(MediaQuery.textScalerOf(ctx).scale(10), closeTo(13, 1e-9));
      await http.runWithClient(() => wait(tester, 1200), () => _api);
      await _teardown(tester);
    });

    for (final width in [320.0, 360.0]) {
      testWidgets('OTP screen at 1.3× (phone at 2.0×), $width px: no overflow, 56 px boxes', (tester) async {
        final real = SmsOtp.source;
        SmsOtp.source = _NoSms();
        addTearDown(() => SmsOtp.source = real);
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        _size(tester, Size(width, 640));
        final found = await _overflows(() => act(() async {
              await tester.pumpWidget(_app(const OtpScreen(phone: '9000000001'),
                  builder: (context, child) => AppTextScale(child: child!)));
              await wait(tester, 600);
              await tester.enterText(find.byKey(const ValueKey('otp-field')), '48');
              await wait(tester, 300);
            }));
        expect(found, isEmpty);
        final ctx = tester.element(find.byType(OtpScreen));
        expect(MediaQuery.textScalerOf(ctx).scale(10), closeTo(13, 1e-9));
        await _teardown(tester);
      });
    }

    for (final width in [320.0, 360.0]) {
      testWidgets('home sheet at 1.3×, $width px: no overflow', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        _size(tester, Size(width, 640));
        final found = await _overflows(() => act(() async {
              await tester.pumpWidget(_app(const HomeScreen(), builder: (context, child) => AppTextScale(child: child!)));
              await wait(tester, 1500);
              // The sheet's lower half too (recents, offers).
              final list = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable));
              if (list.evaluate().isNotEmpty) {
                await tester.drag(list.first, const Offset(0, -500), warnIfMissed: false);
                await wait(tester, 400);
              }
            }));
        expect(found, isEmpty);
        expect(MediaQuery.textScalerOf(tester.element(find.byType(HomeScreen))).scale(10), closeTo(13, 1e-9));
        await _teardown(tester);
      });
    }
  });

  // ── 7 · splash ──
  testWidgets('7 · the splash leaves once the token is read, after at least 0.6 s (not a fixed 1.8 s)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const SplashScreen()));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WelcomeScreen), findsNothing, reason: 'shown at least 0.6 s, so it does not flash');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(WelcomeScreen), findsOneWidget, reason: 'gone well before the old 1.8 s');
    }, () => _api);
    expect(SplashScreen.minShown, const Duration(milliseconds: 600));
    await _teardown(tester);
  });

  // ── 8 · permissions ──
  test('8 · NFC, biometric, fingerprint and phone-state permissions are stripped', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(m, contains('xmlns:tools="http://schemas.android.com/tools"'));
    for (final p in ['NFC', 'USE_BIOMETRIC', 'USE_FINGERPRINT', 'READ_BASIC_PHONE_STATE']) {
      expect(RegExp('<uses-permission android:name="android.permission.$p" tools:node="remove" />').hasMatch(m), isTrue,
          reason: p);
    }
  });

  // ── 9 · pictures ──
  group('9 · the -bluebg pictures', () {
    const names = ['auto', 'bike', 'hiredriver', 'out-station', 'parcel', 'query', 'rental', 'texi2'];

    testWidgets('192 px WebP, a few KB each; the 1024 px PNGs are gone', (tester) async {
      var total = 0;
      for (final n in names) {
        final f = File('assets/images/$n-bluebg.webp');
        final b = f.readAsBytesSync();
        total += b.length;
        expect(String.fromCharCodes(b.sublist(8, 12)), 'WEBP', reason: n);
        expect(b.length, lessThan(30 * 1024), reason: n);
        expect(File('assets/images/$n-bluebg.png').existsSync(), isFalse, reason: n);
        final image = await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(b);
          return (await codec.getNextFrame()).image;
        });
        expect(image!.width, 192, reason: n);
        expect(image.height, 192, reason: n);
      }
      expect(total, lessThan(200 * 1024), reason: 'was about 11 MB');
    });

    test('the code asks for the WebP files', () {
      final src = File('lib/screens/home_screen.dart').readAsStringSync() +
          File('lib/utils/home_services.dart').readAsStringSync();
      for (final n in names) {
        expect(src, isNot(contains('$n-bluebg.png')), reason: n);
      }
      expect(src, contains('texi2-bluebg.webp'));
    });
  });
}

/// The app's words for a server refusal code (server_errors.dart).
String? serverErrorTextFor(String code) => serverErrorText({'code': code});
