import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'active_ride.dart' show isActiveRideRefusal;
import 'driver_api_service.dart';
import 'net_status.dart';

/// an3-1223 item 11c: an "offline" the server never heard.
///
/// Going offline is done on the phone at once, whatever the server answers
/// (the screen says offline, the online service stops). When the call itself
/// failed — no connection, a timeout, a 5xx — the server still had the
/// captain online until its stale-location sweep (about 15 minutes), and
/// dispatch kept offering rides nobody would see. The call is now told again
/// in the background — after a short backoff ([backoff]), as soon as a reply
/// comes back from the server again ([NetStatus]), and when the app comes
/// back to the front ([retryNow], from Session.onResumed) — until the server
/// confirms. Nothing waits for it. Going online again or signing out stops
/// it ([stop]); each try first checks that the captain is still offline here
/// and still signed in.
class OfflineRetry {
  OfflineRetry._();

  /// The wait before each try; the last one repeats.
  static const backoff = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
  ];

  static bool _pending = false;
  static int _attempt = 0;
  static Timer? _timer;
  static Future<void>? _inFlight;
  static bool _listening = false;

  /// Whether an "offline" is still to be told to the server.
  static bool get pending => _pending;

  /// Whether [res] — a reply to setOnline(false) — settles it: the server
  /// has the captain offline, or will not take it any further (a refusal:
  /// 409 ACTIVE_RIDE for a ride in progress, a 401 / 403 session that is
  /// over …). Only a failure is told again: a 5xx, 408 / 429, or a reply
  /// nothing could be read from.
  static bool settles(Map<String, dynamic> res) {
    if (res['error'] == null) return true;
    if (isActiveRideRefusal(res)) return true;
    final status = res['_status'];
    if (status is! int) return true; // a 2xx the server answered
    if (status == 408 || status == 429 || status >= 500) return false;
    return true;
  }

  /// After a setOnline(false): [res] is its reply, or null when none came
  /// (it threw). Starts the background retry when the server did not get it;
  /// stops one that was waiting when it did.
  static void note(Map<String, dynamic>? res) {
    if (res != null && settles(res)) {
      _clear();
    } else {
      schedule();
    }
  }

  /// Tells the server "offline" again later (see the class doc).
  static void schedule() {
    if (!_pending) _attempt = 0;
    _pending = true;
    _listen();
    _arm();
  }

  /// A try now, if one is waiting — the app came back to the front, or the
  /// server is reachable again. Never throws.
  static Future<void> retryNow() async {
    if (!_pending) return;
    final running = _inFlight;
    if (running != null) return running;
    final f = _try();
    _inFlight = f;
    try {
      await f;
    } finally {
      if (identical(_inFlight, f)) _inFlight = null;
    }
  }

  /// No more tries (going online again, signing out). Completes once a try
  /// already on its way has answered, so a GO sent after it cannot be
  /// overtaken by a late "offline".
  static Future<void> stop() {
    _clear();
    return _inFlight ?? Future<void>.value();
  }

  static void _clear() {
    _pending = false;
    _attempt = 0;
    _timer?.cancel();
    _timer = null;
  }

  static void _arm() {
    _timer?.cancel();
    final wait = backoff[_attempt < backoff.length ? _attempt : backoff.length - 1];
    _timer = Timer(wait, () => unawaited(retryNow()));
  }

  static void _listen() {
    if (_listening) return;
    _listening = true;
    NetStatus.offline.addListener(_netChanged);
  }

  static void _netChanged() {
    if (!NetStatus.offline.value) unawaited(retryNow());
  }

  /// Still offline on this phone, and still signed in: only then is the
  /// server told.
  static Future<bool> _stillOffline() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('driver_online') == true) return false;
      final token = await DriverApiService.getToken();
      return token != null && token.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _try() async {
    _timer?.cancel();
    if (!await _stillOffline()) {
      _clear();
      return;
    }
    if (!_pending) return;
    Map<String, dynamic>? res;
    try {
      res = await DriverApiService.setOnline(false);
    } catch (_) {}
    if (!_pending) return; // stopped meanwhile (online again)
    if (res != null && settles(res)) {
      _clear();
      return;
    }
    _attempt++;
    _arm();
  }

  @visibleForTesting
  static void resetForTest() {
    _clear();
    _inFlight = null;
    if (_listening) NetStatus.offline.removeListener(_netChanged);
    _listening = false;
  }
}
