import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// One system permission prompt at a time.
///
/// Android shows one runtime-permission dialog at a time: a second request
/// made while one is on screen fails at once, as "denied". The notification
/// prompt (Android 13+, asked at sign-in and at start) and the location prompt
/// (home, booking screens) were asked together, so one of them failed — no
/// GPS pickup, or push off for good because "asked once" was already saved.
/// Every prompt now goes through [run], in turn.
class PermissionGate {
  PermissionGate._();

  // The last prompt asked (null when none is waiting or open).
  static Future<void>? _tail;
  static int _open = 0;
  static Future<LocationPermission>? _location;

  /// A system prompt is on screen (or about to be).
  static bool get asking => _open > 0;

  /// Runs [ask] once every prompt asked before it has finished.
  static Future<T> run<T>(Future<T> Function() ask) {
    final before = _tail;
    final done = Completer<void>();
    final mine = done.future;
    _tail = mine;
    Future<T> go() async {
      _open++;
      try {
        return await ask();
      } finally {
        _open--;
        if (identical(_tail, mine)) _tail = null;
        done.complete();
      }
    }

    // Nothing before it: asked now.
    return before == null ? go() : before.then((_) => go());
  }

  /// The location prompt. Several screens asking at once (home and a booking
  /// screen opened at start) share one prompt and its answer, instead of the
  /// rider being asked again right after saying no.
  static Future<LocationPermission> requestLocation() =>
      _location ??= run(_requestLocation).whenComplete(() => _location = null);

  /// Geolocator's request; replaceable in tests.
  @visibleForTesting
  static Future<LocationPermission> Function() requestLocationImpl = Geolocator.requestPermission;

  static Future<LocationPermission> _requestLocation() => requestLocationImpl();

  @visibleForTesting
  static void reset() {
    _tail = null;
    _open = 0;
    _location = null;
    requestLocationImpl = Geolocator.requestPermission;
  }
}
