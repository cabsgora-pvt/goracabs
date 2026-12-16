import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/google_auth.dart';
import '../../../widgets/google_button.dart';
import '../../../utils/phone_input.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../services/app_links.dart';
import '../../registration/widgets/reg_motion.dart';
import '../../registration/widgets/reg_ui.dart';
import '../widgets/auth_hero.dart';
import '../sign_in_route.dart';
import 'driver_otp_page.dart';
import '../../../l10n/l10n.dart';

/// The promises on the login hero (icon, English text — shown with .tr).
const kLoginTrustLines = <(IconData, String)>[
  (Icons.schedule_rounded, 'Earn on your own time'),
  (Icons.account_balance_wallet_rounded, 'Weekly payouts'),
  (Icons.support_agent_rounded, '24×7 support'),
];

/// Sign in with a mobile number: the brand hero (a Gora cab on a city road,
/// drawn in code), a bold headline and the trust lines, then the number on
/// a white sheet and Continue (→ send-otp → the OTP screen).
///
/// A pasted "+91 98765 43210" (or 91…, 0…) lands as the 10-digit number
/// (IndianPhoneInputFormatter).
class LoginPage extends StatefulWidget {
  static const route = '/login';
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _phone = TextEditingController();
  final _phoneFocus = FocusNode();
  bool _loading = false;
  bool _googleLoading = false;
  // A Google account not linked to a number yet (POST /auth/driver/google
  // said needPhone): the OTP for the number typed next links it.
  String? _googleTicket;
  String? _googleEmail;
  String? _googleName;

  @override
  void initState() {
    super.initState();
    _phone.addListener(() => setState(() {}));
  }

  @override
  void dispose() { _phone.dispose(); _phoneFocus.dispose(); super.dispose(); }

