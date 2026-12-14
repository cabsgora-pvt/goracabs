import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Block messages" in a ride's chat (C3): local to this phone and to one
/// ride. While blocked, the rider's messages are hidden in the chat and do
/// not beep or count on the chat button. Nothing is sent to the server — a
/// report is separate (DriverApiService.reportChat).
///
/// Kept as one map {rideId: blockedAt} so old rides can be dropped: a block
/// older than [keepFor] is forgotten. Cleared at sign-out (Session.sessionKeys).
class ChatBlock {
  ChatBlock._();

  static const prefsKey = 'chat_blocked_rides';
  static const keepFor = Duration(days: 14);

  /// Bumped on every change, so an open screen can follow.
  static final changes = ValueNotifier<int>(0);

  static Future<Map<String, String>> _read(SharedPreferences prefs) async {
    try {
      final raw = prefs.getString(prefsKey);
      if (raw == null || raw.isEmpty) return {};
      final m = jsonDecode(raw);
      if (m is! Map) return {};
      return {for (final e in m.entries) e.key.toString(): e.value.toString()};
    } catch (_) {
      return {};
    }
  }

  static Future<bool> isBlocked(String rideId) async {
    if (rideId.isEmpty) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      return (await _read(prefs)).containsKey(rideId);
    } catch (_) {
      return false;
    }
  }

  static Future<void> set(String rideId, bool blocked) async {
    if (rideId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final m = await _read(prefs);
      final cutoff = DateTime.now().subtract(keepFor);
      m.removeWhere((_, at) => (DateTime.tryParse(at) ?? DateTime(2000)).isBefore(cutoff));
      if (blocked) {
        m[rideId] = DateTime.now().toIso8601String();
      } else {
        m.remove(rideId);
      }
      await prefs.setString(prefsKey, jsonEncode(m));
    } catch (_) {}
    changes.value++;
  }

  /// The messages to show: all of them, or — blocked — only the driver's own.
  static List<Map<String, dynamic>> visible(List<Map<String, dynamic>> messages, {required bool blocked}) =>
      blocked ? messages.where((m) => m['sender'] == 'driver').toList() : messages;
}
