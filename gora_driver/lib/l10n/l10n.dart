import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'strings_hi.dart';

/// The driver app's language: English (default) or Hindi.
///
/// Strings are written in English in the code and looked up in [hiStrings]
/// when Hindi is on — `'Where to?'.tr` — so a missing translation just shows
/// the English text. Placeholders use braces: `'{n} rides'.trf({'n': 12})`.
///
/// Changing the language rebuilds from the home screen (see LanguageScreen),
/// so every visible string is read again.
class L10n extends ChangeNotifier {
  L10n._();
  static final L10n instance = L10n._();

  static const _key = 'app_lang';
  static const supported = <String, String>{'en': 'English', 'hi': 'हिंदी'};

  static String _code = 'en';
  static String get code => _code;
  static bool get isHindi => _code == 'hi';

  /// Reads the saved language (call once before runApp).
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getString(_key);
      if (v != null && supported.containsKey(v)) _code = v;
    } catch (_) {}
  }

  Future<void> set(String code) async {
    if (!supported.containsKey(code) || code == _code) return;
    _code = code;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, code);
    } catch (_) {}
  }

  /// Test hook.
  @visibleForTesting
  static void debugSet(String code) => _code = code;

  static String t(String en) => _code == 'hi' ? (hiStrings[en] ?? en) : en;

  static String f(String en, Map<String, Object?> args) {
    var s = t(en);
    args.forEach((k, v) => s = s.replaceAll('{$k}', '${v ?? ''}'));
    return s;
  }
}

extension Tr on String {
  /// This English string in the app's language.
  String get tr => L10n.t(this);

  /// With `{name}` placeholders filled from [args].
  String trf(Map<String, Object?> args) => L10n.f(this, args);
}
