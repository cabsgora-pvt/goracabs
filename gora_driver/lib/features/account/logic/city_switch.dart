import 'package:flutter/foundation.dart';

import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';

/// What POST /auth/driver/zone/switch did.
class CitySwitchResult {
  final String zoneId, zoneName;
  /// An active Captain Pass ended with the move (no refund).
  final bool passEnded;
  /// The server took the driver offline: only pass drivers may drive and the
  /// pass they had was for the old city.
  final bool wentOffline;
  const CitySwitchResult({required this.zoneId, required this.zoneName, this.passEnded = false, this.wentOffline = false});

  /// The line the driver sees after the move.
  String get doneText => passEnded
      ? 'City changed to {city}. Your old plan has ended.'.trf({'city': zoneName})
      : 'City changed to {city}'.trf({'city': zoneName});
}

/// Changes the driver's city (self-serve). Either [result] or [error] is set.
class CitySwitch {
  CitySwitch._();

  /// Each successful move, for home to follow (go offline when the server
  /// did, refresh the profile). Null until the first move.
  static final ValueNotifier<CitySwitchResult?> done = ValueNotifier<CitySwitchResult?>(null);

  /// The server's refusal in the driver's language: the known codes get the
  /// app's own words, anything else the server's text.
  static String errorText(Map<String, dynamic> res) {
    switch ((res['code'] ?? '').toString()) {
      case 'ON_RIDE':
        return 'Finish your current ride before changing city'.tr;
      case 'ZONE_NOT_FOUND':
      case 'BAD_ZONE':
        return 'This city is not available'.tr;
      case 'BUSY':
        return 'Your city just changed. Please try again.'.tr;
    }
    final e = (res['error'] ?? '').toString().trim();
    return e.isEmpty ? 'Could not change your city. Please try again.'.tr : e.tr;
  }

  /// Moves the driver to [toZoneId]. [via] 'popup' when they said Yes to
  /// "You are now in X Zone". [toName] names the city if the reply does not.
  static Future<({CitySwitchResult? result, String? error})> run(String toZoneId,
      {String via = 'manual', String toName = ''}) async {
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.switchZone(toZoneId, via: via);
    } catch (_) {
      return (result: null, error: 'Could not reach the server. Check your connection.'.tr);
    }
    if (res['error'] != null || res['success'] != true) return (result: null, error: errorText(res));
    final name = (res['zoneName'] ?? '').toString();
    final r = CitySwitchResult(
      zoneId: (res['zoneId'] ?? toZoneId).toString(),
      zoneName: name.isNotEmpty ? name : toName,
      passEnded: res['passEnded'] is Map,
      wentOffline: res['wentOffline'] == true,
    );
    done.value = r;
    return (result: r, error: null);
  }
}
