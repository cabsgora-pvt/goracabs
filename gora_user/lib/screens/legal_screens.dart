import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_version.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../utils/app_contact.dart';
import '../utils/share_origin.dart';
import '../utils/store_links.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Legal pages, the store page and "Share App".
//
// The Privacy Policy and the Terms are the web pages (config.links, else
// config.legal, else goracabs.com/privacy and /terms), opened in the in-app
// browser. The app keeps no copy of its own: three different in-app versions
// had drifted apart from the real policy.
//
// "Rate us" and the store link in the share text are this platform's store
// page from the admin (StoreLinks): none set, no "Rate us", and the share text
// links the website. An iPhone never gets a Google Play link.
// ─────────────────────────────────────────────────────────────────────────────

/// The app config as already fetched, or null. Asks for it in the background
/// when it is not there yet, so the next tap has the admin's links.
Map<String, dynamic>? _configNow() {
  final cfg = ApiService.cachedAppConfig;
  if (cfg == null) ApiService.getAppConfig().catchError((_) => <String, dynamic>{});
  return cfg;
}

/// This platform's store page from the admin, or '' when none is set.
String riderStoreUrl([Map? cfg]) => StoreLinks.storeUrlOf(cfg ?? ApiService.cachedAppConfig);

/// Opens this platform's store page; does nothing without one ("Rate us" is
/// hidden then).
Future<void> openRiderStorePage(BuildContext context) async {
  final url = riderStoreUrl();
  if (url.isEmpty) return;
  var ok = false;
  try {
    ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the store'.tr)));
  }
}

/// The text "Share App" sends, in the app's language: the store page for
/// this platform, else the website.
String shareAppText([Map? cfg]) =>
    'Book bikes, autos and cabs with Gora Cabs — safe, fast and reliable. Download: {url}'
        .trf({'url': StoreLinks.shareUrlOf(cfg ?? ApiService.cachedAppConfig)});

Future<void> shareRiderApp(BuildContext context) =>
    Share.share(shareAppText(), subject: 'Gora Cabs', sharePositionOrigin: shareOriginOf(context));

/// The invite a rider shares: with Refer & Earn on (admin) and their own
/// code, the code and what both get; otherwise the plain "Share App" text.
String inviteText(Map? cfg, Map? referral) {
  final code = referral?['code'];
  if (!referralEnabledOf(cfg) || referral?['enabled'] == false || code is! String || code.isEmpty) {
    return shareAppText(cfg);
  }
  final mine = referral?['rewardAmount'];
  final fromCfg = ((cfg?['referral'] as Map?)?['rewardAmount']);
  final reward = mine is num ? mine : fromCfg is num ? fromCfg : 0;
  return 'Ride with Gora Cabs! Sign up with my code {code} and after your first ride we both get {reward} in our Gora wallets. Download: {url}'
      .trf({'code': code, 'reward': rupees(reward), 'url': StoreLinks.shareUrlOf(cfg)});
}

/// Home menu "Share & Invite": the rider's referral invite when Refer & Earn
/// is on (their code is asked for, 5 s at most), else the app link. Never
/// fails: no code (offline, logged out) shares the app link.
Future<void> shareInvite(BuildContext context) async {
  final origin = shareOriginOf(context);
  final cfg = ApiService.cachedAppConfig;
  Map<String, dynamic>? referral;
  if (referralEnabledOf(cfg)) {
    try {
      referral = await ApiService.getReferral().timeout(const Duration(seconds: 5));
    } catch (_) {
      referral = null;
    }
  }
  final text = inviteText(cfg, referral);
  await Share.share(text,
      subject: text == shareAppText(cfg) ? 'Gora Cabs' : 'Join me on Gora Cabs'.tr, sharePositionOrigin: origin);
}

/// The support address in the About box is the admin's (app config, already
/// fetched by home), else the default one.
void showAboutGora(BuildContext context) => showAboutDialog(
      context: context,
      applicationName: 'Gora Cabs',
      applicationVersion: 'Version {v}'.trf({'v': kAppVersion}),
      applicationLegalese: 'Bike, auto, cab, rental, outstation, parcel and hire-a-driver rides.\nSupport: {email}'
          .trf({'email': supportEmailOf(ApiService.cachedAppConfig)}),
    );

/// Opens [url] in the in-app browser (the phone's browser when that cannot
/// be used); says so when neither opens.
Future<void> openLegalPage(BuildContext context, String url) async {
  final uri = Uri.parse(url);
  var ok = false;
  try {
    ok = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  } catch (_) {}
  if (!ok) {
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the page'.tr)));
  }
}

/// The Privacy Policy web page.
Future<void> openPrivacyPolicy(BuildContext context) =>
    openLegalPage(context, legalUrlOf(_configNow(), terms: false));

/// The Terms & Conditions web page.
Future<void> openTerms(BuildContext context) => openLegalPage(context, legalUrlOf(_configNow(), terms: true));

/// "By continuing, you agree that you have read and accept our Terms &
/// Conditions and Privacy Policy", the two names opening the web pages. On the
/// welcome, login and sign-up screens: continuing (the OTP) is the consent,
/// which the server records with the versions in config.legal (verify-otp).
class LegalConsentText extends StatefulWidget {
  final TextAlign textAlign;
  final double fontSize;
  const LegalConsentText({super.key, this.textAlign = TextAlign.center, this.fontSize = 12});

  @override
  State<LegalConsentText> createState() => _LegalConsentTextState();
}

class _LegalConsentTextState extends State<LegalConsentText> {
  late final TapGestureRecognizer _termsTap = TapGestureRecognizer()..onTap = () => openTerms(context);
  late final TapGestureRecognizer _privacyTap = TapGestureRecognizer()..onTap = () => openPrivacyPolicy(context);

  @override
  void initState() {
    super.initState();
    // Before the first tap: the admin's links (and the policy versions the
    // OTP sign-in sends) when the server is reachable.
    _configNow();
  }

  @override
  void dispose() {
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = TextStyle(
      color: Theme.of(context).brightness == Brightness.dark ? AppTheme.darkPrimary : AppTheme.primaryBlue,
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.underline,
    );
    final text = 'By continuing, you agree that you have read and accept our {terms} and {privacy}'.tr;
    final spans = <InlineSpan>[];
    var at = 0;
    // The two links wherever the language puts them.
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
    return Text.rich(
      TextSpan(children: spans),
      textAlign: widget.textAlign,
      style: TextStyle(
        fontSize: widget.fontSize,
        color: Theme.of(context).colorScheme.onSurface,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
    );
  }
}
