import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_version.dart';
import 'active_ride.dart';
import 'app_links.dart';
import 'driver_api_service.dart';
import 'offline_retry.dart';
import 'online_seen.dart';
import 'ride_alert_service.dart';
import 'settling.dart';

/// Compares dotted versions ("1.4.0" vs "1.10"): negative when [a] is older.
/// Missing parts count as 0; anything that is not a number counts as 0.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v.trim().split('.').map((p) => int.tryParse(p.trim()) ?? 0).toList();
  final x = parts(a), y = parts(b);
  final n = x.length > y.length ? x.length : y.length;
  for (var i = 0; i < n; i++) {
    final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
    if (p != q) return p < q ? -1 : 1;
  }
  return 0;
}

enum UpdateLevel { none, optional, required }

/// an3-1223 item 1: the banner while a required update waits for the ride
/// (or its settlement) to finish. English; shown through `.tr`.
const rideUpdateText = 'Update required — finish this ride, then update.';

/// What the server's force-update settings mean for this build.
class UpdateNotice {
  final UpdateLevel level;
  final String latestVersion;
  final String message;
  final String storeUrl;
  const UpdateNotice(this.level, {this.latestVersion = '', this.message = '', this.storeUrl = defaultStoreUrl});

  @override
  bool operator ==(Object other) =>
      other is UpdateNotice && other.level == level && other.latestVersion == latestVersion &&
      other.message == message && other.storeUrl == storeUrl;
  @override
  int get hashCode => Object.hash(level, latestVersion, message, storeUrl);
}

/// This platform's version settings {latestVersion, minVersion, forceUpdate,
/// message, storeUrl} (C1: `config.versions[platform]`, else the old
/// `config.version`) against [current]: below minVersion — or forceUpdate
/// with a newer latestVersion — must update (blocking); a newer latestVersion
/// otherwise is offered (dismissible); else nothing. The store link follows
/// [storeUrlFor]: empty (no store button) only on iOS without a link.
UpdateNotice updateNoticeFor(String current, dynamic version, {String platform = 'android'}) {
  if (version is! Map) return const UpdateNotice(UpdateLevel.none);
  final latest = (version['latestVersion'] ?? '').toString().trim();
  final min = (version['minVersion'] ?? '').toString().trim();
  final message = (version['message'] ?? '').toString().trim();
  final url = storeUrlFor(platform, version['storeUrl']);
  final newer = latest.isNotEmpty && compareVersions(current, latest) < 0;
  final belowMin = min.isNotEmpty && compareVersions(current, min) < 0;
  if (belowMin || (version['forceUpdate'] == true && newer)) {
    return UpdateNotice(UpdateLevel.required, latestVersion: latest, message: message, storeUrl: url);
  }
  if (newer) return UpdateNotice(UpdateLevel.optional, latestVersion: latest, message: message, storeUrl: url);
  return const UpdateNotice(UpdateLevel.none);
}

/// Checks the server's update settings at start and on resume (at most every
/// [checkEvery]); [notice] drives the UpdateGate over every screen.
///
/// an3-1223 item 1 — a required update and a captain who is online. The
/// wall used to go up over whatever was on screen and nothing else changed:
/// the captain stayed online, so requests kept ringing that could not be
/// answered, and a captain on a trip could neither end the ride nor collect
/// the cash. Now:
///  * no ride and no settlement on — the captain is taken offline (the
///    server told, the online service stopped) and the wall ([wall]) is up;
///  * a ride screen open, a ride being settled ([Settling]), or a ride in
///    progress on the server — no wall: a banner says to finish the ride
///    and then update, and the wall comes up once they are over.
class AppUpdate {
  static final notice = ValueNotifier<UpdateNotice>(const UpdateNotice(UpdateLevel.none))
    ..addListener(_noticeChanged);
  static DateTime? _lastCheck;
  static String? _dismissed;
  static const checkEvery = Duration(minutes: 30);

  /// With a required update: whether the wall covers the app. False while a
  /// ride or its settlement is on (the gate then shows [rideUpdateText]).
  static final wall = ValueNotifier<bool>(false);

  /// Bumped each time a required update took the captain offline — the home
  /// screen (HomeBloc) listens, so it says offline too.
  static final wentOffline = ValueNotifier<int>(0);

  /// Whether a ride screen is open (RideShell.openNotifier, see [wireRides]).
  static ValueListenable<bool> _rideScreens = ValueNotifier<bool>(false);

  /// How often the server is asked again while a ride it reports (with no
  /// ride screen open here) holds the wall back.
  static const rideRecheckEvery = Duration(minutes: 1);

  /// Takes the captain offline for the wall — unless a ride is in progress,
  /// which it returns true for (the wall then waits). Replaced in tests.
  @visibleForTesting
  static Future<bool> Function() takeOffline = _takeOffline;

  static Timer? _recheck;
  static int _gen = 0;
  static bool? _serverRide;
  /// Offline has been done for the wall that is up now.
  static bool _offlineDone = false;

