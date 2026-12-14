import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/app_links.dart';
import '../../home/pages/home_page.dart';
import '../../registration/kyc_pending_page.dart';
import '../../registration/rejection_page.dart';
import '../../registration/personal_details_page.dart';
import '../../registration/resume_registration.dart';
import '../../registration/widgets/reg_motion.dart';
import '../../registration/widgets/reg_ui.dart';
import '../bloc/auth_bloc.dart';
import '../sms_otp.dart';
import '../widgets/auth_hero.dart';
import '../../../l10n/l10n.dart';

/// The 6-digit code sent to the driver's number.
///
/// On Android the code is read from the SMS (SMS User Consent API — see
/// sms_otp.dart): Android asks the driver to allow reading that one message,
/// and the boxes then fill in and verify exactly as typed digits do. A denial,
/// a timeout or no support at all leave the boxes for the driver to type in.
/// A pasted code (or the keyboard's code suggestion) fills every box too.
/// send-otp is called only where it was before: the login screen and the
/// Resend tap.
class DriverOtpPage extends StatefulWidget {
  static const route = '/driver-otp';
  const DriverOtpPage({super.key});
  @override
  State<DriverOtpPage> createState() => _DriverOtpPageState();
}

class _DriverOtpPageState extends State<DriverOtpPage> {
  static const _length = 6;
  final _controllers = List.generate(_length, (_) => TextEditingController());
  final _nodes = List.generate(_length, (_) => FocusNode());
  int _timer = 30;
  Timer? _t;
  bool _loading = false;
  // Android SMS auto-read: which listen is current, and whether one is
  // waiting for an SMS.
  int _smsSeq = 0;
  bool _smsListening = false;

  @override
  void initState() {
    super.initState();
    _startTimer();
    _listenForSms();
  }

