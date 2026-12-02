import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/otp_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/sms_otp.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Login OTP read from the SMS on Android ("automatic feed otp"), through the
// SMS User Consent API (smart_auth) — no app hash, so the fixed DLT template
// works as it is. The screen listens from the moment it opens; a received SMS
// fills the boxes and verifies exactly as typed digits do; a denial, a
// timeout or no API at all leave manual entry as it was; leaving the screen
// stops the listener. send-otp is called only as before (the Resend tap).
// ─────────────────────────────────────────────────────────────────────────────

const _sms = 'Your Gora Cabs OTP is 482913. It is valid for 5 minutes. Do not share it with anyone.';

/// A stand-in for the User Consent API: each listen waits for [deliver].
class _FakeSource implements SmsCodeSource {
  final listens = <Completer<String?>>[];
  var stops = 0;
  Object? throwOnListen;

  @override
  Future<String?> listen() {
    if (throwOnListen != null) return Future.error(throwOnListen!);
    final c = Completer<String?>();
    listens.add(c);
    return c.future;
  }

  void deliver(String? sms) => listens.last.complete(sms);

  @override
  Future<void> stop() async => stops++;
}

final _requests = <http.Request>[];
List<http.Request> _hits(String suffix) => _requests.where((r) => r.url.path.endsWith(suffix)).toList();

MockClient _api({bool resendOk = true}) => MockClient((req) async {
      _requests.add(req);
      if (req.url.path.endsWith('/verify-otp')) {
        return http.Response(jsonEncode({'error': 'Invalid OTP'}), 400);
      }
      if (req.url.path.endsWith('/send-otp')) {
        return http.Response(jsonEncode(resendOk ? {'success': true} : {'error': 'Too many OTPs today'}), resendOk ? 200 : 429);
      }
      return http.Response('{}', 200);
    });

Widget _app({ThemeData? theme}) => ChangeNotifierProvider(
      create: (_) => UserProvider(),
      child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: const OtpScreen(phone: '9876543210')),
    );

String _typed(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(const ValueKey('otp-field'))).controller!.text;

