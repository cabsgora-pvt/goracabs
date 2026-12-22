import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';

import 'api_service.dart';
import 'permission_gate.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The rider's LIVE LOCATION in the ride chat: so a driver who went to the
// wrong place can find them. Started from the chat (the 📍 in the input), it
// runs app-wide — leaving the chat does not stop it — and sends a fresh fix
// every [every] while the app is open (never a stale one: in the background
// it waits, and the driver's bubble shows when the last fix came).
//
// It ends when the rider stops it, after 30 min, or when the server says it
// is over (the ride started, was cancelled, or a new share replaced it). It
// is a chat message only: the booked pickup point and the fare stay as they
// are.
// ─────────────────────────────────────────────────────────────────────────────

/// One position of the phone.
class LiveFix {
  final double lat, lng;
  final double? accuracy;
  const LiveFix(this.lat, this.lng, {this.accuracy});
}

/// A share that is running.
@immutable
class LiveShare {
  final String rideId;
  final String id;
  /// When it stops by itself (on this phone's clock).
  final DateTime until;
  /// When the last fix reached the server (the server's time, as the
  /// driver's bubble shows it; this phone's if the server did not say).
  final DateTime lastSent;
  const LiveShare({required this.rideId, required this.id, required this.until, required this.lastSent});
  LiveShare sentAt(DateTime t) => LiveShare(rideId: rideId, id: id, until: until, lastSent: t);
}

class LiveLocationShare {
  LiveLocationShare._();

  /// The running share, or null. The chat shows its bar from this.
  static final ValueNotifier<LiveShare?> current = ValueNotifier(null);

  /// How often a fresh fix goes to the server.
  static Duration every = const Duration(seconds: 10);

  /// The phone's position: [first] asks for permission (the rider just tapped
  /// Share); later ones only read it. Null: no fix. Tests replace it.
  static Future<LiveFix?> Function({required bool first}) locate = _deviceLocate;

  /// The clock. Tests replace it.
  static DateTime Function() now = DateTime.now;

  /// Server answers that mean the share is over.
  static const _over = {'LOCATION_ENDED', 'LOCATION_CLOSED', 'CHAT_CLOSED', 'RIDER_ONLY', 'NOT_PARTICIPANT'};

  static Timer? _timer;
  static bool _busy = false;
  static _Resume? _resume;

  /// Is the rider sharing in [rideId] now?
  static bool sharingIn(String rideId) => current.value?.rideId == rideId;

  /// Starts sharing in [rideId] (a share already running there is replaced).
  /// The server's answer: {success, messages, share} or {error, code, …};
  /// {noFix: true} when the phone has no position.
  static Future<Map<String, dynamic>> start(String rideId) async {
    final fix = await locate(first: true);
    if (fix == null) return {'noFix': true, 'error': 'Location not available'};
    final res = await ApiService.shareRideLocation(rideId, fix.lat, fix.lng, accuracy: fix.accuracy);
    final share = res['share'];
    if (res['error'] != null || share is! Map || share['id'] == null) return res;
    // 30 min on the server's clock, counted here on the phone's.
    var length = const Duration(minutes: 30);
    final until = DateTime.tryParse('${share['liveUntil']}');
    final msgs = res['messages'];
    if (until != null && msgs is List && msgs.isNotEmpty && msgs.last is Map) {
      final at = DateTime.tryParse('${(msgs.last as Map)['createdAt']}');
      if (at != null && until.isAfter(at)) length = until.difference(at);
    }
    final t = now();
    final last = msgs is List && msgs.isNotEmpty && msgs.last is Map ? (msgs.last as Map)['locAt'] : null;
    _end();
    current.value = LiveShare(rideId: rideId, id: '${share['id']}', until: t.add(length), lastSent: _at(last) ?? t);
    _timer = Timer.periodic(every, (_) => tick());
    _resume = _Resume();
    WidgetsBinding.instance.addObserver(_resume!);
    return res;
  }

  /// Stops sharing (here and on the server). The server's answer.
  static Future<Map<String, dynamic>> stop() async {
    final s = current.value;
    _end();
    if (s == null) return {'success': true};
    return ApiService.stopRideLocation(s.rideId);
  }

  /// Sends one fresh fix now, if it is time and the app is open.
  @visibleForTesting
  static Future<void> tick() async {
    final s = current.value;
    if (s == null || _busy) return;
    if (!now().isBefore(s.until)) return _end();
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return; // no stale fixes
    _busy = true;
    try {
      final fix = await locate(first: false);
      if (fix == null || current.value?.id != s.id) return;
      final res = await ApiService.updateRideLocation(s.rideId, s.id, fix.lat, fix.lng, accuracy: fix.accuracy);
      if (current.value?.id != s.id) return;
      final status = res['httpStatus'];
      if (_over.contains(res['code']) || status == 401 || status == 403 || status == 404) return _end();
      if (res['error'] == null) current.value = s.sentAt(_at(res['locAt']) ?? now());
    } catch (_) {
      // No answer: the next tick tries again.
    } finally {
      _busy = false;
    }
  }

  static DateTime? _at(Object? v) => v == null ? null : DateTime.tryParse('$v');

  /// Stops sharing on this phone only, without telling the server (signing
  /// out: see SignOutCleanup).
  static void stopLocally() => _end();

  /// Stops here only (the server has ended it, or is told separately).
  static void _end() {
    _timer?.cancel();
    _timer = null;
    if (_resume != null) WidgetsBinding.instance.removeObserver(_resume!);
    _resume = null;
    current.value = null;
  }

  @visibleForTesting
  static void resetForTest() {
    _end();
    _busy = false;
    every = const Duration(seconds: 10);
    locate = _deviceLocate;
    now = DateTime.now;
  }

  static Future<LiveFix?> _deviceLocate({required bool first}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (first) await Geolocator.openLocationSettings();
        return null;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied && first) p = await PermissionGate.requestLocation();
      if (p == LocationPermission.deniedForever && first) {
        await Geolocator.openAppSettings();
        return null;
      }
      if (p != LocationPermission.always && p != LocationPermission.whileInUse) return null;
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 8),
      );
      return LiveFix(pos.latitude, pos.longitude, accuracy: pos.accuracy);
    } catch (_) {
      return null;
    }
  }
}

/// Back in the app: a fresh fix at once, so the driver's "Updated" is now.
class _Resume with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(LiveLocationShare.tick());
  }
}
