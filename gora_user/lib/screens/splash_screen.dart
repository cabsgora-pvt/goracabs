import 'dart:async';
import 'package:flutter/material.dart';
import '../services/api_service.dart';
import 'home_screen.dart';
import 'welcome_screen.dart';

// Branded loading splash shown right after the native splash.
// Displays the app logo on the navy brand background, then routes
// to Home (if logged in) or Welcome.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  /// The shortest time the splash stays up, so it does not flash. It used to
  /// wait a fixed 1.8 s on every start, whatever the real work took.
  static const minShown = Duration(milliseconds: 600);

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _scale;
  late final Animation<double> _fade;

  static const Color _bg = Color(0xFF010920); // matches the splash artwork background

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
    _scale = Tween<double>(begin: 0.7, end: 1.0).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack));
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeIn);
    _ctrl.forward();
    _boot();
  }

  Future<void> _boot() async {
    // The real work — reading the token from secure storage (moving an older
    // build's out of SharedPreferences) — runs alongside the minimum wait:
    // the splash leaves as soon as both are done.
    final results = await Future.wait<Object?>([
      ApiService.getToken().catchError((Object _) => null),
      Future<void>.delayed(SplashScreen.minShown),
    ]);
    final token = results.first as String?;
    final loggedIn = token != null && token.isNotEmpty;
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => loggedIn ? const HomeScreen() : const WelcomeScreen(),
    ));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Full splash artwork
          FadeTransition(
            opacity: _fade,
            child: ScaleTransition(
              scale: _scale,
              child: Image.asset('assets/images/splashscreen.png', fit: BoxFit.contain),
            ),
          ),
          // Loading indicator pinned near the bottom
          Positioned(
            left: 0, right: 0, bottom: 56,
            child: Column(
              children: const [
                SizedBox(
                  width: 26, height: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.4, valueColor: AlwaysStoppedAnimation(Colors.white)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
