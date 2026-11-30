import 'package:shared_preferences/shared_preferences.dart';
import '../../../config/app_config.dart';

/// How often an app-open popup may show (the admin's choice, per popup).
enum PopupEvery {
  /// Every app start (once per process).
  open,

  /// At most once per calendar day (the phone's date), per popup.
  day,

  /// Once ever, per popup.
  once,
}

/// The admin's app-open popup ("ad" / announcement) for drivers:
/// GET /api/banners/popup?app=driver →
/// `{popup: {id, title, imageUrl, linkUrl, buttonText, showEvery} | null}`.
class HomePopupAd {
  final String id;
  final String title;

  /// The full image URL (a server path such as /uploads/x.jpg made absolute).
  final String imageUrl;

  /// An http(s) link, or '' for none.
  final String linkUrl;

  /// The admin's label for the link button ('' — the app's own "Know more").
  final String buttonText;
  final PopupEvery every;

  const HomePopupAd({
    required this.id,
    required this.imageUrl,
    this.title = '',
    this.linkUrl = '',
    this.buttonText = '',
    this.every = PopupEvery.day,
  });

  bool get hasLink => linkUrl.isNotEmpty;

  /// The popup in a reply, or null when there is none, the reply is an error,
  /// or it has no id or no image (nothing to show).
  static HomePopupAd? fromResponse(Map<String, dynamic>? res) {
    if (res == null || res['error'] != null) return null;
    final p = res['popup'];
    if (p is! Map) return null;
    final id = (p['id'] ?? '').toString().trim();
    final image = popupImageUrl((p['imageUrl'] ?? '').toString());
    if (id.isEmpty || image.isEmpty) return null;
    return HomePopupAd(
      id: id,
      imageUrl: image,
      title: (p['title'] ?? '').toString().trim(),
      linkUrl: popupLink((p['linkUrl'] ?? '').toString()),
      buttonText: (p['buttonText'] ?? '').toString().trim(),
      every: popupEvery(p['showEvery']),
    );
  }
}

/// [raw] as a full URL: an absolute http(s) URL as it is, a server path
/// (/uploads/x.jpg) on the server (AppConfig.imageUrl); '' when blank.
String popupImageUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  // Anything else that looks like a URL (ftp:, data:, a typo) is not loaded.
  if (s.contains('://')) return '';
  return AppConfig.imageUrl(s.startsWith('/') ? s : '/$s');
}

/// [raw] when it is a web link the phone's browser can open, else ''. An
/// in-app path (/offers) or any other scheme is dropped: the popup only opens
/// web links.
String popupLink(String raw) {
  final s = raw.trim();
  final u = Uri.tryParse(s);
  if (u == null || (u.scheme != 'http' && u.scheme != 'https') || u.host.isEmpty) return '';
  return s;
}

/// 'open' / 'day' / 'once'; anything else counts as 'day', the server's own
/// default.
PopupEvery popupEvery(Object? v) => switch ((v ?? '').toString().trim().toLowerCase()) {
      'open' => PopupEvery.open,
      'once' => PopupEvery.once,
      _ => PopupEvery.day,
    };

/// When each popup was last shown on this phone (SharedPreferences, one key
/// per popup id, holding the local date it was shown).
class PopupSeen {
  PopupSeen._();

  static const prefix = 'home_popup_seen_';
  static String keyOf(String id) => '$prefix$id';

  /// yyyy-mm-dd of [t] (the phone's local calendar day).
  static String dayOf(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  /// Whether [ad] may show now. 'open' always may (the caller already allows
  /// one try per app start); 'day' unless it was shown today; 'once' unless
  /// it was ever shown.
  static bool isDue(HomePopupAd ad, SharedPreferences prefs, DateTime now) {
    final seen = prefs.getString(keyOf(ad.id));
    return switch (ad.every) {
      PopupEvery.open => true,
      PopupEvery.day => seen != dayOf(now),
      PopupEvery.once => seen == null || seen.isEmpty,
    };
  }

  /// Records that [ad] was shown on [now]'s day.
  static Future<void> mark(HomePopupAd ad, SharedPreferences prefs, DateTime now) =>
      prefs.setString(keyOf(ad.id), dayOf(now));
}