  void _startTimer() {
    _t?.cancel();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_timer > 0) {
        setState(() => _timer--);
      } else {
        _t?.cancel();
      }
    });
  }

  @override
  void dispose() {
    _smsSeq++;
    if (_smsListening) SmsOtp.source.stop();
    for (final c in _controllers) {
      c.dispose();
    }
    for (final n in _nodes) {
      n.dispose();
    }
    _t?.cancel();
    super.dispose();
  }

  /// Waits for the OTP SMS (the driver allows Gora Captain to read that one
  /// message) and fills the boxes as if typed — six digits then verify on
  /// their own. Anything else (no SMS, no code in it, an error) changes
  /// nothing.
  Future<void> _listenForSms() async {
    final seq = ++_smsSeq;
    // No setState: this runs from initState, and a resend rebuilds anyway.
    _smsListening = true;
    String? sms;
    try {
      sms = await SmsOtp.source.listen();
    } catch (_) {
      sms = null;
    }
    if (!mounted || seq != _smsSeq) return;
    setState(() => _smsListening = false);
    final code = sms == null ? null : extractOtpCode(sms);
    if (code == null || code.length != _length || _loading) return;
    _fillFrom(0, code);
  }

  String get _otp => _controllers.map((c) => c.text).join();

  /// Puts [digits] into the boxes from box [start] on (a paste, the keyboard's
  /// code suggestion, the SMS). Six or more digits are a whole code: the last
  /// six fill every box. Verifies once all six are in.
  void _fillFrom(int start, String digits) {
    final d = digits.replaceAll(RegExp(r'\D'), '');
    if (d.isEmpty) return;
    var from = start;
    var code = d;
    if (d.length >= _length) {
      from = 0;
      code = d.substring(d.length - _length);
    }
    var last = from;
    for (var j = 0; j < code.length && from + j < _length; j++) {
      _controllers[from + j].text = code[j];
      last = from + j;
    }
    setState(() {});
    if (_otp.length == _length) {
      FocusScope.of(context).unfocus();
      _verify();
    } else if (last + 1 < _length) {
      _nodes[last + 1].requestFocus();
    }
  }

  Future<void> _verify() async {
    if (_loading || _otp.length != _length) return;
    final phone = ModalRoute.of(context)?.settings.arguments as String? ?? '';
    // Taken before any await, for the resume navigation below.
    final nav = Navigator.of(context);
    setState(() => _loading = true);
    try {
      // The Terms / Privacy versions the login screen showed (C6), if known.
      final result = await DriverApiService.verifyOtp(phone, _otp, consent: AppLinks.current.consent);
      if (!mounted) return;

      if (result['error'] != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(result['error'].toString()),
          backgroundColor: AppColors.red,
        ));
        for (final c in _controllers) {
          c.clear();
        }
        _nodes[0].requestFocus();
        setState(() => _loading = false);
        return;
      }

      // Save token
      final token = result['token'] as String?;
      if (token != null) await DriverApiService.saveToken(token);
      if (!mounted) return;

      // Load profile into provider
      if (result['driver'] != null) {
        context.read<DriverProvider>().setData(result['driver'] as Map<String, dynamic>);
      }

      if (result['isApproved'] == true || result['isApproved'] == 'true') {
        Navigator.pushNamedAndRemoveUntil(context, HomePage.route, (_) => false);
      } else if (result['isRejected'] == true) {
        final reason = result['rejectionReason'] as String? ?? 'Your application was rejected.'.tr;
        Navigator.pushNamedAndRemoveUntil(
          context,
          RejectionPage.route,
          (_) => false,
          arguments: {'reason': reason, 'driver': result['driver']},
        );
      } else if (result['registrationStep'] == 'submitted') {
        Navigator.pushNamedAndRemoveUntil(context, KycPendingPage.route, (_) => false);
      } else {
        // Resume an unfinished registration at the server's step (after the
        // selfie → vehicle, after the vehicle → documents, documents saved by
        // an older build ('bank') → submit, no bank form…). A new account,
        // or a step not listed, starts at personal details as before.
        final driver = result['driver'] is Map
            ? Map<String, dynamic>.from(result['driver'] as Map)
            : <String, dynamic>{};
        driver['registrationStep'] ??= result['registrationStep'];
        final step = resumeStepFor(driver) ?? ResumeStep.personal;
        if (step == ResumeStep.personal) {
          Navigator.pushNamedAndRemoveUntil(
            context,
            PersonalDetailsPage.route,
            (_) => false,
            arguments: {'phone': phone},
          );
        } else {
          openRegistrationStep(nav, step, phone: phone, driver: driver);
        }
      }
    } catch (_) {
      // A timeout or a dropped connection. The raw exception
      // ("TimeoutException after 0:00:20.000000 …") meant nothing to a driver.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('otp-verify-failed'),
        content: Text('Could not verify the OTP. Check your internet and try again.'.tr),
        backgroundColor: AppColors.red,
      ));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _resend(String phone) {
    DriverApiService.sendOtp(phone);
    // A new SMS is on its way: listen for it if the first listen has ended
    // (it read the old SMS, was denied or timed out).
    if (!_smsListening) _listenForSms();
    setState(() => _timer = 30);
    _startTimer();
  }

  @override
  Widget build(BuildContext context) {
    final phone = ModalRoute.of(context)?.settings.arguments as String? ?? '';
    final canPop = Navigator.canPop(context);
    final complete = _otp.length == _length;
    return RegHeroPage(
      hero: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            height: 40,
            child: Row(children: [
              if (canPop) RegHeroBack(onPressed: () => Navigator.pop(context)),
            ]),
          ),
          const SizedBox(height: 10),
          RegEntrance(
            index: 0,
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Enter the 6-digit code'.tr,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 25, fontWeight: FontWeight.w900, letterSpacing: -0.3, height: 1.15)),
                    const SizedBox(height: 8),
                    Text('Sent to +91 {phone}'.trf({'phone': phone}),
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.82), fontSize: 14, fontWeight: FontWeight.w600)),
                    if (canPop) ...[
                      const SizedBox(height: 6),
                      GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.edit_rounded, size: 15, color: AppColors.accent),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text('Change number'.tr,
                                style: const TextStyle(color: AppColors.accent, fontSize: 13.5, fontWeight: FontWeight.w800)),
                          ),
                        ]),
                      ),
                    ],
                  ]),
                ),
              ),
              const SizedBox(width: 10),
              const OtpHeroArt(size: 92),
            ]),
          ),
        ]),
      ),
      sheetPadding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
      sheetChildren: [
        RegEntrance(
          index: 1,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AutofillGroup(
              child: Row(children: [
                for (var i = 0; i < _length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(child: _buildOtpBox(i)),
                ],
              ]),
            ),
            const SizedBox(height: 16),
            if (_smsListening && !complete)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(key: const ValueKey('otp_sms_waiting'), children: [
                  SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('Waiting for the SMS. We will fill in the code for you.'.tr,
                        style: Cap.caption(size: 12.5, color: Cap.ink)),
                  ),
                ]),
              ),
            _timer > 0
                ? Row(children: [
                    Icon(Icons.schedule_rounded, size: 16, color: Cap.muted),
                    const SizedBox(width: 6),
                    Flexible(
                        child: Text('Resend code in {t}'.trf({'t': '0:${_timer.toString().padLeft(2, '0')}'}),
                            style: Cap.caption(size: 13.5))),
                  ])
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: GestureDetector(
                      key: const ValueKey('otp_resend'),
                      onTap: () => _resend(phone),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        decoration: BoxDecoration(color: RegPalette.field, borderRadius: BorderRadius.circular(20)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.refresh_rounded, size: 17, color: Cap.accent),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text('Resend code'.tr, style: Cap.body(size: 13.5, weight: FontWeight.w800, color: Cap.accent)),
                          ),
                        ]),
                      ),
                    ),
                  ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: RegPalette.field, borderRadius: BorderRadius.circular(14)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.lock_outline_rounded, size: 18, color: Cap.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('Never share this code with anyone. Gora will never call you to ask for it.'.tr,
                      style: Cap.caption(size: 12.5, color: Cap.ink).copyWith(height: 1.35)),
                ),
              ]),
            ),
          ]),
        ),
      ],
      bottom: RegCta(
        key: const ValueKey('otp_verify'),
        label: 'Verify & continue'.tr,
        loading: _loading,
        dimmed: !complete,
        onPressed: _verify,
      ),
    );
  }

  Widget _buildOtpBox(int i) {
    final filled = _controllers[i].text.isNotEmpty;
    return SizedBox(
      height: 58,
      child: TextFormField(
        key: ValueKey('otp_box_$i'),
        controller: _controllers[i],
        focusNode: _nodes[i],
        textAlign: TextAlign.center,
        textAlignVertical: TextAlignVertical.center,
        keyboardType: TextInputType.number,
        // The keyboard's "code from SMS" suggestion goes into the first box.
        autofillHints: i == 0 ? const [AutofillHints.oneTimeCode] : null,
        // More than one digit (a paste, the code suggestion) is spread over
        // the boxes in onChanged.
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(_length + 1)],
        style: Cap.body(size: 22, weight: FontWeight.w900),
        decoration: regInput().copyWith(
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
          isDense: true,
          fillColor: filled ? Cap.accent.withValues(alpha: AppColors.dark ? 0.16 : 0.07) : RegPalette.field,
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: filled ? Cap.accent.withValues(alpha: 0.6) : RegPalette.hairline, width: 1.4),
          ),
        ),
        onChanged: (v) {
          if (v.length > 1) {
            // Typed into a filled box, pasted, or the code suggestion.
            _fillFrom(i, v);
            return;
          }
          setState(() {});
          if (v.isNotEmpty && i < _length - 1) _nodes[i + 1].requestFocus();
          if (v.isEmpty && i > 0) _nodes[i - 1].requestFocus();
          if (_otp.length == _length) _verify();
        },
      ),
    );
  }
}
