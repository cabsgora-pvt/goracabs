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

/// config.legal.privacyUrl / termsUrl when it is a web address, else the
/// default page.
String legalUrlOf(Map? cfg, {required bool terms}) {
  final raw = _text(_part(cfg, 'legal')?[terms ? 'termsUrl' : 'privacyUrl']);
  final u = raw == null ? null : Uri.tryParse(raw);
  if (u != null && (u.scheme == 'https' || u.scheme == 'http') && u.host.isNotEmpty) return raw!;
  return terms ? kDefaultTermsUrl : kDefaultPrivacyUrl;
}

/// Refer & Earn is shown only when the admin switched it on
/// (config.referral.enabled == true). Off by default: nothing is paid then.
bool referralEnabledOf(Map? cfg) => _part(cfg, 'referral')?['enabled'] == true;

/// "₹100", "₹12.50": an amount as the app shows money.
String rupees(num? v) {
  final n = v ?? 0;
  return n == n.roundToDouble() ? '₹${n.round()}' : '₹${n.toStringAsFixed(2)}';
}