void main() {
  late _FakeSource fake;
  final realSource = SmsOtp.source;
  setUp(() {
    _requests.clear();
    SharedPreferences.setMockInitialValues({});
    fake = _FakeSource();
    SmsOtp.source = fake;
  });
  tearDown(() => SmsOtp.source = realSource);

  group('extractOtpCode', () {
    test('the code in our DLT template', () {
      expect(extractOtpCode(_sms), '482913');
    });

    test('the first 4–6 digit run on its own; never part of a phone number or a longer figure', () {
      expect(extractOtpCode('Use 4821 to log in'), '4821');
      expect(extractOtpCode('Code 48213 for Gora'), '48213');
      expect(extractOtpCode('Call 9876543210 if this was not you. OTP: 551204'), '551204');
      expect(extractOtpCode('Ref 12345678 OTP 7788'), '7788');
      expect(extractOtpCode('OTP:123456.'), '123456');
      expect(extractOtpCode('Valid for 5 minutes'), isNull);
      expect(extractOtpCode('no code here'), isNull);
      expect(extractOtpCode(''), isNull);
    });
  });

  group('OTP screen', () {
    testWidgets('listens on open; the SMS fills the boxes and verifies as if typed', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        expect(fake.listens, hasLength(1), reason: 'listening from the start');
        expect(_hits('/send-otp'), isEmpty, reason: 'the screen never sends an OTP by itself');

        fake.deliver(_sms);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(_typed(tester), '482913');
        expect(find.text('4'), findsOneWidget, reason: 'the boxes show the digits');
        expect(find.text('3'), findsOneWidget);
        expect(_hits('/verify-otp'), hasLength(1));
        expect(jsonDecode(_hits('/verify-otp').single.body), {'phone': '9876543210', 'otp': '482913'});
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Invalid OTP'), findsOneWidget, reason: 'the same answer as a typed code');

        // The refused code is not re-sent; a typed one still works.
        await tester.enterText(find.byKey(const ValueKey('otp-field')), '111222');
        await tester.pump(const Duration(milliseconds: 50));
        expect(_hits('/verify-otp'), hasLength(2));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpWidget(const SizedBox());
      }, _api);
      expect(fake.stops, 0, reason: 'nothing left listening once the SMS came');
    });

    for (final (what, outcome) in [('denied / timed out', null), ('an SMS without a code', 'Welcome to Gora Cabs')]) {
      testWidgets('$what: nothing filled, manual entry works', (tester) async {
        await http.runWithClient(() async {
          await tester.pumpWidget(_app());
          await tester.pump();
          fake.deliver(outcome);
          await tester.pump(const Duration(milliseconds: 50));
          expect(_typed(tester), '');
          expect(_hits('/verify-otp'), isEmpty);

          await tester.enterText(find.byKey(const ValueKey('otp-field')), '135790');
          await tester.pump(const Duration(milliseconds: 50));
          expect(_hits('/verify-otp'), hasLength(1));
          expect(jsonDecode(_hits('/verify-otp').single.body)['otp'], '135790');
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpWidget(const SizedBox());
        }, _api);
      });
    }

    testWidgets('a listener that throws changes nothing', (tester) async {
      fake.throwOnListen = PlatformException(code: 'channel-error');
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        await tester.enterText(find.byKey(const ValueKey('otp-field')), '246802');
        await tester.pump(const Duration(milliseconds: 50));
        expect(_hits('/verify-otp'), hasLength(1));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpWidget(const SizedBox());
      }, _api);
    });

    testWidgets('typed before the SMS came: the SMS (allowed by the rider) still fills it in', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        await tester.enterText(find.byKey(const ValueKey('otp-field')), '48');
        await tester.pump();
        fake.deliver(_sms);
        await tester.pump(const Duration(milliseconds: 50));
        expect(_typed(tester), '482913');
        expect(_hits('/verify-otp'), hasLength(1));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpWidget(const SizedBox());
      }, _api);
    });

    testWidgets('leaving the screen stops the listener; a late SMS is ignored', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        expect(fake.stops, 1);
        fake.deliver(_sms);
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }, _api);
      expect(_hits('/verify-otp'), isEmpty);
    });

    testWidgets('after a resend the listener is armed again (send-otp only on the tap)', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        fake.deliver(null); // the first listen timed out
        await tester.pump(const Duration(seconds: 31));
        expect(_hits('/send-otp'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('otp-resend')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(_hits('/send-otp'), hasLength(1));
        expect(fake.listens, hasLength(2), reason: 'listening for the new SMS');
        fake.deliver('Your Gora Cabs OTP is 908172. It is valid for 5 minutes.');
        await tester.pump(const Duration(milliseconds: 50));
        expect(_typed(tester), '908172');
        expect(jsonDecode(_hits('/verify-otp').single.body)['otp'], '908172');
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpWidget(const SizedBox());
      }, _api);
    });

    testWidgets('a refused resend does not arm another listener', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        fake.deliver(null);
        await tester.pump(const Duration(seconds: 31));
        await tester.tap(find.byKey(const ValueKey('otp-resend')));
        await tester.pump(const Duration(milliseconds: 50));
        expect(fake.listens, hasLength(1));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpWidget(const SizedBox());
      }, () => _api(resendOk: false));
    });

    testWidgets('iOS: the field asks for the one-time code', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pump();
        final f = tester.widget<TextField>(find.byKey(const ValueKey('otp-field')));
        expect(f.autofillHints, [AutofillHints.oneTimeCode]);
        expect(f.keyboardType, TextInputType.number);
        await tester.pumpWidget(const SizedBox());
      }, _api);
    });

    for (final dark in [false, true]) {
      testWidgets('Hindi at 320 px, ${dark ? 'dark' : 'light'}: filled by SMS, no overflow', (tester) async {
        L10n.debugSet('hi');
        addTearDown(() => L10n.debugSet('en'));
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme));
          await tester.pump();
          expect(find.text('OTP डालें'), findsOneWidget);
          fake.deliver(_sms);
          await tester.pump(const Duration(milliseconds: 50));
          expect(_typed(tester), '482913');
          expect(tester.takeException(), isNull);
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpWidget(const SizedBox());
        }, _api);
      });
    }
  });

  group('the smart_auth adapter', () {
    const channel = 'dev.flutter.pigeon.smart_auth.SmartAuthApi.getSmsWithUserConsentApi';
    const removeChannel = 'dev.flutter.pigeon.smart_auth.SmartAuthApi.removeUserConsentListener';
    const codec = StandardMessageCodec();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() {
      messenger.setMockMessageHandler(channel, null);
      messenger.setMockMessageHandler(removeChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    test('the default source is the User Consent API one', () {
      expect(realSource, isA<SmartAuthSmsSource>());
    });

    test('Android: the SMS text comes back from the plugin', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      Object? asked;
      messenger.setMockMessageHandler(channel, (msg) async {
        asked = codec.decodeMessage(msg);
        return codec.encodeMessage([_sms]);
      });
      expect(await const SmartAuthSmsSource().listen(), _sms);
      expect(asked, [null], reason: 'no sender filter');
    });

    test('Android: a failure, a denial or a timeout is just "no SMS"', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMessageHandler(
          channel, (msg) async => codec.encodeMessage(['error', 'ConsentBroadcastReceiver Timeout', null]));
      expect(await const SmartAuthSmsSource().listen(), isNull);
      // No plugin answering at all.
      messenger.setMockMessageHandler(channel, (msg) async => null);
      expect(await const SmartAuthSmsSource().listen(), isNull);
      // Stopping never throws either.
      messenger.setMockMessageHandler(removeChannel, (msg) async => null);
      await const SmartAuthSmsSource().stop();
    });

    test('iOS: never touches the plugin', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      var called = false;
      messenger.setMockMessageHandler(channel, (msg) async {
        called = true;
        return codec.encodeMessage([_sms]);
      });
      expect(await const SmartAuthSmsSource().listen(), isNull);
      expect(called, isFalse);
    });
  });
}
