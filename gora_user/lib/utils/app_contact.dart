// Contact details, legal links and the Refer & Earn switch, read from the
// admin's app config (GET /api/app-config?app=user → config). One place, so
// no screen carries its own copy of an address or a promise.

/// Used only when the admin left `support.email` empty.
const kFallbackSupportEmail = 'support@goracabs.com';

/// The full legal texts online, when the config does not name them.
const kDefaultPrivacyUrl = 'https://goracabs.com/privacy';
const kDefaultTermsUrl = 'https://goracabs.com/terms';

String? _text(dynamic v) {
  final s = (v ?? '').toString().trim();
  return s.isEmpty ? null : s;
}

Map? _part(Map? cfg, String key) {
  final v = cfg?[key];
  return v is Map ? v : null;
}

/// config.support.email, or [kFallbackSupportEmail] when it is empty.
String supportEmailOf(Map? cfg) => _text(_part(cfg, 'support')?['email']) ?? kFallbackSupportEmail;

/// config.support.phone, or null: with no number configured, no Call row is
/// shown (never a made-up one).
String? supportPhoneOf(Map? cfg) => _text(_part(cfg, 'support')?['phone']);

/// [raw] when it is a web address, else null.
String? _webUrl(dynamic raw) {
  final s = _text(raw);
  final u = s == null ? null : Uri.tryParse(s);
  return u != null && (u.scheme == 'https' || u.scheme == 'http') && u.host.isNotEmpty ? s : null;
}

/// The Terms / Privacy Policy web page: config.links.termsUrl / privacyUrl
/// (a newer server), else config.legal.termsUrl / privacyUrl, else the
/// default page. Only web addresses are used.
String legalUrlOf(Map? cfg, {required bool terms}) {
  final key = terms ? 'termsUrl' : 'privacyUrl';
  return _webUrl(_part(cfg, 'links')?[key]) ??
      _webUrl(_part(cfg, 'legal')?[key]) ??
      (terms ? kDefaultTermsUrl : kDefaultPrivacyUrl);
}

/// The versions of the Terms and the Privacy Policy the rider agrees to by
/// signing in (config.legal.termsVersion / privacyVersion), sent with
/// verify-otp as `consent: {terms, privacy}`. Null when the config does not
/// carry both (an older server): nothing is sent then, and the server records
/// its own current versions.
Map<String, String>? consentVersionsOf(Map? cfg) {
  final legal = _part(cfg, 'legal');
  final terms = _text(legal?['termsVersion']);
  final privacy = _text(legal?['privacyVersion']);
  if (terms == null || privacy == null) return null;
  return {'terms': terms, 'privacy': privacy};
}

/// A mailto: link to [email] with [subject]. Spaces are written %20:
/// Uri(queryParameters: ...) writes "+", which mail apps show as is
/// ("Gora+Cabs+support").
Uri mailtoUri(String email, {String subject = ''}) => Uri(
      scheme: 'mailto',
      path: email,
      query: subject.isEmpty ? null : 'subject=${Uri.encodeComponent(subject)}',
    );

/// Refer & Earn is shown only when the admin switched it on
/// (config.referral.enabled == true). Off by default: nothing is paid then.
bool referralEnabledOf(Map? cfg) => _part(cfg, 'referral')?['enabled'] == true;

/// "₹100", "₹12.50": an amount as the app shows money.
String rupees(num? v) {
  final n = v ?? 0;
  return n == n.roundToDouble() ? '₹${n.round()}' : '₹${n.toStringAsFixed(2)}';
}
