import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/auth/pages/driver_otp_page.dart';
import 'package:gora_driver/features/auth/pages/login_page.dart';
import 'package:gora_driver/features/registration/kyc_pending_page.dart';
import 'package:gora_driver/features/registration/personal_details_page.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/google_auth.dart';

// "Continue with Google" on the Gora Captain login: hidden off Android, a
// linked account signs straight in, a new one is linked by the OTP that
// follows (the ticket rides along with verify-otp). No real network / Google.

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response> Function(http.Request req) _api = (_) => _json({});
MockClient get _client => MockClient((req) async {
      _calls.add(req);
      return _api(req);
    });
List<http.Request> _sent(String pathEnd) => _calls.where((r) => r.url.path.endsWith(pathEnd)).toList();
Map<String, dynamic> _bodyOf(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

Widget _app(Widget home, {Object? args}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>(create: (_) => DriverProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          theme: AppTheme.light,
          routes: {
            ...AppRoutes.routes,
            KycPendingPage.route: (_) => const Scaffold(body: Text('KYC PENDING')),
          },
          initialRoute: '/g',
          onGenerateInitialRoutes: (name) => [
            MaterialPageRoute(settings: RouteSettings(name: name, arguments: args), builder: (_) => home),
          ],
        ),
      ),
    );

Future<void> _pumpFor(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  while (tester.takeException() != null) {}
}

