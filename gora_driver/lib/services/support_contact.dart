import 'package:flutter/foundation.dart';
import 'driver_api_service.dart';

/// How a driver reaches Gora: GET /app-config?app=driver → `config.support`
/// {phone, email, whatsapp, address} (the admin's App Config → Support).
///
/// Any field may be empty; a screen shows only what is set. The emergency
/// screen's "Call Safety Team" uses [phone] and dials 112 without one.
class SupportContact {
  final String phone, email, whatsapp, address;
  const SupportContact({this.phone = '', this.email = '', this.whatsapp = '', this.address = ''});

  /// Nothing the driver could call, write to or message.
  bool get isEmpty => phone.isEmpty && email.isEmpty && whatsapp.isEmpty;

  /// From the app-config `config` map; empty fields when it has no support.
  factory SupportContact.fromConfig(Object? config) {
    final s = config is Map ? config['support'] : null;
    if (s is! Map) return const SupportContact();
    String f(String k) => (s[k] ?? '').toString().trim();
    return SupportContact(phone: f('phone'), email: f('email'), whatsapp: f('whatsapp'), address: f('address'));
  }

  static SupportContact? _last;

  /// What this app run last read from the server (null before any answer).
  static SupportContact? get last => _last;

  /// Asks the server every time (the admin may have changed the number), and
  /// falls back to the last answer of this app run when it cannot be reached.
  /// Never throws.
  static Future<SupportContact> load() async {
    try {
      final res = await DriverApiService.getAppConfig();
      final cfg = res['config'];
      if (res['error'] == null && cfg is Map) return _last = SupportContact.fromConfig(cfg);
    } catch (_) {}
    return _last ?? const SupportContact();
  }

  @visibleForTesting
  static void resetForTest() => _last = null;
}