  /// Main: the ride screens' notifier. A screen opening lowers the wall; the
  /// last one closing (or a settlement ending) brings it up.
  static void wireRides(ValueListenable<bool> rideScreens) {
    _rideScreens.removeListener(_rideStateChanged);
    _rideScreens = rideScreens;
    rideScreens.addListener(_rideStateChanged);
    Settling.count.removeListener(_rideStateChanged);
    Settling.count.addListener(_rideStateChanged);
  }

  static bool get _rideHere => _rideScreens.value || Settling.active;

  static void _noticeChanged() => unawaited(_evaluate());
  static void _rideStateChanged() => unawaited(_evaluate());

  /// Decides between the wall and the ride banner for the notice now.
  static Future<void> _evaluate() async {
    final gen = ++_gen;
    if (notice.value.level != UpdateLevel.required) {
      _stopRecheck();
      _serverRide = null;
      _offlineDone = false;
      wall.value = false;
      return;
    }
    if (_rideHere) {
      // Listeners bring the wall back once the ride / settlement is over.
      _stopRecheck();
      _offlineDone = false;
      wall.value = false;
      return;
    }
    if (wall.value && _offlineDone) return;
    // Nothing on here: the wall at once — unless the server last said a
    // ride is on — and offline behind it.
    if (_serverRide != true) wall.value = true;
    bool rideOn;
    try {
      rideOn = await takeOffline();
    } catch (_) {
      rideOn = false;
    }
    if (gen != _gen || notice.value.level != UpdateLevel.required || _rideHere) return;
    _serverRide = rideOn;
    if (rideOn) {
      wall.value = false;
      _offlineDone = false;
      _armRecheck();
    } else {
      _offlineDone = true;
      wall.value = true;
      _stopRecheck();
    }
  }

  static void _armRecheck() {
    _recheck?.cancel();
    _recheck = Timer(rideRecheckEvery, () => unawaited(_evaluate()));
  }

  static void _stopRecheck() {
    _recheck?.cancel();
    _recheck = null;
  }

  /// [takeOffline] in the app: a ride in progress on the server (or its
  /// 409 ACTIVE_RIDE refusal) keeps the captain online; otherwise the server
  /// is told offline (retried in the background when it cannot be reached,
  /// [OfflineRetry]) and the phone goes offline: no "online" to restore, no
  /// online service.
  static Future<bool> _takeOffline() async {
    String? token;
    try {
      token = await DriverApiService.getToken();
    } catch (_) {}
    if (token != null && token.isNotEmpty) {
      if (await rideInProgressNow() == true) return true;
      Map<String, dynamic>? res;
      try {
        res = await DriverApiService.setOnline(false);
      } catch (_) {}
      if (isActiveRideRefusal(res)) return true;
      OfflineRetry.note(res);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('driver_online', false);
    } catch (_) {}
    try {
      await OnlineSeen.clear();
    } catch (_) {}
    try {
      await RideAlertService.stop();
    } catch (_) {}
    wentOffline.value++;
    return false;
  }

  static Future<void> check({bool force = false}) async {
    final now = DateTime.now();
    // A required update waiting for a ride the server reported: asked again
    // on every resume too.
    if (notice.value.level == UpdateLevel.required && !wall.value) unawaited(_evaluate());
    if (!force && _lastCheck != null && now.difference(_lastCheck!) < checkEvery) return;
    _lastCheck = now;
    try {
      final res = await DriverApiService.getAppConfig();
      final cfg = res['config'];
      if (res['error'] != null || cfg is! Map) return; // offline: keep what we had
      // The same reply carries the legal links and versions (C1, C6).
      AppLinks.remember(res);
      final platform = platformName();
      apply(updateNoticeFor(appVersion, versionSettingsFor(cfg, platform), platform: platform));
    } catch (_) {}
  }

  /// Shows [n] — unless it is the optional update the driver already closed.
  static void apply(UpdateNotice n) {
    if (n.level == UpdateLevel.optional && _dismissed == n.latestVersion) {
      notice.value = const UpdateNotice(UpdateLevel.none);
      return;
    }
    notice.value = n;
  }

  /// Closes the optional banner (for this version). A required update cannot
  /// be dismissed.
  static void dismiss() {
    final n = notice.value;
    if (n.level != UpdateLevel.optional) return;
    _dismissed = n.latestVersion;
    notice.value = const UpdateNotice(UpdateLevel.none);
  }

  @visibleForTesting
  static void resetForTest() {
    _lastCheck = null;
    _dismissed = null;
    takeOffline = _takeOffline;
    notice.value = const UpdateNotice(UpdateLevel.none);
    _stopRecheck();
    _serverRide = null;
    _offlineDone = false;
    wall.value = false;
    _rideScreens.removeListener(_rideStateChanged);
    _rideScreens = ValueNotifier<bool>(false);
  }
}
