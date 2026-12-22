import '../l10n/l10n.dart';
import 'driver_api_service.dart';
import 'push_service.dart';

/// Item 23 (review 2026-12-22): the app's language, told to Gora so what it
/// sends this captain (pushes, messages) can be in that language.
///
/// It goes with the push token (DriverApiService.saveFcmToken adds it), and
/// alone — `{language}` on the same endpoint — when the captain picks another
/// language (chooseLanguage). An older server ignores it, or refuses the
/// call without a token: nothing is shown either way.
class LanguageSync {
  LanguageSync._();

  /// The codes the server takes — the app's own (L10n.supported).
  static const codes = ['en', 'hi', 'gu', 'mr', 'pa', 'bn', 'raj'];

  /// The captain picked [code]: sent alone. Not taken (no connection, an
  /// older server): the push token goes again with it on the next resume.
  static Future<void> changed(String code) async {
    if (!await send(code)) PushService.resendToken();
  }

  /// Sends [code] (default: the app's language now) alone. Signed out, no
  /// connection or a refusal: false. Never throws.
  static Future<bool> send([String? code]) async {
    final c = code ?? L10n.code;
    if (!codes.contains(c)) return false;
    try {
      final session = await DriverApiService.getToken();
      if (session == null || session.isEmpty) return false;
      final r = await DriverApiService.saveLanguage(c);
      return r['success'] == true;
    } catch (_) {
      return false;
    }
  }
}
