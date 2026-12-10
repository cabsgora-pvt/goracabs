import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/otp_screen.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/screens/signup_screen.dart';
import 'package:customer_app/screens/welcome_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/pending_coupon.dart';
import 'package:customer_app/utils/rating_prompt.dart';
import 'package:customer_app/utils/sms_otp.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Home-screen session fixes:
//  7  a rider who left the sign-up form (account with no name) gets it again
//     on the next start — and after the next OTP login;
//  13 Logout ends the session on the server, settles waiting payment proofs
//     first, forgets this rider's state, and is refused during a ride;
//  18 a trip that ended while the app was closed asks for its rating once.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

Map<String, dynamic> profile = {};
int profileStatus = 200;
Map<String, dynamic> active = {'ride': null};
List<Map<String, dynamic>> history = [];
final requests = <http.Request>[];
List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();

final _ride = <String, dynamic>{
  '_id': 'r1', 'status': 'accepted', 'service': 'taxi', 'vehicleType': 'Cab', 'fare': 240,
  'pickupAddress': 'MI Road, Jaipur', 'dropAddress': 'Hawa Mahal, Jaipur',
  'pickupLat': 26.91, 'pickupLng': 75.80, 'dropLat': 26.92, 'dropLng': 75.82, 'otp': '1234',
  'paymentMode': 'cash', 'driverId': 'd1',
  'driver': {'name': 'Ravi', 'phone': '+919876543210', 'vehicleNumber': 'RJ14 AB 1234'},
};

Future<http.Response> _handle(http.Request req) async {
  requests.add(req);
  final p = req.url.path;
  if (p.endsWith('/auth/user/profile')) return _json(profile, profileStatus);
  if (p.endsWith('/rides/active')) return _json(active);
  if (p.endsWith('/rides/user')) return _json({'rides': history, 'hasMore': false});
  if (p.endsWith('/rides/r1')) return _json(_ride);
  if (p.endsWith('/auth/logout')) return _json({'success': true, 'revoked': true});
  if (p.endsWith('/payment/razorpay/verify')) return _json({'success': true});
  if (p.endsWith('/verify-otp')) return _json(otpAnswer);
  return _json({});
}

Map<String, dynamic> otpAnswer = {};
final _api = MockClient(_handle);
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => _api);

Widget _app(Widget home, {UserProvider? user}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => user ?? UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home, navigatorKey: SessionGuard.navigatorKey),
    );

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 860);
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

Future<void> openHome(WidgetTester tester, {UserProvider? user}) async {
  _size(tester);
  await act(() async {
    await tester.pumpWidget(_app(const HomeScreen(), user: user));
    await wait(tester, 1500);
  });
}

class _NoSms implements SmsCodeSource {
  @override
  Future<String?> listen() async => null;
  @override
  Future<void> stop() async {}
}

String _ago(Duration d) => DateTime.now().toUtc().subtract(d).toIso8601String();

