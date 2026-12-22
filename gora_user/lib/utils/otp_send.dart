import 'dart:async';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import '../services/api_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Asking for the login OTP (POST /auth/user/send-otp), and what the answer
// means for the rider.
//
// A slow SMS gateway used to make the request time out: the app said it could
// not reach Gora while the SMS arrived anyway, and the retry then hit the 30 s
// resend cooldown — so the OTP screen never opened. The server's answers
// (goraadmin app/api/auth/user/send-otp, 2026-12-22):
//   200 {success: true, pending?: true}            sent (pending: still sending)
//   429 {error, code: 'OTP_COOLDOWN', retryAfter, otpSent: true}
//                                                  one was sent moments ago
//   429 {error, code: 'OTP_RATE_LIMIT', retryAfter} too many requests
// An older server answers with no code: success, or an error to show.
// ─────────────────────────────────────────────────────────────────────────────

/// What became of an OTP request.
enum OtpSendOutcome {
  /// The server sent it (or is still sending it: [OtpSendResult.pending]).
  sent,

  /// No answer after the request went out (a timeout, the connection dropped,
  /// a 504 from the proxy): the SMS may well arrive.
  unconfirmed,

  /// An OTP went out moments ago and is still valid; a new one can be asked
  /// for after [OtpSendResult.wait].
  cooldown,

  /// Too many requests; free again after [OtpSendResult.wait] (when known).
  rateLimited,

  /// The request never left the phone (no connection at all).
  offline,

  /// Any other refusal ([OtpSendResult.error] says why).
  refused,
}

class OtpSendResult {
  final OtpSendOutcome outcome;

  /// How long until a new OTP can be asked for (cooldown / rate limit).
  final Duration? wait;

  /// The server's words for a refusal.
  final String? error;

  /// 200 with `pending`: the gateway was slow and is still sending.
  final bool pending;

  const OtpSendResult(this.outcome, {this.wait, this.error, this.pending = false});

  /// The OTP screen is where the rider goes: a code is, or may be, on its way.
  bool get opensOtpScreen =>
      outcome == OtpSendOutcome.sent || outcome == OtpSendOutcome.unconfirmed || outcome == OtpSendOutcome.cooldown;

  /// How long the OTP screen waits before offering "Resend".
  Duration get resendAfter => outcome == OtpSendOutcome.cooldown && wait != null ? wait! : kOtpResendWait;

  /// A line for the OTP screen, or null for a plain "sent".
  String? get notice => switch (outcome) {
        OtpSendOutcome.unconfirmed => "We couldn't confirm the SMS was sent. If it arrives, enter the code here.".tr,
        OtpSendOutcome.cooldown => 'An OTP was sent a moment ago. Enter it here.'.tr,
        OtpSendOutcome.sent when pending => 'The SMS may take a minute to arrive.'.tr,
        _ => null,
      };

  /// What the rider reads when the OTP screen does not open.
  String get message => switch (outcome) {
        OtpSendOutcome.rateLimited when wait != null =>
          'Too many OTP requests. Try again in {time}.'.trf({'time': formatOtpWait(wait!)}),
        OtpSendOutcome.offline => "Can't reach Gora right now. Check your internet and try again.".tr,
        _ => (error ?? 'Failed to send OTP'.tr),
      };
}

/// The wait before "Resend" after an OTP is sent (the server's cooldown).
const kOtpResendWait = Duration(seconds: 30);

/// The longest resend wait the app accepts from the server.
const _maxCooldown = Duration(minutes: 10);

/// [OtpSendResult] for the server's answer [res].
OtpSendResult otpSendResultOf(Map<String, dynamic> res) {
  if (res['success'] == true) return OtpSendResult(OtpSendOutcome.sent, pending: res['pending'] == true);
  final code = res['code'];
  final secs = res['retryAfter'];
  final wait = secs is num && secs > 0 ? Duration(seconds: secs.ceil()) : null;
  final error = (res['error'] ?? res['message'])?.toString();
  if (code == 'OTP_COOLDOWN' && res['otpSent'] == true) {
    final w = wait == null ? kOtpResendWait : (wait > _maxCooldown ? _maxCooldown : wait);
    return OtpSendResult(OtpSendOutcome.cooldown, wait: w, error: error);
  }
  if (code == 'OTP_RATE_LIMIT') return OtpSendResult(OtpSendOutcome.rateLimited, wait: wait, error: error);
  // The proxy gave up waiting for the server (504 / 408): the send may have
  // happened all the same.
  final status = res['httpStatus'];
  if (status == 504 || status == 408) return OtpSendResult(OtpSendOutcome.unconfirmed, error: error);
  return OtpSendResult(OtpSendOutcome.refused, error: error);
}

/// [OtpSendResult] for a request that got no answer ([e], what it threw).
/// Only an error that shows the request never reached the network (no DNS,
/// no route, refused) is "offline"; a timeout or a dropped connection may
/// have happened after the server sent the SMS.
OtpSendResult otpSendResultOfError(Object e) {
  if (e is TimeoutException) return const OtpSendResult(OtpSendOutcome.unconfirmed);
  final text = (e is http.ClientException ? e.message : e is SocketException ? '${e.message} ${e.osError?.message ?? ''}' : '$e')
      .toLowerCase();
  const neverSent = ['failed host lookup', 'network is unreachable', 'connection refused', 'no route to host', 'no address associated'];
  if (neverSent.any(text.contains)) return const OtpSendResult(OtpSendOutcome.offline);
  return const OtpSendResult(OtpSendOutcome.unconfirmed);
}

/// Asks the server to send the login OTP to [phone]. Never throws.
Future<OtpSendResult> requestLoginOtp(String phone) async {
  try {
    return otpSendResultOf(await ApiService.sendOtp(phone));
  } catch (e) {
    return otpSendResultOfError(e);
  }
}

/// "45 sec", "3 min", "2 h 5 min" — a wait the rider reads.
String formatOtpWait(Duration d) {
  final s = d.inSeconds < 1 ? 1 : d.inSeconds;
  if (s < 60) return '{n} sec'.trf({'n': s});
  final m = (s / 60).ceil();
  if (m < 60) return '{n} min'.trf({'n': m});
  final h = m ~/ 60, rest = m % 60;
  return rest == 0 ? '{h} h'.trf({'h': h}) : '{h} h {m} min'.trf({'h': h, 'm': rest});
}
