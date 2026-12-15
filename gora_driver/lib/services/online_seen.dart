import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// When this phone last knew the driver to be online (fix 5).
///
/// "Online" used to be restored however long ago it was set: a driver who
/// went home with the app killed was put back online the next morning the
/// moment the app opened, and got requests they never meant to take. Now the
/// app (home's poller, while on screen) and the online service (minimised)
/// stamp the time every minute or so while online, and a reopened app puts
/// the driver back online only when that stamp is at most [maxGap] old.
///
/// Both isolates write it, so it is read after a [SharedPreferences.reload].
class OnlineSeen {
  OnlineSeen._();

  /// SharedPreferences key: milliseconds since the epoch.
  static const key = 'driver_online_seen_at';

  /// Online longer ago than this is not restored by itself.
  static const maxGap = Duration(minutes: 30);

  /// The least time between two stamps from one isolate.
  static const stampEvery = Duration(minutes: 1);

  static DateTime? _lastStamp;

  /// Stamps "online now" ([force]: whatever the last stamp was — going
  /// online). Never throws.
  static Future<void> touch({DateTime? now, bool force = false}) async {
    final t = now ?? DateTime.now();
    if (!force && _lastStamp != null && t.difference(_lastStamp!).abs() < stampEvery) return;
    _lastStamp = t;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(key, t.millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// Forgets the stamp (offline, signed out).
  static Future<void> clear() async {
    _lastStamp = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } catch (_) {}
  }

  /// Whether a stamp [at] (ms) still counts as "online recently" at [now].
  /// No stamp (never online on this build): not recent.
  static bool recentAt(int? at, DateTime now) {
    if (at == null) return false;
    final age = now.difference(DateTime.fromMillisecondsSinceEpoch(at));
    // A stamp from the future (the clock was moved back) is not trusted.
    return age <= maxGap && age >= const Duration(minutes: -5);
  }

  /// Whether the driver was online on this phone within [maxGap].
  static Future<bool> isRecent({DateTime? now}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // The online service writes from its own isolate.
      try { await prefs.reload(); } catch (_) {}
      return recentAt(prefs.getInt(key), now ?? DateTime.now());
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  static void resetForTest() => _lastStamp = null;
}
