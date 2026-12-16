import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../auth/bloc/auth_bloc.dart';
import '../onboarding/onboarding_page.dart';
import '../onboarding/language_pick_page.dart';
import '../home/pages/home_page.dart';
import '../registration/kyc_pending_page.dart';
import '../registration/rejection_page.dart';
import '../registration/resume_registration.dart';
import '../../services/alert_launch.dart';
import '../../services/app_update.dart';
import '../../services/session.dart';
import '../../l10n/l10n.dart';

class SplashPage extends StatefulWidget {
  static const route = '/splash';
  const SplashPage({super.key});
  @override State<SplashPage> createState() => _SplashPageState();
}

/// How long the logo shows on an ordinary launch.
const splashPause = Duration(seconds: 2);

class _SplashPageState extends State<SplashPage> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _fade, _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));
    _fade = Tween<double>(begin: 0, end: 1).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeIn));
    _scale = Tween<double>(begin: 0.7, end: 1).animate(CurvedAnimation(parent: _ctrl, curve: Curves.elasticOut));
    _ctrl.forward();
    // Force-update settings: a build below the admin's minVersion is blocked.
    AppUpdate.check();
    // A signed-in driver's push token (chat, cancellations, account news).
    Session.registerPush();
    // Opened from the "New ride request" alert: no pause — the offer is
    // already counting down.
    Future.delayed(AlertLaunch.pending ? Duration.zero : splashPause, () {
      if (mounted) context.read<AuthBloc>().add(CheckAuthEvent());
    });
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  // Set when the session could not be loaded; the spinner gives way to a retry.
  bool _offline = false;

  void _retry() {
    setState(() => _offline = false);
    context.read<AuthBloc>().add(CheckAuthEvent());
  }

  /// Signed out: the first-run language step (fresh install only), else onboarding.
  Future<void> _toSignIn() async {
    final nav = Navigator.of(context);
    if (await FirstRunLanguage.needed()) {
      if (!mounted) return;
      nav.pushReplacement(MaterialPageRoute(
        settings: const RouteSettings(name: LanguagePickPage.route),
        builder: (_) => const LanguagePickPage(firstRun: true),
      ));
      return;
    }
    if (mounted) nav.pushReplacementNamed(OnboardingPage.route);
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<AuthBloc, AuthState>(
      listener: (context, state) {
        if (state is AuthOfflineState) {
          setState(() => _offline = true);
        } else if (state is UnauthenticatedState) {
          // Fresh install: the language picker comes first, once.
          _toSignIn();
        } else if (state is AuthenticatedState) {
          Navigator.pushReplacementNamed(context, HomePage.route);
        } else if (state is RegistrationSubmittedState) {
          Navigator.pushReplacementNamed(context, KycPendingPage.route);
        } else if (state is RegistrationResumeState) {
          openRegistrationStep(Navigator.of(context), state.step,
              phone: (state.driver['phone'] ?? '').toString(), driver: state.driver);
        } else if (state is RejectionState) {
          Navigator.pushReplacementNamed(
            context,
            RejectionPage.route,
            arguments: {'reason': state.reason, 'driver': state.driver},
          );
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF010920), // matches the splash artwork + native splash
        body: Stack(fit: StackFit.expand, children: [
          FadeTransition(
            opacity: _fade,
            child: ScaleTransition(
              scale: _scale,
              child: Image.asset('assets/images/splashscreen.png', fit: BoxFit.contain),
            ),
          ),
          Positioned(
            left: 24, right: 24, bottom: 56,
            child: Center(
              child: _offline
                  ? Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                        "Can't reach Gora right now. Check your internet connection.".tr,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.4),
                      ),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: _retry,
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xFF010920),
                          minimumSize: const Size(160, 46),
                        ),
                        child: Text('Retry'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ])
                  : const SizedBox(
                      width: 26, height: 26,
                      child: CircularProgressIndicator(strokeWidth: 2.4, valueColor: AlwaysStoppedAnimation(Colors.white)),
                    ),
            ),
          ),
        ]),
      ),
    );
  }
}
