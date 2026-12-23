import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants/app_colors.dart';
import '../../l10n/l10n.dart';
import '../../providers/driver_provider.dart';
import '../../services/driver_api_service.dart';
import '../../services/push_service.dart';
import '../home/pages/home_page.dart';
import '../registration/kyc_pending_page.dart';
import '../registration/personal_details_page.dart';
import '../registration/rejection_page.dart';
import '../registration/resume_registration.dart';
import 'bloc/auth_bloc.dart';

/// The end of every sign-in — the phone OTP and "Continue with Google" —
/// given the server's answer with a token: keep the session, register this
/// phone for push, and open where the account stands (home, KYC pending,
/// rejected, or the registration step to resume). [viaGoogle]: the sign-in
/// came through "Continue with Google" — a new captain's personal details then
/// start with the Google name ([googleName]) and email.
Future<void> completeDriverSignIn(
  BuildContext context,
  Map<String, dynamic> result, {
  required String phone,
  bool viaGoogle = false,
  String? googleName,
}) async {
  // Taken before any await, for the resume navigation below.
  final nav = Navigator.of(context);
  final token = result['token'] as String?;
  if (token != null) await DriverApiService.saveToken(token);
  if (!context.mounted) return;

  // Load profile into provider
  if (result['driver'] is Map<String, dynamic>) {
    context.read<DriverProvider>().setData(result['driver'] as Map<String, dynamic>);
  }
  // Chat, cancellations and account news reach this phone with the app closed.
  PushService.register(ask: true);

  final google = result['google'];
  if (google == 'linked' || google == 'taken') {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('google-link-result'),
      content: Text(google == 'linked'
          ? 'Google account linked. Next time just tap Continue with Google.'.tr
          : 'That Google account is already linked to another mobile number.'.tr),
      backgroundColor: google == 'linked' ? null : AppColors.red,
    ));
  }

  // an3-1223 item 6: rejected, but part-way through resubmitting — that step.
  final signedIn = result['driver'] is Map ? Map<String, dynamic>.from(result['driver'] as Map) : null;
  final resubmit = result['isRejected'] == true ? rejectedResumeStepFor(signedIn) : null;
  if (result['isApproved'] == true || result['isApproved'] == 'true') {
    nav.pushNamedAndRemoveUntil(HomePage.route, (_) => false);
  } else if (resubmit != null) {
    openRegistrationStep(nav, resubmit, phone: phone, driver: signedIn);
  } else if (result['isRejected'] == true) {
    final reason = result['rejectionReason'] as String? ?? 'Your application was rejected.'.tr;
    nav.pushNamedAndRemoveUntil(
      RejectionPage.route,
      (_) => false,
      arguments: {'reason': reason, 'driver': result['driver']},
    );
  } else if (result['registrationStep'] == 'submitted') {
    nav.pushNamedAndRemoveUntil(KycPendingPage.route, (_) => false);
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
      // A captain who came through Google starts with their Google name and
      // (server-filled) email in the form.
      final name = (driver['name'] ?? '').toString().trim().isNotEmpty ? driver['name'] : googleName;
      final email = (driver['email'] ?? '').toString();
      // Only after Google: an OTP sign-in keeps the form exactly as before
      // (its own saved draft included).
      final prefill = viaGoogle && ((name ?? '').toString().isNotEmpty || email.isNotEmpty);
      nav.pushNamedAndRemoveUntil(
        PersonalDetailsPage.route,
        (_) => false,
        arguments: {
          'phone': phone,
          if (prefill) 'driver': {'name': name ?? '', 'email': email},
        },
      );
    } else {
      openRegistrationStep(nav, step, phone: phone, driver: driver);
    }
  }
}