  Future<void> _sendOtp() async {
    if (_loading) return;
    final phone = _phone.text.trim();
    if (phone.length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Enter a valid 10-digit phone number'.tr)),
      );
      return;
    }
    setState(() => _loading = true);
    try {
      final res = await DriverApiService.sendOtp(phone);
      if (!mounted) return;
      if (res['success'] == true) {
        Navigator.pushNamed(context, DriverOtpPage.route,
            arguments: _googleTicket == null
                ? phone
                : {'phone': phone, 'googleTicket': _googleTicket, 'googleName': _googleName});
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(res['error']?.toString() ?? 'Failed to send OTP'.tr), backgroundColor: AppColors.red),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot connect to server'.tr), backgroundColor: AppColors.red),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _continueWithGoogle() async {
    if (_googleLoading || _loading) return;
    setState(() => _googleLoading = true);
    try {
      final idToken = await GoogleAuth.idToken();
      if (idToken == null || !mounted) return; // picker closed
      final res = await DriverApiService.googleSignIn(idToken, consent: AppLinks.current.consent);
      if (!mounted) return;
      if (res['token'] != null) {
        final driver = res['driver'];
        final phone = (driver is Map ? driver['phone'] : null)?.toString() ?? '';
        await completeDriverSignIn(context, res, phone: phone, viaGoogle: true);
      } else if (res['needPhone'] == true && res['googleTicket'] is String) {
        setState(() {
          _googleTicket = res['googleTicket'] as String;
          _googleEmail = res['email']?.toString();
          _googleName = res['name']?.toString();
        });
        _phoneFocus.requestFocus();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text((res['error'] ?? 'Google sign-in failed. Please use your phone number.'.tr).toString()),
          backgroundColor: AppColors.red,
        ));
      }
    } on GoogleAuthError catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message.tr), backgroundColor: AppColors.red));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot connect to server'.tr), backgroundColor: AppColors.red),
      );
    } finally {
      if (mounted) setState(() => _googleLoading = false);
    }
  }

  /// Shown while a Google account waits for its mobile number.
  Widget _googleLinkNote() {
    final who = (_googleEmail ?? '').isNotEmpty ? _googleEmail! : 'your Google account'.tr;
    return Container(
      key: const ValueKey('google-link-note'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: Cap.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        Icon(Icons.link_rounded, size: 18, color: Cap.accent),
        const SizedBox(width: 10),
        Expanded(
          child: Text('Enter your mobile number to finish. {who} will be linked to it.'.trf({'who': who}),
              style: Cap.caption(size: 12.5, color: Cap.ink).copyWith(height: 1.35)),
        ),
        IconButton(
          tooltip: 'Cancel'.tr,
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: () => setState(() { _googleTicket = null; _googleEmail = null; _googleName = null; }),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _phone.text.trim().length == 10;
    final screenH = MediaQuery.sizeOf(context).height;
    // The artwork gives way on a short phone, so the number field stays near.
    final artH = (screenH * 0.2).clamp(96.0, 170.0);
    return RegHeroPage(
      hero: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          RegEntrance(
            index: 0,
            child: Row(children: [
              Container(
                width: 42,
                height: 42,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Image.asset('assets/images/logo.png', fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Icon(Icons.local_taxi_rounded, color: AppColors.primary)),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text.rich(
                  const TextSpan(children: [
                    TextSpan(text: 'GORA ', style: TextStyle(color: AppColors.accent)),
                    TextSpan(text: 'CAPTAIN', style: TextStyle(color: Colors.white)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, letterSpacing: 1.1),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 18),
          RegEntrance(
            index: 1,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${'Drive with Gora.'.tr}\n${'Earn every day.'.tr}',
                  key: const ValueKey('login_headline'),
                  style: const TextStyle(
                      color: Colors.white, fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: -0.4, height: 1.15)),
              const SizedBox(height: 8),
              Text('Rides, rentals and parcels near you. Go online whenever you like.'.tr,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.78), fontSize: 13.5, height: 1.35)),
            ]),
          ),
          const SizedBox(height: 10),
          CaptainHeroArt(height: artH),
          const SizedBox(height: 12),
          RegEntrance(
            index: 2,
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (icon, text) in kLoginTrustLines) AuthTrustPill(icon: icon, label: text.tr),
            ]),
          ),
        ]),
      ),
      sheetPadding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      sheetChildren: [
        RegEntrance(
          index: 3,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_googleTicket != null) _googleLinkNote(),
            Text('Enter your mobile number'.tr, style: Cap.title(size: 21)),
            const SizedBox(height: 4),
            Text("We'll send a 6-digit code to verify it".tr, style: Cap.caption(size: 13.5)),
            const SizedBox(height: 18),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                height: 56,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: RegPalette.field,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: RegPalette.hairline, width: 1.2),
                ),
                alignment: Alignment.center,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('🇮🇳', style: TextStyle(fontSize: 18)),
                  const SizedBox(width: 6),
                  Text('+91', style: Cap.body(size: 16, weight: FontWeight.w800)),
                ]),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  key: const ValueKey('login_phone'),
                  controller: _phone,
                  focusNode: _phoneFocus,
                  autofocus: false,
                  keyboardType: TextInputType.phone,
                  autofillHints: const [AutofillHints.telephoneNumberNational],
                  style: Cap.body(size: 17.5, weight: FontWeight.w800).copyWith(letterSpacing: 1.4),
                  // Digits only, 10 of them; a pasted "+91 98765 43210" keeps
                  // the number, not the country code.
                  inputFormatters: const [IndianPhoneInputFormatter()],
                  onSubmitted: (_) => _sendOtp(),
                  decoration: regInput(hint: 'Mobile number'.tr).copyWith(
                    suffixIcon: ready
                        ? const Padding(
                            padding: EdgeInsets.only(right: 10),
                            child: Icon(Icons.check_circle_rounded, color: AppColors.green, size: 22),
                          )
                        : null,
                    suffixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: RegPalette.field,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.verified_user_rounded, size: 18, color: Cap.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('New to Gora? Your captain account is created when you verify the code.'.tr,
                      style: Cap.caption(size: 12.5, color: Cap.ink).copyWith(height: 1.35)),
                ),
              ]),
            ),
            // "Continue with Google" (Android, see GoogleAuth): a linked
            // account signs straight in; a new one is linked by the OTP.
            if (GoogleAuth.available && _googleTicket == null) ...[
              const SizedBox(height: 14),
              Row(children: [
                const Expanded(child: Divider()),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text('or'.tr, style: Cap.caption(size: 12)),
                ),
                const Expanded(child: Divider()),
              ]),
              const SizedBox(height: 12),
              GoogleSignInButton(
                label: 'Continue with Google'.tr,
                loading: _googleLoading,
                onPressed: _loading ? null : _continueWithGoogle,
              ),
            ],
          ]),
        ),
      ],
      bottomTop: Text.rich(
        TextSpan(
          text: 'By continuing, you agree to our '.tr,
          style: Cap.caption(size: 12),
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: GestureDetector(
                key: const ValueKey('login_terms_link'),
                onTap: () => AppLinks.openTerms(context),
                child: Text('Terms'.tr, style: Cap.caption(size: 12, color: Cap.accent).copyWith(fontWeight: FontWeight.w700)),
              ),
            ),
            TextSpan(text: ' & '.tr),
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: GestureDetector(
                key: const ValueKey('login_privacy_link'),
                onTap: () => AppLinks.openPrivacy(context),
                child: Text('Privacy Policy'.tr, style: Cap.caption(size: 12, color: Cap.accent).copyWith(fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
        textAlign: TextAlign.center,
      ),
      // Grey until ten digits are in, but still tappable: it then says what
      // is missing.
      bottom: RegCta(
        key: const ValueKey('login_continue'),
        label: 'Continue'.tr,
        loading: _loading,
        dimmed: !ready,
        onPressed: _sendOtp,
      ),
    );
  }
}
