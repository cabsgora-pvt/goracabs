import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_tokens.dart';
import '../utils/app_contact.dart';
import '../utils/sms_otp.dart';
import '../services/rider_sign_in.dart';
import '../utils/otp_send.dart';

/// How long the rider waits before asking for another OTP. The screen opens
/// right after one was sent, so the wait starts then.
const kOtpResendCooldown = kOtpResendWait;

class OtpScreen extends StatefulWidget {
  final String phone;
  /// From "Continue with Google" for a Google account not linked yet: this
  /// OTP links it (ApiService.verifyOtp).
  final String? googleTicket;
  /// The Google profile name, to prefill the sign-up form.
  final String? googleName;
  /// When "Resend" is offered: the server's wait when an OTP went out moments
  /// ago (OTP_COOLDOWN retryAfter), else [kOtpResendCooldown].
  final Duration resendAfter;
  /// A line under "Sent to …" when the send is not a plain success: not
  /// confirmed (the SMS may still arrive), sent moments ago, still sending.
  final String? notice;
  const OtpScreen({super.key, required this.phone, this.googleTicket, this.googleName,
      this.resendAfter = kOtpResendCooldown, this.notice});

  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> {
  // One field for all six digits: a paste or the keyboard's SMS-code
  // suggestion (AutofillHints.oneTimeCode) fills it in one go - six separate
  // one-character boxes took neither.
  final TextEditingController _otpCtrl = TextEditingController();
  final FocusNode _otpFocus = FocusNode();
  bool _loading = false;
  // The code last sent for checking: six digits auto-verify once, and a
  // refused code is not sent again until the rider changes it.
  String? _submitted;
  Timer? _cooldownTimer;
  late int _resendIn = widget.resendAfter.inSeconds;
  bool _resending = false;
  // The line under "Sent to …" (see OtpScreen.notice); a resend replaces it.
  late String? _notice = widget.notice;
  // Android SMS auto-read (User Consent API): which listen is current, and
  // whether one is waiting for an SMS.
  int _smsSeq = 0;
  bool _smsListening = false;

  @override
  void initState() {
    super.initState();
    _startCooldown(widget.resendAfter);
    _listenForSms();
    // The policy versions the sign-in agrees to (config.legal), when the
    // login screen's fetch has not brought them yet. Never waited for.
    if (ApiService.cachedAppConfig == null) {
      ApiService.getAppConfig().catchError((_) => <String, dynamic>{});
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _smsSeq++;
    if (_smsListening) SmsOtp.source.stop();
    _otpCtrl.dispose();
    _otpFocus.dispose();
    super.dispose();
  }

  /// Waits for the OTP SMS (the rider allows Gora to read that one message)
  /// and fills the code in as if it had been typed — six digits then verify
  /// on their own. A denial, a timeout or no support at all leave the boxes
  /// for the rider to type in.
  Future<void> _listenForSms() async {
    final seq = ++_smsSeq;
    _smsListening = true;
    String? sms;
    try {
      sms = await SmsOtp.source.listen();
    } catch (_) {
      sms = null;
    }
    if (!mounted || seq != _smsSeq) return;
    _smsListening = false;
    final code = sms == null ? null : extractOtpCode(sms);
    if (code == null || _loading) return;
    _otpCtrl.value = TextEditingValue(text: code, selection: TextSelection.collapsed(offset: code.length));
    _onOtpChanged(code);
  }

  void _startCooldown([Duration wait = kOtpResendCooldown]) {
    _cooldownTimer?.cancel();
    _resendIn = wait.inSeconds < 1 ? 1 : wait.inSeconds;
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _resendIn = _resendIn > 0 ? _resendIn - 1 : 0);
      if (_resendIn == 0) t.cancel();
    });
  }

  String get _otp => _otpCtrl.text.trim();

  void _onOtpChanged(String v) {
    setState(() {}); // the boxes show the digits
    if (v.length == 6 && v != _submitted && !_loading) _verifyOtp();
  }

  Future<void> _verifyOtp() async {
    if (_loading) return; // a tap while the auto-verify is in flight
    if (_otp.length < 6) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Enter the 6-digit OTP'.tr)),
      );
      return;
    }
    final code = _otp;
    _submitted = code;
    setState(() => _loading = true);
    try {
      // Continuing is the consent to the Terms and the Privacy Policy shown
      // on the login screen: their versions go with the check (an older
      // config names none, and the server records its current ones).
      final res = await ApiService.verifyOtp(widget.phone, code,
          consent: consentVersionsOf(ApiService.cachedAppConfig), googleTicket: widget.googleTicket);
      if (!mounted) return;

      if (res['token'] != null) {
        await completeRiderSignIn(context, res, phone: widget.phone, googleName: widget.googleName);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text((res['error'] ?? res['message'] ?? 'Invalid OTP'.tr).toString())),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot connect to server'.tr)),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resendOtp() async {
    if (_resendIn > 0 || _resending) return;
    setState(() => _resending = true);
    final r = await requestLoginOtp(widget.phone);
    if (!mounted) return;
    // A refusal — the limits (429) among them — is shown in the server's
    // words, with the wait; it used to say "OTP resent" regardless. A send
    // that got no answer may still arrive, and one sent moments ago is still
    // valid: the wait starts again either way.
    final onItsWay = r.opensOtpScreen;
    setState(() {
      _resending = false;
      if (onItsWay) {
        _startCooldown(r.resendAfter);
        _notice = r.notice;
      }
      if (r.outcome == OtpSendOutcome.sent) {
        _otpCtrl.clear();
        _submitted = null;
      }
      // Too many tries for a few minutes: "Resend" waits as long as the
      // server does (a longer wait is said in the message).
      if (r.outcome == OtpSendOutcome.rateLimited && r.wait != null && r.wait! <= const Duration(minutes: 10)) {
        _startCooldown(r.wait!);
      }
    });
    // A new SMS is on its way: listen for it if the first listen has ended
    // (it read the old SMS, was denied or timed out).
    if (onItsWay && !_smsListening) _listenForSms();
    final text = switch (r.outcome) {
      OtpSendOutcome.sent => 'OTP resent'.tr,
      OtpSendOutcome.unconfirmed || OtpSendOutcome.cooldown => r.notice!,
      OtpSendOutcome.refused when r.error == null => 'Could not resend the OTP'.tr,
      _ => r.message,
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(key: const ValueKey('otp-resend-result'), content: Text(text)),
    );
  }

  String get _resendLabel {
    if (_resendIn <= 0) return "Didn't receive code? Resend".tr;
    if (_resendIn < 60) return 'Resend code in 0:{s}'.trf({'s': _resendIn.toString().padLeft(2, '0')});
    final m = _resendIn ~/ 60, sec = (_resendIn % 60).toString().padLeft(2, '0');
    return 'Resend code in {time}'.trf({'time': '$m:$sec'});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: ShaderMask(
              shaderCallback: (rect) => LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withAlpha(26), Colors.black.withAlpha(102),
                  Colors.black.withAlpha(102), Colors.black.withAlpha(26),
                ],
                stops: const [0.0, 0.3, 0.7, 1.0],
              ).createShader(rect),
              blendMode: BlendMode.dstIn,
              child: Image.asset('assets/images/otp_bg.webp', fit: BoxFit.cover),
            ),
          ),
          SafeArea(
            child: LayoutBuilder(builder: (context, constraints) {
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: IntrinsicHeight(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Spacer(),
                      Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: Theme.of(context).cardColor,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                        ),
                        padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Enter OTP'.tr, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          Text(
                            'Sent to +91 {phone}'.trf({'phone': widget.phone}),
                            style: TextStyle(fontSize: 14, color: RideUi.muted(context)),
                          ),
                          if (_notice != null) ...[
                            const SizedBox(height: 10),
                            Row(key: const ValueKey('otp-notice'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Icon(Icons.info_outline, size: 16, color: RideUi.muted(context)),
                              const SizedBox(width: 6),
                              Expanded(child: Text(_notice!, style: TextStyle(fontSize: 13, color: RideUi.muted(context)))),
                            ]),
                          ],
                          const SizedBox(height: 32),
                          _buildOtpField(),
                          const SizedBox(height: 24),
                          Center(
                            child: TextButton(
                              key: const ValueKey('otp-resend'),
                              onPressed: (_resendIn > 0 || _resending) ? null : _resendOtp,
                              child: Text(
                                  _resendLabel,
                                  style: TextStyle(
                                      color: _resendIn > 0 ? RideUi.muted(context) : RideUi.accent(context),
                                      fontWeight: FontWeight.bold)),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: _loading ? null : _verifyOtp,
                              child: _loading
                                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                  : Text('Verify & Continue'.tr),
                            ),
                          ),
                        ]),
                      ),
                    ]),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  /// Six boxes drawn under ONE text field, so paste and SMS-code autofill
  /// work and the digits still read as boxes.
  Widget _buildOtpField() {
    final digits = _otp;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(children: [
      // 46 px boxes, narrower on a small phone (six of them overflowed a
      // 320 px screen by 4 px).
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: List.generate(6, (i) {
          final focused = _otpFocus.hasFocus && (i == digits.length || (i == 5 && digits.length == 6));
          return Flexible(child: Container(
            constraints: const BoxConstraints(maxWidth: 46),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: dark ? Colors.white.withValues(alpha: 0.08) : Colors.grey[100],
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: focused ? AppTheme.primaryBlue : (dark ? Colors.white24 : Colors.grey[300]!),
                width: focused ? 2 : 1,
              ),
            ),
            child: Text(i < digits.length ? digits[i] : '',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          ));
        }),
      ),
      Positioned.fill(
        child: Opacity(
          opacity: 0.01, // invisible, but still the field that is tapped and filled
          child: TextField(
            key: const ValueKey('otp-field'),
            controller: _otpCtrl,
            focusNode: _otpFocus,
            autofocus: true,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            showCursor: false,
            style: const TextStyle(color: Colors.transparent, fontSize: 1),
            decoration: const InputDecoration(border: InputBorder.none, counterText: ''),
            onTap: () => setState(() {}),
            onChanged: _onOtpChanged,
          ),
        ),
      ),
    ]);
  }
}