Future<void> _tapGoogle(WidgetTester tester) async {
  final b = find.byKey(const ValueKey('google-sign-in'));
  await tester.ensureVisible(b);
  await tester.tap(b);
  await _pumpFor(tester, 300);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _calls.clear();
    _api = (_) => _json({});
  });

  testWidgets('no Google button where it is not available', (tester) async {
    _size(tester);
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester);
      expect(find.byKey(const ValueKey('google-sign-in')), findsNothing);
      expect(find.byKey(const ValueKey('login_continue')), findsOneWidget);
      await _teardown(tester);
    }, () => _client);
  });

  testWidgets('closing the picker calls nothing', (tester) async {
    _size(tester);
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => null;
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester);
      await _tapGoogle(tester);
      expect(_sent('/auth/driver/google'), isEmpty);
      expect(find.byKey(const ValueKey('google-link-note')), findsNothing);
      await _teardown(tester);
    }, () => _client);
  });

  testWidgets('new Google account: link note → OTP with the ticket → personal details prefilled', (tester) async {
    _size(tester);
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'g-id';
    _api = (r) {
      final p = r.url.path;
      if (p.endsWith('/auth/driver/google')) {
        return _json({'needPhone': true, 'googleTicket': 'tk-1', 'email': 'ravi@gmail.com', 'name': 'Ravi Kumar'});
      }
      if (p.endsWith('/send-otp')) return _json({'success': true});
      if (p.endsWith('/verify-otp')) {
        return _json({
          'token': 'drv-session',
          'driver': {'_id': 'd1', 'phone': '9876543210', 'email': 'ravi@gmail.com', 'status': 'pending', 'registrationStep': 'otp'},
          'registrationStep': 'otp',
          'google': 'linked',
        });
      }
      return _json({});
    };
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester);
      await _tapGoogle(tester);
      expect(_bodyOf(_sent('/auth/driver/google').single)['idToken'], 'g-id');
      expect(find.byKey(const ValueKey('google-link-note')), findsOneWidget);
      expect(find.textContaining('ravi@gmail.com'), findsOneWidget);
      expect(find.byKey(const ValueKey('google-sign-in')), findsNothing);

      await tester.enterText(find.byKey(const ValueKey('login_phone')), '9876543210');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('login_continue')));
      await _pumpFor(tester, 800);
      expect(find.byType(DriverOtpPage), findsOneWidget);
      // The OTP screen still shows the number it was sent to.
      expect(find.textContaining('98765'), findsWidgets);

      for (var i = 0; i < 6; i++) {
        await tester.enterText(find.byKey(ValueKey('otp_box_$i')), '${i + 1}');
        await tester.pump();
      }
      await _pumpFor(tester, 800);
      final sent = _bodyOf(_sent('/verify-otp').single);
      expect(sent['googleTicket'], 'tk-1');
      expect(sent['phone'], '9876543210');
      expect(sent['otp'], '123456');
      expect(await DriverApiService.getToken(), 'drv-session');

      expect(find.byType(PersonalDetailsPage), findsOneWidget);
      final fields = tester.widgetList<TextField>(find.byType(TextField)).map((f) => f.controller?.text).toList();
      expect(fields, contains('Ravi Kumar'));
      expect(fields, contains('ravi@gmail.com'));
      expect(find.byKey(const ValueKey('google-link-result')), findsOneWidget);
      await _teardown(tester);
    }, () => _client);
  });

  testWidgets('linked Google account signs straight in (KYC pending here)', (tester) async {
    _size(tester);
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'g-id';
    _api = (r) => r.url.path.endsWith('/auth/driver/google')
        ? _json({
            'token': 'drv-2',
            'via': 'google',
            'driver': {'_id': 'd2', 'phone': '9123456789', 'status': 'pending', 'registrationStep': 'submitted'},
            'registrationStep': 'submitted',
          })
        : _json({});
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester);
      await _tapGoogle(tester);
      await _pumpFor(tester, 500);
      expect(_sent('/send-otp'), isEmpty);
      expect(_sent('/verify-otp'), isEmpty);
      expect(find.text('KYC PENDING'), findsOneWidget);
      expect(await DriverApiService.getToken(), 'drv-2');
      await _teardown(tester);
    }, () => _client);
  });

  testWidgets('a refused Google token shows the server words, nothing saved', (tester) async {
    _size(tester);
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'bad';
    _api = (r) => r.url.path.endsWith('/auth/driver/google')
        ? _json({'error': 'Google sign-in failed. Please try again or use your phone number.', 'code': 'GOOGLE_TOKEN_INVALID'}, 401)
        : _json({});
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester);
      await _tapGoogle(tester);
      expect(find.text('Google sign-in failed. Please try again or use your phone number.'), findsOneWidget);
      expect(await DriverApiService.getToken(), isNull);
      expect(find.byType(LoginPage), findsOneWidget);
      await _teardown(tester);
    }, () => _client);
  });

  testWidgets('a picker error is shown in words, phone sign-in stays', (tester) async {
    _size(tester);
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => throw const GoogleAuthError('Google sign-in is not available right now. Please use your phone number.');
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester);
      await _tapGoogle(tester);
      expect(find.text('Google sign-in is not available right now. Please use your phone number.'), findsOneWidget);
      expect(_sent('/auth/driver/google'), isEmpty);
      await _teardown(tester);
    }, () => _client);
  });

  testWidgets('a plain OTP sign-in sends no ticket and does not prefill', (tester) async {
    _size(tester);
    _api = (r) => r.url.path.endsWith('/verify-otp')
        ? _json({
            'token': 'drv-3',
            'driver': {'_id': 'd3', 'phone': '9876543210', 'email': 'old@x.com', 'name': 'Old Name', 'status': 'pending', 'registrationStep': 'otp'},
            'registrationStep': 'otp',
          })
        : _json({});
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const DriverOtpPage(), args: '9876543210'));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.enterText(find.byKey(ValueKey('otp_box_$i')), '${i + 1}');
        await tester.pump();
      }
      await _pumpFor(tester, 800);
      expect(_bodyOf(_sent('/verify-otp').single).containsKey('googleTicket'), isFalse);
      expect(find.byType(PersonalDetailsPage), findsOneWidget);
      final fields = tester.widgetList<TextField>(find.byType(TextField)).map((f) => f.controller?.text).toList();
      expect(fields, isNot(contains('Old Name')));
      expect(find.byKey(const ValueKey('google-link-result')), findsNothing);
      await _teardown(tester);
    }, () => _client);
  });
}
