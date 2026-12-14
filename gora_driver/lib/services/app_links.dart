import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_version.dart';
import '../l10n/l10n.dart';

/// The platform name the server's app-config is asked for and read by
/// (C1: `versions.android` / `versions.ios`). Replaceable in tests.
String Function() platformName = () => Platform.isIOS ? 'ios' : 'android';

/// The public pages and the current legal versions, from
/// GET /api/app-config?app=driver (C1 `links`, C6 `legal`):
///
/// * `config.links {privacyUrl, termsUrl, supportUrl, deleteAccountUrl}`
///   (new servers), else the older `config.legal {privacyUrl, termsUrl}`,
///   else the live site's pages. Only absolute https links are used.
/// * `config.legal {termsVersion, privacyVersion}` (new servers; also read at
///   the top level, `legal`, in case the server puts it there): sent with the
///   OTP check as the consent record. Old servers send none, and then the
///   app sends no consent (the server records its current versions).
class AppLinks {
  static const defaultPrivacyUrl = 'https://goracabs.com/privacy';
  static const defaultTermsUrl = 'https://goracabs.com/terms';
  static const defaultSupportUrl = 'https://goracabs.com/support';
  static const defaultDeleteAccountUrl = 'https://goracabs.com/delete-account';

  final String privacyUrl, termsUrl, supportUrl, deleteAccountUrl;
  final String termsVersion, privacyVersion;
  /// This platform's `storeUrl` as the server sent it (see [storeUrl]).
  final String rawStoreUrl;

  const AppLinks({
    this.privacyUrl = defaultPrivacyUrl,
    this.termsUrl = defaultTermsUrl,
    this.supportUrl = defaultSupportUrl,
    this.deleteAccountUrl = defaultDeleteAccountUrl,
    this.termsVersion = '',
    this.privacyVersion = '',
    this.rawStoreUrl = '',
  });

  /// The store page for this platform ([storeUrlFor]); empty = no store
  /// button and no "Rate the app".
  String get storeUrl => storeUrlFor(platformName(), rawStoreUrl);

  static String _https(Object? v) {
    final s = (v ?? '').toString().trim();
    return s.startsWith('https://') ? s : '';
  }

  /// From the app-config reply ([res], the whole body) or its `config` map.
  factory AppLinks.fromConfig(Object? res) {
    final cfg = res is Map && res['config'] is Map ? res['config'] as Map : res;
    Map m(Object? v) => v is Map ? v : const {};
    final c = m(cfg);
    final links = m(c['links']);
    final legal = m(c['legal']);
    final topLegal = res is Map ? m(res['legal']) : const {};
    String pick(String key, String fallback) {
      for (final v in [links[key], legal[key]]) {
        final u = _https(v);
        if (u.isNotEmpty) return u;
      }
      return fallback;
    }

    String version(String key) {
      for (final v in [legal[key], topLegal[key]]) {
        final s = (v ?? '').toString().trim();
        if (s.isNotEmpty) return s;
      }
      return '';
    }

    return AppLinks(
      privacyUrl: pick('privacyUrl', defaultPrivacyUrl),
      termsUrl: pick('termsUrl', defaultTermsUrl),
      supportUrl: pick('supportUrl', defaultSupportUrl),
      deleteAccountUrl: pick('deleteAccountUrl', defaultDeleteAccountUrl),
      termsVersion: version('termsVersion'),
      privacyVersion: version('privacyVersion'),
      rawStoreUrl: () {
        final v = versionSettingsFor(c, platformName());
        return v is Map ? (v['storeUrl'] ?? '').toString().trim() : '';
      }(),
    );
  }

  /// `{terms, privacy}` for verify-otp — only when the server named both.
  Map<String, String>? get consent =>
      termsVersion.isNotEmpty && privacyVersion.isNotEmpty ? {'terms': termsVersion, 'privacy': privacyVersion} : null;

  static AppLinks _current = const AppLinks();

  /// The last links the server gave in this app run (the live site's pages
  /// until then).
  static AppLinks get current => _current;

  /// Kept from any app-config reply (AppUpdate.check reads it at start).
  static void remember(Object? res) {
    if (res is! Map) return;
    if (res['config'] is! Map && res['links'] is! Map && res['legal'] is! Map) return;
    _current = AppLinks.fromConfig(res);
  }

  @visibleForTesting
  static void resetForTest() => _current = const AppLinks();

  /// Opens a web page: in an in-app browser tab, else the browser. A seam
  /// for tests. True when something opened.
  @visibleForTesting
  static Future<bool> Function(Uri uri) launch = _launch;

  static Future<bool> _launch(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.inAppBrowserView)) return true;
    } catch (_) {}
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Opens [url]; when nothing can, says so with the address.
  static Future<void> open(BuildContext context, String url) async {
    final ok = await launch(Uri.parse(url));
    if (ok || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('link_open_failed'),
      content: Text('Could not open {url}'.trf({'url': url})),
    ));
  }

  static Future<void> openPrivacy(BuildContext context) => open(context, current.privacyUrl);
  static Future<void> openTerms(BuildContext context) => open(context, current.termsUrl);
}

/// The store page for this platform (C1): the server's `storeUrl` when it is
/// an https link. On Android, with none set, the Play Store page — the app's
/// own listing, always right for an Android install. On iOS, with none set
/// (or a Play link by mistake), nothing: no store button and no "Rate the
/// app" — never a Play link on an iPhone.
String storeUrlFor(String platform, Object? raw) {
  final s = (raw ?? '').toString().trim();
  final https = s.startsWith('https://') ? s : '';
  if (platform == 'ios') {
    return https.contains('play.google.com') ? '' : https;
  }
  return https.isNotEmpty ? https : defaultStoreUrl;
}

/// This platform's version settings (C1 `versions[platform]`), falling back
/// to the old top-level `version` — which is Android's — on Android only.
Object? versionSettingsFor(Map cfg, String platform) {
  final versions = cfg['versions'];
  if (versions is Map && versions[platform] is Map) return versions[platform];
  return platform == 'android' ? cfg['version'] : null;
}
