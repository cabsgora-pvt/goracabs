import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A trip that ended while the app was closed (the driver finished it; the
/// rider never saw the ride screen close) used to leave no trace: no rating
/// screen, no payment note. On the next start home asks for the rating once,
/// with what the server did about the payment.
///
/// A ride qualifies when it is the rider's newest ride, completed less than
/// [window] ago, has a driver and no rating from the rider yet, and has not
/// had a rating screen on this phone before (the ride screen's own rating
/// screen counts: [mark] is called whenever one opens).
class RatingPrompts {
  RatingPrompts._();

  static const _key = 'rating_prompted_v1';
  static const window = Duration(hours: 24);
  static const _max = 30;

  /// The ride to ask about, or null. [rides] is the history, newest first.
  static Map<String, dynamic>? candidate(List rides, {DateTime? now}) {
    if (rides.isEmpty || rides.first is! Map) return null;
    final r = Map<String, dynamic>.from(rides.first as Map);
    if ('${r['status'] ?? ''}' != 'completed') return null;
    if (r['driverRating'] != null) return null;
    if ('${r['driverId'] ?? ''}'.isEmpty && r['driver'] == null) return null;
    if (idOf(r).isEmpty) return null;
    final at = DateTime.tryParse('${r['completedAt'] ?? ''}');
    if (at == null) return null;
    final age = (now ?? DateTime.now()).toUtc().difference(at.toUtc());
    if (age.isNegative || age > window) return null;
    return r;
  }

  static String idOf(Map r) => '${r['_id'] ?? r['id'] ?? ''}';

  static Future<List<String>> _load(SharedPreferences p) async {
    try {
      final v = jsonDecode(p.getString(_key) ?? '[]');
      return v is List ? [for (final e in v) '$e'] : <String>[];
    } catch (_) {
      return <String>[];
    }
  }

  /// A rating screen opened for [rideId]: never ask about it again.
  static Future<void> mark(String rideId) async {
    if (rideId.isEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      final list = (await _load(p))..remove(rideId)..add(rideId);
      final keep = list.length > _max ? list.sublist(list.length - _max) : list;
      await p.setString(_key, jsonEncode(keep));
    } catch (_) {}
  }

  static Future<bool> asked(String rideId) async {
    try {
      final p = await SharedPreferences.getInstance();
      return (await _load(p)).contains(rideId);
    } catch (_) {
      // Cannot tell: do not risk asking twice.
      return true;
    }
  }
}
