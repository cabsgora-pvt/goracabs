import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/login_screen.dart';
import 'package:customer_app/screens/otp_screen.dart';
import 'package:customer_app/screens/signup_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/google_auth.dart';

// "Continue with Google" on the login screen: hidden off Android, a linked
// account signs straight in, a new one is linked by the phone OTP that follows
// (the ticket rides along with verify-otp). No real network or Google.

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  late List<http.Request> calls;
  late Future<http.Response> Function(http.Request req) route;

  MockClient api() => MockClient((req) async {
        calls.add(req);
        return route(req);
      });

  Iterable<http.Request> hits(String suffix) => calls.where((c) => c.url.path.endsWith(suffix));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    route = (_) async => _json({});
  });

  Widget app(Widget home) => ChangeNotifierProvider(
        create: (_) => UserProvider(),
        child: MaterialApp(home: home),
      );

  testWidgets('no Google button where it is not available (iOS / tests)', (tester) async {
    await tester.pumpWidget(app(const LoginScreen()));
    await tester.pump();
    expect(find.byKey(const ValueKey('google-sign-in')), findsNothing);
    expect(find.text('Send OTP'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('closing the Google picker calls nothing', (tester) async {
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => null;
    await http.runWithClient(() async {
      await tester.pumpWidget(app(const LoginScreen()));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('google-sign-in')));
      await tester.tap(find.byKey(const ValueKey('google-sign-in')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(hits('/auth/user/google'), isEmpty);
      expect(find.byKey(const ValueKey('google-link-note')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }, api);
  });

  testWidgets('a Google error is shown and the phone sign-in stays', (tester) async {
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => throw const GoogleAuthError('Google sign-in is not available right now. Please use your phone number.');
    await http.runWithClient(() async {
      await tester.pumpWidget(app(const LoginScreen()));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('google-sign-in')));
      await tester.tap(find.byKey(const ValueKey('google-sign-in')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Google sign-in is not available right now. Please use your phone number.'), findsOneWidget);
      expect(hits('/auth/user/google'), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
    }, api);
  });

  testWidgets('new Google account: link note, then the OTP carries the ticket and sign-up is prefilled', (tester) async {
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'google-id-token';
    route = (req) async {
      final p = req.url.path;
      if (p.endsWith('/auth/user/google')) {
        return _json({'needPhone': true, 'googleTicket': 'ticket-1', 'email': 'asha@gmail.com', 'name': 'Asha Rao'});
      }
      if (p.endsWith('/auth/user/send-otp')) return _json({'success': true});
      if (p.endsWith('/auth/user/verify-otp')) {
        return _json({
          'token': 'session-1',
          'isNewUser': true,
          'google': 'linked',
          'user': {'id': 'u1', 'phone': '9876543210', 'email': 'asha@gmail.com', 'name': null},
        });
      }
      return _json({});
    };
    await http.runWithClient(() async {
      await tester.pumpWidget(app(const LoginScreen()));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('google-sign-in')));
      await tester.tap(find.byKey(const ValueKey('google-sign-in')));
      await tester.pump(const Duration(milliseconds: 50));

      expect(hits('/auth/user/google'), hasLength(1));
      expect(jsonDecode(hits('/auth/user/google').single.body)['idToken'], 'google-id-token');
      expect(find.byKey(const ValueKey('google-link-note')), findsOneWidget);
      expect(find.textContaining('asha@gmail.com'), findsOneWidget);
      // The Google button steps aside while the number is asked for.
      expect(find.byKey(const ValueKey('google-sign-in')), findsNothing);

      await tester.enterText(find.byType(TextField).first, '9876543210');
      await tester.tap(find.text('Send OTP'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.byType(OtpScreen), findsOneWidget);
      expect(tester.widget<OtpScreen>(find.byType(OtpScreen)).googleTicket, 'ticket-1');

      await tester.enterText(find.byKey(const ValueKey('otp-field')), '123456');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final sent = jsonDecode(hits('/auth/user/verify-otp').single.body) as Map;
      expect(sent['googleTicket'], 'ticket-1');
      expect(sent['phone'], '9876543210');

      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.byType(SignupScreen), findsOneWidget);
      final signup = tester.widget<SignupScreen>(find.byType(SignupScreen));
      expect(signup.initialName, 'Asha Rao');
      expect(signup.initialEmail, 'asha@gmail.com');
      expect(find.text('Google account linked. Next time just tap Continue with Google.'), findsOneWidget);
      expect(await ApiService.getToken(), 'session-1');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
    }, api);
  });

  testWidgets('cancelling the link note brings the Google button back', (tester) async {
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'google-id-token';
    route = (req) async => req.url.path.endsWith('/auth/user/google')
        ? _json({'needPhone': true, 'googleTicket': 'ticket-1'})
        : _json({});
    await http.runWithClient(() async {
      await tester.pumpWidget(app(const LoginScreen()));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('google-sign-in')));
      await tester.tap(find.byKey(const ValueKey('google-sign-in')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('your Google account'), findsOneWidget);
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pump();
      expect(find.byKey(const ValueKey('google-link-note')), findsNothing);
      expect(find.byKey(const ValueKey('google-sign-in')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }, api);
  });

  testWidgets('linked Google account signs straight in with the account phone', (tester) async {
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'google-id-token';
    route = (req) async => req.url.path.endsWith('/auth/user/google')
        ? _json({
            'token': 'session-2',
            'isNewUser': false,
            'via': 'google',
            // No name yet: the sign-up form, which is light enough for a test.
            'user': {'id': 'u2', 'phone': '9123456789', 'email': 'x@gmail.com', 'name': ''},
          })
        : _json({});
    await http.runWithClient(() async {
      await tester.pumpWidget(app(const LoginScreen()));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('google-sign-in')));
      await tester.tap(find.byKey(const ValueKey('google-sign-in')));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(hits('/auth/user/send-otp'), isEmpty);
      expect(hits('/auth/user/verify-otp'), isEmpty);
      expect(find.byType(SignupScreen), findsOneWidget);
      expect(tester.widget<SignupScreen>(find.byType(SignupScreen)).phone, '9123456789');
      expect(await ApiService.getToken(), 'session-2');
      await tester.pumpWidget(const SizedBox());
    }, api);
  });

  testWidgets('the server refusing the Google token shows its words', (tester) async {
    GoogleAuth.available = true;
    GoogleAuth.debugIdToken = () async => 'bad';
    route = (req) async => req.url.path.endsWith('/auth/user/google')
        ? _json({'error': 'Google sign-in failed. Please try again or use your phone number.', 'code': 'GOOGLE_TOKEN_INVALID'}, 401)
        : _json({});
    await http.runWithClient(() async {
      await tester.pumpWidget(app(const LoginScreen()));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const ValueKey('google-sign-in')));
      await tester.tap(find.byKey(const ValueKey('google-sign-in')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Google sign-in failed. Please try again or use your phone number.'), findsOneWidget);
      expect(await ApiService.getToken(), isNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
    }, api);
  });
}