void main() {
  setUp(() {
    requests.clear();
    profile = {'user': {'name': 'Asha', 'phone': '9000000001', 'hold': null}};
    profileStatus = 200;
    active = {'ride': null};
    history = [];
    otpAnswer = {};
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    _gpsOff();
  });

  // ── 7 · sign-up left half way ──
  group('7 · an account with no name gets the sign-up form again', () {
    testWidgets('app start: the profile has no name → the sign-up form, with the phone', (tester) async {
      profile = {'user': {'name': '', 'phone': '9000000001', 'hold': null}};
      await openHome(tester);
      expect(find.byType(SignupScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing, reason: 'home is gone: the form is the only way on');
      expect(tester.widget<SignupScreen>(find.byType(SignupScreen)).phone, '9000000001');
      await _teardown(tester);
    });

    testWidgets('a named rider stays on home', (tester) async {
      await openHome(tester);
      expect(find.byType(SignupScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('a failed profile call never sends anyone to sign-up', (tester) async {
      profile = {'error': 'Server error'};
      profileStatus = 500;
      // What the app holds has no name, but the server has not said so.
      await openHome(tester, user: UserProvider()..setUser({'phone': '9000000001'}));
      expect(find.byType(SignupScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('OTP login of an existing account with no name → the sign-up form', (tester) async {
      final real = SmsOtp.source;
      SmsOtp.source = _NoSms();
      addTearDown(() => SmsOtp.source = real);
      SharedPreferences.setMockInitialValues({});
      otpAnswer = {'token': 'tok', 'isNewUser': false, 'user': {'id': 'u1', 'name': null, 'phone': '9000000001'}};
      _size(tester);
      await act(() async {
        await tester.pumpWidget(_app(const OtpScreen(phone: '9000000001')));
        await tester.enterText(find.byKey(const ValueKey('otp-field')), '123456');
        await wait(tester, 1500);
      });
      expect(find.byType(SignupScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      await _teardown(tester);
    });
  });

  // ── 13 · logout ──
  group('13 · logout', () {
    Future<void> tapLogout(WidgetTester tester) async {
      await act(() async {
        await tester.tap(find.byIcon(Icons.person_rounded));
        await wait(tester, 600);
        await tester.ensureVisible(find.text('Logout'));
        await tester.tap(find.text('Logout'));
        await wait(tester, 400);
        // The confirm dialog's red button.
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Logout')));
        await wait(tester, 1500);
      });
    }

    testWidgets('ends the session on the server, then forgets the rider here', (tester) async {
      await PendingCoupon.save('SAVE50', service: 'taxi');
      await openHome(tester);
      await tapLogout(tester);

      final out = hits('/auth/logout');
      expect(out, hasLength(1), reason: 'the server is told');
      expect(out.single.headers['Authorization'], 'Bearer t', reason: 'sent before the token is dropped');
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(await ApiService.getToken(), isNull);
      expect(await PendingCoupon.load(), isNull, reason: "the last rider's coupon is not the next one's");
      await _teardown(tester);
    });

    testWidgets('a payment proof still waiting is verified first, then forgotten', (tester) async {
      await PendingPaymentProofs.add({
        'orderId': 'order_1', 'paymentId': 'pay_1', 'signature': 'sig', 'purpose': 'wallet',
      });
      await openHome(tester);
      // The app-start retry is off in tests (AppForeground): only logout sends it.
      requests.clear();
      await tapLogout(tester);

      final paths = requests.map((r) => r.url.path).toList();
      final verify = paths.indexWhere((p) => p.endsWith('/payment/razorpay/verify'));
      final logout = paths.indexWhere((p) => p.endsWith('/auth/logout'));
      expect(verify, isNot(-1), reason: 'the proof is sent while the session is still good');
      expect(verify, lessThan(logout));
      expect(jsonDecode(requests[verify].body)['paymentId'], 'pay_1');
      expect(await PendingPaymentProofs.load(), isEmpty);
      expect(find.byType(WelcomeScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('refused while a ride is under way', (tester) async {
      active = {'ride': _ride};
      _size(tester);
      await act(() async {
        await tester.pumpWidget(_app(const HomeScreen()));
        await wait(tester, 1500);
      });
      // The ride screen opens by itself on the first home of an app run only
      // (a static flag, already spent by the tests above when this file runs
      // whole). If it did open, the rider goes back to home.
      if (find.byType(ActiveRideScreen).evaluate().isNotEmpty) {
        await act(() async {
          tester.state<NavigatorState>(find.byType(Navigator).first).pop();
          await wait(tester, 800);
        });
      }
      expect(find.byType(ActiveRideScreen), findsNothing);
      expect(hits('/rides/active'), isNotEmpty, reason: 'home knows the ride from the server');
      await tapLogout(tester);

      expect(find.byKey(const ValueKey('logout-ride-live')), findsOneWidget);
      expect(hits('/auth/logout'), isEmpty);
      expect(find.byType(WelcomeScreen), findsNothing);
      expect(await ApiService.getToken(), 't');
      await _teardown(tester);
    });
  });

  // ── 18 · a trip that ended while the app was closed ──
  group('18 · rating a trip that ended while the app was closed', () {
    Map<String, dynamic> done({Object? rating, Duration ago = const Duration(minutes: 40), String id = 'r9'}) => {
          '_id': id, 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab', 'fare': 240,
          'driverId': 'd1', 'driver': {'name': 'Ravi'}, 'driverRating': rating,
          'completedAt': _ago(ago), 'createdAt': _ago(ago + const Duration(minutes: 30)),
          'paymentMode': 'wallet', 'riderWalletDebit': 240,
        };

    testWidgets('asked once on the next start, with what was paid', (tester) async {
      history = [done()];
      await openHome(tester);
      expect(find.byType(RatingScreen), findsOneWidget);
      expect(find.text('How was your ride with Ravi?'), findsOneWidget);
      expect(find.text('Paid ₹240 from your Gora wallet.'), findsOneWidget);
      expect(await RatingPrompts.asked('r9'), isTrue);

      // Back to home and a fresh start later: not asked again.
      await act(() async {
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await wait(tester, 600);
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await openHome(tester);
      expect(find.byType(RatingScreen), findsNothing);
      await _teardown(tester);
    });

    testWidgets('not for a rated trip, an old one, or when a newer ride came after', (tester) async {
      for (final h in [
        [done(rating: 5)],
        [done(ago: const Duration(days: 2))],
        [{'_id': 'r10', 'status': 'cancelled', 'createdAt': _ago(const Duration(minutes: 5))}, done()],
      ]) {
        history = h;
        await openHome(tester);
        expect(find.byType(RatingScreen), findsNothing, reason: '$h');
        await tester.pumpWidget(const SizedBox.shrink());
      }
      await _teardown(tester);
    });

    testWidgets('a trip already rated from the ride screen on this phone is not asked about', (tester) async {
      history = [done(id: 'r11')];
      // The ride screen's own rating screen opened (the rider skipped it).
      await act(() async {
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ravi', vehicleName: 'Cab', rideId: 'r11')));
        await wait(tester, 300);
      });
      expect(await RatingPrompts.asked('r11'), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await openHome(tester);
      expect(find.byType(RatingScreen), findsNothing);
      await _teardown(tester);
    });

    test('candidate: newest ride only, completed within a day, has a driver, not rated', () {
      final now = DateTime.now();
      expect(RatingPrompts.candidate([done()], now: now)?['_id'], 'r9');
      expect(RatingPrompts.candidate([done(rating: 4)], now: now), isNull);
      expect(RatingPrompts.candidate([done(ago: const Duration(hours: 25))], now: now), isNull);
      expect(RatingPrompts.candidate([{...done(), 'driverId': null, 'driver': null}], now: now), isNull);
      expect(RatingPrompts.candidate([{...done(), 'completedAt': null}], now: now), isNull);
      expect(RatingPrompts.candidate([], now: now), isNull);
    });
  });
}
