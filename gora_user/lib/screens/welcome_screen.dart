import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import '../l10n/l10n.dart';
import 'legal_screens.dart';
import 'login_screen.dart';

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  // "T&Cs" and "Privacy Policy" in the footer open the in-app texts (each
  // with its "Read the full version online" link).
  late final TapGestureRecognizer _termsTap = TapGestureRecognizer()
    ..onTap = () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RiderTermsScreen()));
  late final TapGestureRecognizer _privacyTap = TapGestureRecognizer()
    ..onTap = () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RiderPrivacyScreen()));

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(seconds: 2),
      vsync: this,
    )..repeat();

    _animation = Tween<double>(begin: -1.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          // Background Image with Opacity Gradient
          Positioned.fill(
            child: ShaderMask(
              shaderCallback: (rect) {
                return LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withAlpha(26),  // 10% opacity
                    Colors.black.withAlpha(102), // 40% opacity
                    Colors.black.withAlpha(102), // 40% opacity
                    Colors.black.withAlpha(26),  // 10% opacity
                  ],
                  stops: const [0.0, 0.3, 0.7, 1.0],
                ).createShader(rect);
              },
              blendMode: BlendMode.dstIn,
              child: Image.asset(
                'assets/images/1779181224732.png',
                fit: BoxFit.cover,
                // A missing picture leaves the plain page — never a developer
                // message in front of a rider.
                errorBuilder: (context, error, stackTrace) => const SizedBox.expand(),
              ),
            ),
          ),

          // Foreground Content
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Spacer(),

                // Bottom Section: Title, Animated Line, Button and Footer
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(24.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Title Text
                      Text(
                        'Explore new ways to travel with Gora Cabs'.tr,
                        style: TextStyle(
                          fontSize: 16, // Increased from 16 to 18
                          fontWeight: FontWeight.bold,
                          color: Theme.of(context).colorScheme.onSurface,
                          shadows: [
                            Shadow(
                              // A soft halo behind the text: light on the light
                              // theme, dark on the dark one.
                              color: Theme.of(context).brightness == Brightness.dark ? Colors.black54 : Colors.white70,
                              offset: const Offset(0, 1),
                              blurRadius: 2,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      
                      // Animated Moving Line
                      _buildAnimatedLine(),
                      
                      const SizedBox(height: 32),
                      
                      // Continue Button
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const LoginScreen()),
                            );
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.black,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            elevation: 8,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: Text(
                            'Continue with Phone Number'.tr,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      
                      const SizedBox(height: 20),
                      
                      // Footer Text
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text.rich(
                          key: const ValueKey('welcome-legal'),
                          TextSpan(children: _legalSpans(context)),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.onSurface,
                            fontWeight: FontWeight.w500,
                            height: 1.4,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The footer sentence with its two links, wherever the language puts them.
  List<InlineSpan> _legalSpans(BuildContext context) {
    final link = TextStyle(
      color: Theme.of(context).brightness == Brightness.dark ? AppTheme.darkPrimary : AppTheme.primaryBlue,
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.underline,
    );
    final text = 'By continuing, you agree that you have read and accept our {terms} and {privacy}'.tr;
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in RegExp(r'\{(terms|privacy)\}').allMatches(text)) {
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      final terms = m.group(1) == 'terms';
      spans.add(TextSpan(
        text: terms ? 'Terms & Conditions'.tr : 'Privacy Policy'.tr,
        style: link,
        recognizer: terms ? _termsTap : _privacyTap,
      ));
      at = m.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return spans;
  }

  Widget _buildAnimatedLine() {
    return Container(
      width: 350, // Increased from 150 to 350
      height: 4,
      decoration: BoxDecoration(
        color: Colors.grey.withAlpha(50),
        borderRadius: BorderRadius.circular(2),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: AnimatedBuilder(
          animation: _animation,
          builder: (context, child) {
            return FractionalTranslation(
              translation: Offset(_animation.value, 0),
              child: Container(
                width: 80, // Increased from 50 to 80
                height: 4,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      AppTheme.primaryBlue.withAlpha(0),
                      AppTheme.primaryBlue,
                      AppTheme.primaryBlue.withAlpha(0),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
