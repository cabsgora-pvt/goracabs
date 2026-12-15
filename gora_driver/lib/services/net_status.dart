import 'package:flutter/foundation.dart';

/// Whether Gora's server can be reached, as the app's own requests find it.
///
/// No extra package and no extra traffic: every API call already says it.
/// Two failed calls in a row (no connection, a timeout) mean "No internet"
/// — one alone is often a blip — and any reply at all means connected again.
/// Home and the trip screen show a small "No internet" banner meanwhile, so
/// a driver knows why no request comes and why a swipe did nothing.
class NetStatus {
  NetStatus._();

  /// Failed calls in a row before the banner shows.
  static const failuresForOffline = 2;

  static int _failures = 0;

  /// True while the server cannot be reached.
  static final ValueNotifier<bool> offline = ValueNotifier(false);

  /// A reply came back (any status): the network is up.
  static void reached() {
    _failures = 0;
    if (offline.value) offline.value = false;
  }

  /// A call failed without a reply (no connection, timeout, reset).
  static void failed() {
    _failures++;
    if (_failures >= failuresForOffline && !offline.value) offline.value = true;
  }

  @visibleForTesting
  static void resetForTest() {
    _failures = 0;
    offline.value = false;
  }
}
