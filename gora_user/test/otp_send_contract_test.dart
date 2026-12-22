import 'dart:async';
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
import 'package:customer_app/utils/otp_send.dart';
import 'package:customer_app/utils/sms_otp.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 20 (review 2026-12-22): with a slow SMS gateway the app said it could
// not reach Gora while the SMS arrived anyway; the retry then hit the resend
// cooldown, so the OTP screen never opened.
//
// send-otp is NEVER called for real here: every request goes to a MockClient
// that answers as the server would (goraadmin app/api/auth/user/send-otp).
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// The fake's answer to send-otp: a response, or a function that throws or
/// never answers.
late Future<http.Response> Function() sendOtp;
int sends = 0;

MockClient api() => MockClient((req) async {
      if (req.url.path.endsWith('/auth/user/send-otp')) {
        sends++;
        return sendOtp();
      }
      return _json({});
    });

/// An SMS source that never delivers (no plugin in tests).
class _NoSms implements SmsCodeSource {
  @override
  Future<String?> listen() => Completer<String?>().future;
  @override
  Future<void> stop() async {}
}

Future<void> pumpFor(WidgetTester tester, Duration d) async {
  for (var i = 0; i < d.inMilliseconds ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Types the number on the login screen and taps "Send OTP", then waits [wait].
Future<void> sendFromLogin(WidgetTester tester, {Duration wait = const Duration(seconds: 1)}) async {
  await tester.pumpWidget(ChangeNotifierProvider(
    create: (_) => UserProvider(),
    child: const MaterialApp(home: LoginScreen()),
  ));
  await tester.pump();
  await tester.enterText(find.byType(TextField).first, '9876543210');
  await tester.tap(find.text('Send OTP'));
  await pumpFor(tester, wait);
}

String? noticeText(WidgetTester tester) {
  final f = find.descendant(of: find.byKey(const ValueKey('otp-notice')), matching: find.byType(Text));
  return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
}

String resendText(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: find.byKey(const ValueKey('otp-resend')), matching: find.byType(Text)))
    .data!;

Future<void> done(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  final realSms = SmsOtp.source;
  setUp(() {
    sends = 0;
    SharedPreferences.setMockInitialValues({});
    SmsOtp.source = _NoSms();
  });
  tearDown(() => SmsOtp.source = realSms);

  group('login → send OTP', () {
    testWidgets('200: the OTP screen opens, resend in 0:30', (tester) async {
      sendOtp = () async => _json({'success': true, 'message': 'OTP sent'});
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsOneWidget);
        expect(resendText(tester), anyOf('Resend code in 0:30', 'Resend code in 0:29'));
        expect(noticeText(tester), isNull);
        await done(tester);
      }, api);
      expect(sends, 1);
    });

    testWidgets('200 pending (slow gateway): the OTP screen opens and says the SMS may take a minute', (tester) async {
      sendOtp = () async => _json({'success': true, 'pending': true});
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsOneWidget);
        expect(noticeText(tester), 'The SMS may take a minute to arrive.');
        await done(tester);
      }, api);
    });

    testWidgets('no answer at all (the request times out): the OTP screen opens anyway, with the resend timer',
        (tester) async {
      sendOtp = () => Completer<http.Response>().future; // the gateway never answers
      await http.runWithClient(() async {
        await sendFromLogin(tester, wait: const Duration(seconds: 21));
        expect(find.byType(OtpScreen), findsOneWidget, reason: 'the SMS may still arrive');
        expect(noticeText(tester), "We couldn't confirm the SMS was sent. If it arrives, enter the code here.");
        expect(resendText(tester), startsWith('Resend code in 0:'));
        expect(find.textContaining("Can't reach Gora"), findsNothing);
        await done(tester);
      }, api);
      expect(sends, 1, reason: 'no automatic second send (it would only hit the cooldown)');
    });

    testWidgets('the connection drops after sending: the OTP screen opens', (tester) async {
      sendOtp = () async => throw http.ClientException('Connection closed before full header was received');
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsOneWidget);
        await done(tester);
      }, api);
    });

    testWidgets('the proxy gives up (504 page): the OTP screen opens', (tester) async {
      sendOtp = () async => http.Response('<html>504 Gateway Time-out</html>', 504);
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsOneWidget);
        await done(tester);
      }, api);
    });

    testWidgets('OTP_COOLDOWN with otpSent: the OTP screen opens, resend after retryAfter', (tester) async {
      sendOtp = () async => _json({
            'error': 'Please wait a few seconds before requesting another OTP',
            'code': 'OTP_COOLDOWN', 'retryAfter': 18, 'otpSent': true,
          }, 429);
      await http.runWithClient(() async {
        await sendFromLogin(tester, wait: const Duration(milliseconds: 300));
        expect(find.byType(OtpScreen), findsOneWidget);
        expect(resendText(tester), anyOf('Resend code in 0:18', 'Resend code in 0:17'));
        expect(noticeText(tester), 'An OTP was sent a moment ago. Enter it here.');
        await pumpFor(tester, const Duration(seconds: 19));
        expect(resendText(tester), "Didn't receive code? Resend");
        await done(tester);
      }, api);
    });

    testWidgets('OTP_RATE_LIMIT: stays on login and says how long to wait', (tester) async {
      sendOtp = () async => _json({'error': 'Too many OTP requests. Try again in a few minutes.', 'code': 'OTP_RATE_LIMIT', 'retryAfter': 540}, 429);
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsNothing);
        expect(find.text('Too many OTP requests. Try again in 9 min.'), findsOneWidget);
        await done(tester);
      }, api);
    });

    testWidgets('an old server (no codes): its 429 is shown in its own words and the screen does not open',
        (tester) async {
      sendOtp = () async => _json({'error': 'Please wait a few seconds before requesting another OTP'}, 429);
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsNothing);
        expect(find.text('Please wait a few seconds before requesting another OTP'), findsOneWidget);
        await done(tester);
      }, api);
    });

    testWidgets('the gateway refused (502 with the reason): its words, no OTP screen', (tester) async {
      sendOtp = () async => _json({'error': 'Failed to send OTP'}, 502);
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsNothing);
        expect(find.byKey(const ValueKey('otp-send-problem')), findsOneWidget);
        await done(tester);
      }, api);
    });

    testWidgets('no connection at all (the request never left): stays on login, says so', (tester) async {
      sendOtp = () async => throw http.ClientException("Failed host lookup: 'gora.example'");
      await http.runWithClient(() async {
        await sendFromLogin(tester);
        expect(find.byType(OtpScreen), findsNothing);
        expect(find.text("Can't reach Gora right now. Check your internet and try again."), findsOneWidget);
        await done(tester);
      }, api);
    });
  });

  group('OTP screen → resend', () {
    Future<void> openAndResend(WidgetTester tester) async {
      await tester.pumpWidget(ChangeNotifierProvider(
        create: (_) => UserProvider(),
        child: const MaterialApp(home: OtpScreen(phone: '9876543210', resendAfter: Duration(seconds: 2))),
      ));
      await pumpFor(tester, const Duration(seconds: 3));
      expect(resendText(tester), "Didn't receive code? Resend");
      await tester.tap(find.byKey(const ValueKey('otp-resend')));
      await pumpFor(tester, const Duration(milliseconds: 500));
    }

    testWidgets('OTP_COOLDOWN on resend: the wait starts again from retryAfter, the code already sent stands',
        (tester) async {
      sendOtp = () async => _json({'error': 'wait', 'code': 'OTP_COOLDOWN', 'retryAfter': 12, 'otpSent': true}, 429);
      await http.runWithClient(() async {
        await openAndResend(tester);
        expect(resendText(tester), anyOf('Resend code in 0:12', 'Resend code in 0:11'));
        expect(find.text('An OTP was sent a moment ago. Enter it here.'), findsWidgets);
        await done(tester);
      }, api);
    });

    testWidgets('a resend that gets no answer: the timer runs again (the SMS may arrive)', (tester) async {
      sendOtp = () async => throw TimeoutException('slow');
      await http.runWithClient(() async {
        await openAndResend(tester);
        expect(resendText(tester), startsWith('Resend code in 0:'));
        expect(noticeText(tester), "We couldn't confirm the SMS was sent. If it arrives, enter the code here.");
        await done(tester);
      }, api);
    });

    testWidgets('OTP_RATE_LIMIT on resend: the wait is said, resend waits that long', (tester) async {
      sendOtp = () async => _json({'error': 'Too many', 'code': 'OTP_RATE_LIMIT', 'retryAfter': 90}, 429);
      await http.runWithClient(() async {
        await openAndResend(tester);
        expect(find.text('Too many OTP requests. Try again in 2 min.'), findsOneWidget);
        expect(resendText(tester), anyOf('Resend code in 1:30', 'Resend code in 1:29'));
        await done(tester);
      }, api);
    });
  });

  group('the answer, read', () {
    test('codes and old answers', () {
      expect(otpSendResultOf({'success': true}).outcome, OtpSendOutcome.sent);
      expect(otpSendResultOf({'success': true}).resendAfter, const Duration(seconds: 30));
      final cool = otpSendResultOf({'code': 'OTP_COOLDOWN', 'retryAfter': 7, 'otpSent': true, 'httpStatus': 429});
      expect(cool.outcome, OtpSendOutcome.cooldown);
      expect(cool.resendAfter, const Duration(seconds: 7));
      expect(cool.opensOtpScreen, isTrue);
      // A cooldown that does not say an OTP is out: not a reason to open the screen.
      expect(otpSendResultOf({'code': 'OTP_COOLDOWN', 'retryAfter': 7, 'httpStatus': 429}).opensOtpScreen, isFalse);
      expect(otpSendResultOf({'code': 'OTP_RATE_LIMIT', 'retryAfter': 3600, 'httpStatus': 429}).message,
          'Too many OTP requests. Try again in 1 h.');
      expect(otpSendResultOf({'error': 'Too many OTP requests for this number today.', 'httpStatus': 429}).message,
          'Too many OTP requests for this number today.');
      expect(otpSendResultOf({'error': 'Server error (504). Please try again.', 'httpStatus': 504}).outcome,
          OtpSendOutcome.unconfirmed);
      expect(otpSendResultOf({'error': 'Valid 10-digit mobile number required', 'httpStatus': 400}).outcome,
          OtpSendOutcome.refused);
    });

    test('no answer: a timeout or a dropped line may have sent it; no route never did', () {
      expect(otpSendResultOfError(TimeoutException('x')).outcome, OtpSendOutcome.unconfirmed);
      expect(otpSendResultOfError(http.ClientException('Connection reset by peer')).outcome, OtpSendOutcome.unconfirmed);
      expect(otpSendResultOfError(http.ClientException("Failed host lookup: 'api'")).outcome, OtpSendOutcome.offline);
      expect(otpSendResultOfError(http.ClientException('Network is unreachable')).outcome, OtpSendOutcome.offline);
    });

    test('waits read as seconds, minutes, hours', () {
      expect(formatOtpWait(const Duration(seconds: 45)), '45 sec');
      expect(formatOtpWait(const Duration(seconds: 61)), '2 min');
      expect(formatOtpWait(const Duration(minutes: 60)), '1 h');
      expect(formatOtpWait(const Duration(minutes: 125)), '2 h 5 min');
    });
  });
}
