import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

/// This phone's id, sent as the `x-device-id` header on every API call
/// (contract C11). The server keeps a few per rider and refuses a referral or a
/// "once per rider" coupon that another account on the same phone has already
/// used (409 DEVICE_ALREADY_USED, shown like any other error).
///
/// Android: `Settings.Secure.ANDROID_ID`; iOS: `identifierForVendor`. Both come
/// from a tiny method channel in MainActivity.kt / AppDelegate.swift (no extra
/// package). Read once and kept for the session. An empty string when the
/// platform has none (or no handler: web, desktop, an older native build) —
/// the header is still sent, empty, and the server does not block on it.
class DeviceId {
  DeviceId._();

  /// The channel MainActivity.kt and AppDelegate.swift answer on.
  static const MethodChannel channel = MethodChannel('gora/device');

  static String? _cached;
  static Future<String>? _loading;

  /// The id (cached after the first read); never throws.
  static Future<String> get() {
    final c = _cached;
    if (c != null) return Future.value(c);
    return _loading ??= _load();
  }

  static Future<String> _load() async {
    String id;
    try {
      id = ((await channel.invokeMethod<String>('deviceId')) ?? '').trim();
    } catch (_) {
      id = '';
    }
    // Header values must be plain visible ASCII; anything else is dropped.
    if (!RegExp(r'^[\x21-\x7E]{1,128}$').hasMatch(id)) id = '';
    _cached = id;
    _loading = null;
    return id;
  }

  /// Tests: [value] as the id (null forgets it, so the channel is asked again).
  @visibleForTesting
  static void debugSet(String? value) {
    _cached = value;
    _loading = null;
  }
}
