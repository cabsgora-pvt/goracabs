import 'dart:convert';
import 'dart:ui' show Locale;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';
import 'strings_hi.dart';

/// The driver app's language: English (default), Hindi, Gujarati, Marathi, Punjabi,
/// Bengali or Rajasthani.
///
/// Strings are written in English in the code and looked up for the chosen
/// language — `'Where to?'.tr` — so a missing translation just shows the
/// English text (Rajasthani falls back to Hindi first). Placeholders use
/// braces: `'{n} rides'.trf({'n': 12})`.
///
/// Hindi lives in Dart maps ([hiStrings]); the other languages are JSON files
/// in assets/l10n/<code>.json (English text → translation), read once when the
/// language is loaded or picked.
///
/// Changing the language rebuilds the app, so every visible string is read
/// again.
class L10n extends ChangeNotifier {
  L10n._();
  static final L10n instance = L10n._();

  static const _key = 'app_lang';

  /// Code → the language's own name, in the order the picker shows them.
  static const supported = <String, String>{
    'en': 'English',
    'hi': 'हिंदी',
    'gu': 'ગુજરાતી',
    'mr': 'मराठी',
    'pa': 'ਪੰਜਾਬੀ',
    'bn': 'বাংলা',
    'raj': 'राजस्थानी',
  };

  /// Code → the name in English (the picker's second line).
  static const englishNames = <String, String>{
    'en': 'English',
    'hi': 'Hindi',
    'gu': 'Gujarati',
    'mr': 'Marathi',
    'pa': 'Punjabi',
    'bn': 'Bengali',
    'raj': 'Rajasthani',
  };

  /// Code → one letter in the language's script (the picker's badge).
  static const glyphs = <String, String>{
    'en': 'A', 'hi': 'अ', 'gu': 'અ', 'mr': 'म', 'pa': 'ਅ', 'bn': 'অ', 'raj': 'रा',
  };

  /// Material/Cupertino widgets (date pickers, OK/Cancel) support every
  /// language here except Rajasthani, which uses Hindi's.
  static const materialLocales = <Locale>[
    Locale('en'), Locale('hi'), Locale('gu'), Locale('mr'), Locale('pa'), Locale('bn'),
  ];

  static String _code = 'en';
  static Map<String, String> _strings = const {};

  static String get code => _code;
  static bool get isHindi => _code == 'hi';

  /// English is on. Anything else is an Indian script: no letter-spacing,
  /// dense typography, and server English swapped for the app's text.
  static bool get isEnglish => _code == 'en';

  /// The locale for Material widgets (Rajasthani → Hindi).
  static Locale get materialLocale => Locale(_code == 'raj' ? 'hi' : _code);

  static bool _usesAsset(String code) => code != 'en' && code != 'hi';

  /// The translations of a JSON language, or {} if the file can't be read.
  static Future<Map<String, String>> _readAsset(String code) async {
    try {
      final raw = await rootBundle.loadString('assets/l10n/$code.json');
      final m = jsonDecode(raw);
      if (m is Map) return m.map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {}
    return const {};
  }

  /// Reads the saved language (call once before runApp).
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getString(_key);
      if (v != null && supported.containsKey(v)) {
        if (_usesAsset(v)) _strings = await _readAsset(v);
        _code = v;
      }
    } catch (_) {}
  }

  Future<void> set(String code) async {
    if (!supported.containsKey(code) || code == _code) return;
    _strings = _usesAsset(code) ? await _readAsset(code) : const {};
    _code = code;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, code);
    } catch (_) {}
  }

  /// Test hook: switch language without prefs or assets; [strings] stands in
  /// for a JSON language's file.
  @visibleForTesting
  static void debugSet(String code, [Map<String, String> strings = const {}]) {
    _code = code;
    _strings = strings;
  }

  static String t(String en) {
    switch (_code) {
      case 'en':
        return en;
      case 'hi':
        return hiStrings[en] ?? en;
      case 'raj':
        return _strings[en] ?? hiStrings[en] ?? en;
      default:
        return _strings[en] ?? en;
    }
  }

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
