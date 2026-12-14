import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Block messages" in a ride's chat: kept on this phone only, per ride.
///
/// While a ride is blocked the chat hides the driver's messages (a banner
/// says so, with Unblock) and the live ride screen no longer counts them
/// on the chat badge. Nothing goes to the server: reporting the chat is the
/// separate "Report" (POST report-issue, kind chat_report).
class ChatBlockStore {
  ChatBlockStore._();

  /// Under this key (one of the rider's own lists, see RiderLocalData).
  static const prefsKey = 'chat_blocked_rides_v1';

  /// The newest rides kept; a ride's chat closes when it ends, so older ones
  /// no longer matter.
  static const maxRides = 30;

  /// The blocked rides as last read or changed (the badge reads it without
  /// waiting).
  static final ValueNotifier<Set<String>> blocked = ValueNotifier<Set<String>>(<String>{});

  static Future<List<String>> _read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefsKey);
      if (raw == null) return [];
      final v = jsonDecode(raw);
      return v is List ? v.map((e) => '$e').where((e) => e.isNotEmpty).toList() : [];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(List<String> ids) async {
    blocked.value = ids.toSet();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, jsonEncode(ids));
    } catch (_) {}
  }

  /// Whether [rideId]'s chat is blocked on this phone.
  static Future<bool> isBlocked(String rideId) async {
    final ids = await _read();
    blocked.value = ids.toSet();
    return ids.contains(rideId);
  }

  static Future<void> block(String rideId) async {
    if (rideId.isEmpty) return;
    final ids = (await _read())..remove(rideId);
    ids.add(rideId);
    await _write(ids.length > maxRides ? ids.sublist(ids.length - maxRides) : ids);
  }

  static Future<void> unblock(String rideId) async {
    final ids = await _read();
    if (!ids.remove(rideId)) {
      blocked.value = ids.toSet();
      return;
    }
    await _write(ids);
  }
}
