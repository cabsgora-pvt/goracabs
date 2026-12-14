import 'package:flutter/foundation.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Which app store this build talks about, and the store links it may show.
//
// The admin sets one store link per platform (GET /api/app-config →
// config.versions.{android,ios}.storeUrl; an older server sends only
// config.version, the Android one). "Rate us", the store link in the share
// text and the update screen's button all use the link for THIS phone's
// platform. With none set they are hidden (the share text links the website).
// An iPhone never gets a Google Play link, whatever the config says.
// ─────────────────────────────────────────────────────────────────────────────

/// The platform whose store / version settings apply.
enum StorePlatform { android, ios }

class StoreLinks {
  StoreLinks._();

  /// Replaces the phone's own platform in tests; null = the real one.
  static StorePlatform? debugPlatform;

  /// The phone's platform: iOS on an iPhone, Android everywhere else.
  static StorePlatform get platform =>
      debugPlatform ?? (defaultTargetPlatform == TargetPlatform.iOS ? StorePlatform.ios : StorePlatform.android);

  /// 'android' or 'ios': the key in config.versions and the `platform` query.
  static String get platformName => platform.name;

  /// What the share text links to when no store link is set.
  static const websiteUrl = 'https://goracabs.com';

  /// A Google Play link: the web page or a market: link.
  static bool isPlayLink(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null) return false;
    if (u.scheme == 'market') return true;
    return u.host == 'play.google.com' || u.host.endsWith('.play.google.com');
  }

  /// [url] when it may be shown on [on] (default: this phone): an https
  /// address, and on iOS never a Google Play one. Otherwise ''.
  static String usable(String? url, {StorePlatform? on}) {
    final s = (url ?? '').trim();
    if (s.isEmpty) return '';
    final u = Uri.tryParse(s);
    if (u == null || u.scheme != 'https' || u.host.isEmpty) return '';
    if ((on ?? platform) == StorePlatform.ios && isPlayLink(s)) return '';
    return s;
  }

  /// This platform's version settings in an app config: versions[platform]
  /// when the server sends it, else the older single `version` block.
  static Map? versionBlockOf(Map? cfg, {StorePlatform? on}) {
    final p = on ?? platform;
    final versions = cfg?['versions'];
    if (versions is Map && versions[p.name] is Map) return versions[p.name] as Map;
    final old = cfg?['version'];
    return old is Map ? old : null;
  }

  /// The store link for this phone from an app config, or '' (none set, or
  /// one this platform may not show).
  static String storeUrlOf(Map? cfg, {StorePlatform? on}) =>
      usable('${versionBlockOf(cfg, on: on)?['storeUrl'] ?? ''}', on: on);

  /// The link the share texts carry: the store link, else the website.
  static String shareUrlOf(Map? cfg, {StorePlatform? on}) {
    final s = storeUrlOf(cfg, on: on);
    return s.isNotEmpty ? s : websiteUrl;
  }
}
