import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/constants/app_colors.dart';

/// The app's look: Light, Dark or Same as phone (Settings → Appearance).
///
/// [AppColors.dark] — which every Cap / AppColors colour reads — always holds
/// the look actually on screen, so for "Same as phone" it follows the phone's
/// own light/dark setting, live (didChangePlatformBrightness). [mode] is that
/// resolved look too, never ThemeMode.system, so the Material theme and the
/// AppColors tokens can never disagree.
///
/// Saved as 'driver_theme_mode' ('light' | 'dark' | 'system'); the older
/// 'driver_dark' bool is still written, and read when no mode was saved.
class ThemeProvider extends ChangeNotifier with WidgetsBindingObserver {
  static const _modeKey = 'driver_theme_mode';
  static const _legacyKey = 'driver_dark';

  ThemeMode _choice = ThemeMode.light;
  bool _dark = false;
  bool _observing = false;

  /// What the driver picked: light, dark or system ("Same as phone").
  ThemeMode get choice => _choice;
  /// True when the app is drawn dark right now.
  bool get isDark => _dark;
  ThemeMode get mode => _dark ? ThemeMode.dark : ThemeMode.light;

  ThemeProvider() {
    try {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    } catch (_) {}
    _load();
  }

  static bool _phoneIsDark() {
    try {
      return WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    } catch (_) {
      return false;
    }
  }

  void _apply() {
    final dark = switch (_choice) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system => _phoneIsDark(),
    };
    _dark = dark;
    AppColors.dark = dark; // flip all surface/text colors app-wide
  }

  Future<void> _load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final saved = p.getString(_modeKey);
      _choice = switch (saved) {
        'dark' => ThemeMode.dark,
        'system' => ThemeMode.system,
        'light' => ThemeMode.light,
        _ => (p.getBool(_legacyKey) ?? false) ? ThemeMode.dark : ThemeMode.light,
      };
      _apply();
      notifyListeners();
    } catch (_) {}
  }

  /// Light, dark, or ThemeMode.system for "Same as phone".
  Future<void> setChoice(ThemeMode m) async {
    _choice = m;
    _apply();
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_modeKey, switch (m) { ThemeMode.dark => 'dark', ThemeMode.system => 'system', ThemeMode.light => 'light' });
      await p.setBool(_legacyKey, _dark);
    } catch (_) {}
  }

  /// Dark on / off (the older switch).
  Future<void> toggle(bool v) => setChoice(v ? ThemeMode.dark : ThemeMode.light);

  @override
  void didChangePlatformBrightness() {
    if (_choice != ThemeMode.system) return;
    final was = _dark;
    _apply();
    if (was != _dark) notifyListeners();
  }

  @override
  void dispose() {
    if (_observing) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
    }
    super.dispose();
  }
}
