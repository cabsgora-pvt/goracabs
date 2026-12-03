import 'package:flutter/foundation.dart';
import 'package:smart_auth/smart_auth.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Reading the login OTP from the SMS on Android ("automatic feed otp").
//
// The SMS User Consent API: Android shows the driver the one SMS that arrived
// and asks "Allow Gora Captain to read this message?"; on Allow the app gets
// its text. Unlike the SMS Retriever API it needs no app hash in the message —
// which matters, because the OTP SMS is a fixed DLT-registered template that
// cannot carry one. Same approach as the rider app (gora_user
// lib/utils/sms_otp.dart).
//
// Every failure — no Play services, a denial, the 5-minute timeout, iOS, a
// test without the plugin — just means "no SMS": the driver types the code.
// ─────────────────────────────────────────────────────────────────────────────

/// Something that can hand over the text of the next OTP SMS.
abstract class SmsCodeSource {
  /// The SMS text, or null when there is none (denied, timed out,
  /// unavailable). Never throws.
  Future<String?> listen();

  /// Stops listening. Never throws.
  Future<void> stop();
}

/// The real one: smart_auth's SMS User Consent API, on Android only.
class SmartAuthSmsSource implements SmsCodeSource {
  const SmartAuthSmsSource();

  bool get _supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<String?> listen() async {
    if (!_supported) return null;
    try {
      final res = await SmartAuth.instance.getSmsWithUserConsentApi();
      if (!res.hasData) return null;
      final sms = res.data!.sms;
      return sms.trim().isEmpty ? null : sms;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> stop() async {
    if (!_supported) return;
    try {
      await SmartAuth.instance.removeUserConsentApiListener();
    } catch (_) {}
  }
}

/// A source that never has an SMS (widget tests, where no plugin answers).
class NoSmsSource implements SmsCodeSource {
  const NoSmsSource();
  @override
  Future<String?> listen() async => null;
  @override
  Future<void> stop() async {}
}

/// The OTP screen's source of SMS codes. Swapped out in tests.
class SmsOtp {
  SmsOtp._();
  static SmsCodeSource source = const SmartAuthSmsSource();
}

/// The OTP in an SMS: the first run of 4 to 6 digits standing on its own (not
/// part of a phone number or a longer figure), or null.
String? extractOtpCode(String sms) => RegExp(r'(?<!\d)\d{4,6}(?!\d)').firstMatch(sms)?.group(0);
