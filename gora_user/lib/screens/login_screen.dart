import 'package:flutter/material.dart';
import '../utils/phone.dart';
import '../utils/phone_input_formatter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:animated_text_kit/animated_text_kit.dart';
import '../services/api_service.dart';
import '../services/google_auth.dart';
import '../services/rider_sign_in.dart';
import '../utils/app_contact.dart';
import '../utils/otp_send.dart';
import '../widgets/google_button.dart';
import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_tokens.dart';
import 'legal_screens.dart';
import 'otp_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController _phoneController = TextEditingController();
  final FocusNode _phoneFocus = FocusNode();
  bool _loading = false;
  bool _googleLoading = false;
  // A Google account not linked to a number yet (POST /auth/user/google said
  // needPhone): the OTP for the number typed next links it.
  String? _googleTicket;
  String? _googleEmail;
  String? _googleName;

  static const List<String> _welcomeWords = [
    'Welcome', 'स्वागत है', 'ਸੁਆਗਤ ਹੈ', 'સ્વાગત છે',
    'স্বাগতম', 'ಸ್ವಾಗತ', 'സ്വാഗതം', 'வரவேற்கிறோம்', 'స్వాగతం', 'स्वागतम्',
  ];

  @override
  void dispose() { _phoneController.dispose(); _phoneFocus.dispose(); super.dispose(); }

  Future<void> _sendOtp() async {
    final phone = indianMobile(_phoneController.text);
    if (phone == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Enter a valid 10-digit Indian mobile number (starting with 6, 7, 8 or 9)'.tr)),
      );
      return;
    }
    setState(() => _loading = true);
    try {
      final r = await requestLoginOtp(phone);
      if (!mounted) return;
      if (r.opensOtpScreen) {
        // Sent — or it may have been (a slow SMS gateway, an answer lost on
        // the way, one sent moments ago): the code is entered there, with
        // "Resend" after the server's wait.
        Navigator.push(context, MaterialPageRoute(
          builder: (_) => OtpScreen(phone: phone, googleTicket: _googleTicket, googleName: _googleName,
              resendAfter: r.resendAfter, notice: r.notice),
        ));
      } else {
        // The server's own words, its limits with the wait, or no connection.
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(key: const ValueKey('otp-send-problem'), content: Text(r.message)),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _continueWithGoogle() async {
    setState(() => _googleLoading = true);
    try {
      final idToken = await GoogleAuth.idToken();
      if (idToken == null || !mounted) return; // picker closed
      final res = await ApiService.googleSignIn(idToken, consent: consentVersionsOf(ApiService.cachedAppConfig));
      if (!mounted) return;
      if (res['token'] != null) {
        final user = res['user'];
        final phone = (user is Map ? user['phone'] : null)?.toString() ?? '';
        await completeRiderSignIn(context, res, phone: phone);
      } else if (res['needPhone'] == true && res['googleTicket'] is String) {
        setState(() {
          _googleTicket = res['googleTicket'] as String;
          _googleEmail = res['email']?.toString();
          _googleName = res['name']?.toString();
        });
        _phoneFocus.requestFocus();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text((res['error'] ?? 'Google sign-in failed. Please use your phone number.'.tr).toString())),
        );
      }
    } on GoogleAuthError catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message.tr)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Can't reach Gora right now. Check your internet and try again.".tr)),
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
        color: RideUi.accent(context).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        const SizedBox(width: 18, height: 18, child: Icon(Icons.link, size: 18)),
        const SizedBox(width: 10),
        Expanded(child: Text(
          'Enter your mobile number to finish. {who} will be linked to it.'.trf({'who': who}),
          style: const TextStyle(fontSize: 13),
        )),
        IconButton(
          tooltip: 'Cancel'.tr,
          icon: const Icon(Icons.close, size: 18),
          onPressed: () => setState(() { _googleTicket = null; _googleEmail = null; _googleName = null; }),
        ),
      ]),
    );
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
              child: Image.asset('assets/images/login_bg.webp', fit: BoxFit.cover),
            ),
          ),
          SafeArea(
            child: LayoutBuilder(builder: (context, constraints) {
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: IntrinsicHeight(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Spacer(flex: 1),
                      Center(
                        child: AnimatedTextKit(
                          animatedTexts: _welcomeWords.map((word) => TypewriterAnimatedText(
                            word,
                            textStyle: GoogleFonts.dancingScript(
                              fontSize: 48, fontWeight: FontWeight.w700, color: RideUi.ink(context),
                            ),
                            speed: const Duration(milliseconds: 120),
                            cursor: '|',
                          )).toList(),
                          repeatForever: true,
                          pause: const Duration(milliseconds: 1800),
                        ),
                      ),
                      const Spacer(flex: 1),
                      Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: Theme.of(context).cardColor,
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                        ),
                        padding: const EdgeInsets.fromLTRB(24, 28, 24, 40),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          if (_googleTicket != null) _googleLinkNote(),
                          Text('Phone Number'.tr, style: const TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _phoneController,
                            focusNode: _phoneFocus,
                            keyboardType: TextInputType.phone,
                            // Digits only; a pasted "+91 98765 43210" becomes
                            // "9876543210" rather than being cut off at 10 chars.
                            inputFormatters: const [IndianPhoneInputFormatter()],
                            autofillHints: const [AutofillHints.telephoneNumberNational],
                            maxLength: 10,
                            decoration: InputDecoration(
                              hintText: 'Enter your phone number'.tr,
                              counterText: '',
                              prefixIcon: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                child: Text('+91', style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.bold, fontSize: 16)),
                              ),
                              prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text("We'll send a 6-digit OTP to verify your number".tr, style: TextStyle(fontSize: 12, color: RideUi.muted(context))),
                          const SizedBox(height: 20),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: _loading ? null : _sendOtp,
                              style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                              child: _loading
                                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                  : Text('Send OTP'.tr),
                            ),
                          ),
                          // "Continue with Google" (Android only, see GoogleAuth):
                          // a linked account signs straight in; a new one is
                          // linked by the phone OTP that follows.
                          if (GoogleAuth.available && _googleTicket == null) ...[
                            const SizedBox(height: 14),
                            Row(children: [
                              const Expanded(child: Divider()),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                child: Text('or'.tr, style: TextStyle(fontSize: 12, color: RideUi.muted(context))),
                              ),
                              const Expanded(child: Divider()),
                            ]),
                            const SizedBox(height: 14),
                            GoogleSignInButton(
                              label: 'Continue with Google'.tr,
                              loading: _googleLoading,
                              onPressed: _loading ? null : _continueWithGoogle,
                            ),
                          ],
                          const SizedBox(height: 16),
                          // Signing in is the consent: the Terms and the
                          // Privacy Policy (web pages), the versions recorded
                          // with the OTP check (OtpScreen).
                          const LegalConsentText(key: ValueKey('login-legal')),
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
}
