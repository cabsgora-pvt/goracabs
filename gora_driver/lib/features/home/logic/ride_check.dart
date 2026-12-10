import 'dart:async';
import 'dart:io' show Platform;
import 'package:geolocator/geolocator.dart';
import '../../../l10n/l10n.dart';
import '../../../services/device_channel.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/ride_alert_service.dart';
import 'zone_map.dart';

// ─────────────────────────────────────────────────────────────────────────────
// "Check if I can get rides": the step-by-step check behind the Rides tab's
// button (and the small chip on home). Each step is worked out here from real
// state — a live round trip to the server, the phone's location settings, the
// online switch, the profile, the wallet against the admin's block limit and
// the zone map — so the screen only animates the answers.
// ─────────────────────────────────────────────────────────────────────────────

enum CheckState { pending, running, pass, warn, fail }

/// What a failed (or warning) step offers to do about it.
enum CheckFix {
  retry,
  locationSettings,
  allowLocation,
  appSettings,
  goOnline,
  documents,
  face,
  support,
  topUp,
  myZone,
  showMap,
  notificationSettings,
  fullScreenSettings,
  batterySettings,
  backgroundLocation,
}

/// The button text for [fix].
String checkFixLabel(CheckFix fix) => switch (fix) {
      CheckFix.retry => 'Try again'.tr,
      CheckFix.locationSettings => 'Turn on location'.tr,
      CheckFix.allowLocation => 'Allow location'.tr,
      CheckFix.appSettings => 'Open settings'.tr,
      CheckFix.goOnline => 'Go online'.tr,
      CheckFix.documents => 'View documents'.tr,
      CheckFix.face => 'Verify face'.tr,
      CheckFix.support => 'Contact support'.tr,
      CheckFix.topUp => 'Top up'.tr,
      CheckFix.myZone => 'My zone'.tr,
      CheckFix.showMap => 'Show map'.tr,
      CheckFix.notificationSettings => 'Turn on notifications'.tr,
      CheckFix.fullScreenSettings => 'Turn on full-screen alerts'.tr,
      CheckFix.batterySettings => 'Remove battery limit'.tr,
      CheckFix.backgroundLocation => 'Allow all the time'.tr,
    };

class CheckResult {
  final CheckState state;
  final String detail;
  final CheckFix? fix;
  const CheckResult(this.state, this.detail, [this.fix]);
  bool get ok => state == CheckState.pass || state == CheckState.warn;
}

/// The steps, in the order they run.
const rideCheckSteps = ['internet', 'location', 'online', 'documents', 'face', 'wallet', 'zone'];

/// The steps with the phone's alert settings — where they can be read (an
/// Android phone): a request that arrives but cannot ring, or is paused by the
/// battery saver, is as missed as one that never came.
const rideCheckStepsWithAlerts = [
  'internet', 'location', 'background', 'notifications', 'fullscreen', 'battery',
  'online', 'documents', 'face', 'wallet', 'zone',
];

/// The steps the check runs for [env].
List<String> rideCheckStepsFor(RideCheckEnv env) =>
    env.alertSettings == null ? rideCheckSteps : rideCheckStepsWithAlerts;

String checkStepTitle(String id) => switch (id) {
      'internet' => 'Internet'.tr,
      'location' => 'Location on'.tr,
      'background' => 'Location all the time'.tr,
      'notifications' => 'Notifications'.tr,
      'fullscreen' => 'Full-screen alerts'.tr,
      'battery' => 'Battery optimisation'.tr,
      'online' => 'Online status'.tr,
      'documents' => 'Documents verified'.tr,
      'face' => 'Face verified'.tr,
      'wallet' => 'Wallet balance OK'.tr,
      'zone' => 'Inside your zone'.tr,
      _ => id,
    };

// ── Internet ────────────────────────────────────────────────────────────────

/// Slower than this round trip to the server, ride requests come late.
const slowInternetMs = 3000;

class HealthResult {
  /// The server answered (and its database is up).
  final bool ok;
  final int ms;
  const HealthResult(this.ok, this.ms);
}

/// A real round trip to GET /api/health, timed.
Future<HealthResult> probeHealth({Duration timeout = const Duration(seconds: 8)}) async {
  final sw = Stopwatch()..start();
  try {
    final res = await DriverApiService.get('/health').timeout(timeout);
    sw.stop();
    return HealthResult(res['error'] == null && res['ok'] == true, sw.elapsedMilliseconds);
  } catch (_) {
    sw.stop();
    return HealthResult(false, sw.elapsedMilliseconds);
  }
}

String _secs(int ms) => (ms / 1000).toStringAsFixed(1);

CheckResult internetCheck(HealthResult r) {
  if (!r.ok) return CheckResult(CheckState.fail, 'No internet — Gora could not be reached'.tr, CheckFix.retry);
  if (r.ms >= slowInternetMs) {
    return CheckResult(CheckState.fail,
        'Internet is slow ({s} s) — ride requests may come late'.trf({'s': _secs(r.ms)}), CheckFix.retry);
  }
  return CheckResult(CheckState.pass, 'Connected · {ms} ms'.trf({'ms': r.ms}));
}

// ── Location ────────────────────────────────────────────────────────────────

class LocationState {
  final bool serviceOn;
  final LocationPermission permission;
  const LocationState(this.serviceOn, this.permission);
}

/// The phone's location switch and Gora Captain's permission (asks nothing).
Future<LocationState> probeLocation() async {
  var on = false;
  var perm = LocationPermission.denied;
  try { on = await Geolocator.isLocationServiceEnabled(); } catch (_) {}
  try { perm = await Geolocator.checkPermission(); } catch (_) {}
  return LocationState(on, perm);
}

/// [backgroundSeparately]: the "all the time" grant has its own step (see
/// [backgroundLocationCheck]), so "while in use" passes here.
CheckResult locationCheck(LocationState s, {bool backgroundSeparately = false}) {
  if (s.permission == LocationPermission.deniedForever) {
    return CheckResult(CheckState.fail, 'Location is blocked for Gora Captain — allow it in Settings'.tr, CheckFix.appSettings);
  }
  if (s.permission == LocationPermission.denied || s.permission == LocationPermission.unableToDetermine) {
    return CheckResult(CheckState.fail, 'Location permission not given'.tr, CheckFix.allowLocation);
  }
  if (!s.serviceOn) return CheckResult(CheckState.fail, 'Phone location (GPS) is off'.tr, CheckFix.locationSettings);
  if (s.permission == LocationPermission.whileInUse && backgroundSeparately) {
    return CheckResult(CheckState.pass, 'GPS on · location allowed'.tr);
  }
  if (s.permission == LocationPermission.whileInUse) {
    return CheckResult(CheckState.warn,
        'Allowed only while the app is open — choose "Allow all the time" so rides come when it is minimised'.tr,
        CheckFix.appSettings);
  }
  return CheckResult(CheckState.pass, 'GPS on · allowed all the time'.tr);
}

// ── Ride alerts: the phone's own settings ───────────────────────────────────

/// The phone settings a ride alert needs besides location (asks nothing).
class AlertSettings {
  /// The app's notifications are allowed (Android 13+ permission, and the
  /// app's switch in Settings on every version).
  final bool notifications;
  /// Android 14+: the alert may take over the screen of a locked phone.
  final bool fullScreen;
  /// Left out of battery optimisation, so Doze does not pause the alerts.
  final bool batteryUnrestricted;
  const AlertSettings({this.notifications = true, this.fullScreen = true, this.batteryUnrestricted = true});
}

/// Whether the alert checks apply here (an Android phone). A test sets it.
bool Function() rideCheckAlertsApply = () => Platform.isAndroid;

/// Reads the phone's alert settings.
Future<AlertSettings> probeAlertSettings() async {
  Future<bool> safe(Future<bool> Function() f) async {
    try {
      return await f();
    } catch (_) {
      return true; // cannot tell: not reported as a problem
    }
  }
  final r = await Future.wait([
    safe(RideAlertService.notificationsEnabled),
    safe(DeviceChannel.canUseFullScreenAlerts),
    safe(BatteryOptimisation.isUnrestricted),
  ]);
  return AlertSettings(notifications: r[0], fullScreen: r[1], batteryUnrestricted: r[2]);
}

CheckResult backgroundLocationCheck(LocationPermission p) {
  if (p == LocationPermission.always) return CheckResult(CheckState.pass, 'Allowed all the time'.tr);
  return CheckResult(CheckState.warn,
      'Not allowed all the time — your position stops when the app is minimised'.tr, CheckFix.backgroundLocation);
}

CheckResult notificationsCheck(bool on) => on
    ? CheckResult(CheckState.pass, 'On — ride requests can ring'.tr)
    : CheckResult(CheckState.fail, 'Notifications are off — ride requests cannot ring'.tr, CheckFix.notificationSettings);

CheckResult fullScreenCheck(bool on) => on
    ? CheckResult(CheckState.pass, 'Requests show on a locked phone'.tr)
    : CheckResult(CheckState.warn,
        'Off — on a locked phone a request shows only as a small banner'.tr, CheckFix.fullScreenSettings);

CheckResult batteryCheck(bool unrestricted) => unrestricted
    ? CheckResult(CheckState.pass, 'Not limited — alerts keep coming with the screen off'.tr)
    : CheckResult(CheckState.warn,
        'Battery saver may pause ride alerts while the screen is off'.tr, CheckFix.batterySettings);

// ── Online ──────────────────────────────────────────────────────────────────

/// [feedBlockKind] is the request feed's last "why empty" (feed_status.dart).
CheckResult onlineCheck({required bool online, String? feedBlockKind}) {
  if (!online) return CheckResult(CheckState.fail, "You're offline — go online to get ride requests".tr, CheckFix.goOnline);
  if (feedBlockKind == 'offline') {
    return CheckResult(CheckState.fail, 'Gora has you offline — reconnecting'.tr, CheckFix.goOnline);
  }
  if (feedBlockKind == 'cooldown') {
    return CheckResult(CheckState.warn, 'Online · new requests paused for a while after many rejections'.tr);
  }
  if (feedBlockKind == 'busy') return CheckResult(CheckState.warn, 'Online · you have a ride, new requests come after it'.tr);
  return CheckResult(CheckState.pass, "You're online".tr);
}

// ── Documents / face ────────────────────────────────────────────────────────

String _docName(Map d) {
  final n = (d['name'] ?? '').toString().trim();
  if (n.isNotEmpty) return n;
  return switch ((d['type'] ?? '').toString()) {
    'dl' => 'Driving licence'.tr,
    'rc' => 'RC'.tr,
    'aadhaar' => 'Aadhaar'.tr,
    'pan' => 'PAN'.tr,
    'insurance' => 'Insurance'.tr,
    final t => t,
  };
}

/// From GET /auth/driver/profile's `driver` (null: it could not be loaded).
CheckResult documentsCheck(Map<String, dynamic>? driver) {
  if (driver == null) return CheckResult(CheckState.fail, 'Could not load your profile'.tr, CheckFix.retry);
  final hold = driver['hold'];
  if (hold is Map) {
    final m = (hold['message'] ?? hold['reason'] ?? '').toString().trim();
    return CheckResult(CheckState.fail,
        m.isEmpty ? 'Your account is on hold — contact support'.tr : m, CheckFix.support);
  }
  final docs = ((driver['documents'] as List?) ?? const []).whereType<Map>().toList();
  final rejected = docs.where((d) => d['status'] == 'rejected').toList();
  final status = (driver['status'] ?? '').toString();
  if (status == 'blocked') return CheckResult(CheckState.fail, 'Your account is blocked — contact support'.tr, CheckFix.support);
  if (rejected.isNotEmpty) {
    return CheckResult(status == 'approved' ? CheckState.warn : CheckState.fail,
        '{doc} was rejected — upload it again'.trf({'doc': _docName(rejected.first)}), CheckFix.documents);
  }
  if (status == 'rejected') return CheckResult(CheckState.fail, 'Your application was rejected — contact support'.tr, CheckFix.support);
  if (status != 'approved') return CheckResult(CheckState.fail, 'Your documents are still being checked'.tr, CheckFix.documents);
  return CheckResult(CheckState.pass, 'Account approved'.tr);
}

CheckResult faceCheck(Map<String, dynamic>? driver) {
  if (driver == null) return CheckResult(CheckState.fail, 'Could not load your profile'.tr, CheckFix.retry);
  if (driver['faceVerificationRequired'] == true) {
    return CheckResult(CheckState.fail, 'Face check needed before your next ride'.tr, CheckFix.face);
  }
  if (driver['hold'] is Map && (driver['hold'] as Map)['kind'] == 'face') {
    return CheckResult(CheckState.fail, 'Face did not match — verify again'.tr, CheckFix.face);
  }
  return CheckResult(CheckState.pass, 'Face verified'.tr);
}

// ── Wallet ──────────────────────────────────────────────────────────────────

/// The admin's rule (GET /driver-config): below −[maxNegative] no requests.
class WalletRule {
  final bool blockEnabled;
  final double maxNegative;
  const WalletRule({this.blockEnabled = true, this.maxNegative = 500});

  static WalletRule fromApi(Map<String, dynamic> res) {
    final m = res['maxNegativeWallet'];
    return WalletRule(
      blockEnabled: res['walletBlockEnabled'] != false,
      maxNegative: m is num ? m.abs().toDouble() : 500,
    );
  }
}

String _rs(double v) => v < 0 ? '−₹${(-v).round()}' : '₹${v.round()}';

CheckResult walletCheck(double? balance, WalletRule rule) {
  if (balance == null) return CheckResult(CheckState.fail, 'Could not load your wallet'.tr, CheckFix.retry);
  if (rule.blockEnabled && balance < -rule.maxNegative) {
    return CheckResult(CheckState.fail,
        'Wallet {bal} is below the {limit} limit — no ride requests until you top up'
            .trf({'bal': _rs(balance), 'limit': _rs(-rule.maxNegative)}),
        CheckFix.topUp);
  }
  if (balance < 0) {
    return CheckResult(CheckState.warn,
        'Wallet {bal} — cash rides paused, online rides still come'.trf({'bal': _rs(balance)}), CheckFix.topUp);
  }
  return CheckResult(CheckState.pass, '{bal} balance'.trf({'bal': _rs(balance)}));
}

// ── Zone ────────────────────────────────────────────────────────────────────

CheckResult zoneCheck({required ZoneStatus status, ZoneMapData? map, bool hasPosition = true}) {
  if (map == null) return CheckResult(CheckState.fail, 'Could not load your zone'.tr, CheckFix.retry);
  if (map.zoneMissing) {
    return CheckResult(CheckState.fail, 'Your zone is not active right now — contact support'.tr, CheckFix.support);
  }
  if (map.zone == null) return CheckResult(CheckState.fail, 'No zone is set for you yet'.tr, CheckFix.myZone);
  if (!hasPosition || status.where == ZoneWhere.unknown) {
    return CheckResult(CheckState.fail, 'Your location is not known yet, so the zone cannot be checked'.tr, CheckFix.retry);
  }
  switch (status.where) {
    case ZoneWhere.ownZone:
      return CheckResult(CheckState.pass, 'Inside {zone}'.trf({'zone': map.zone!.name}));
    case ZoneWhere.otherZone:
      return CheckResult(CheckState.fail,
          "You're in {here} — your zone is {zone}".trf({'here': status.here?.name ?? '', 'zone': map.zone!.name}),
          CheckFix.myZone);
    case ZoneWhere.outside:
    case ZoneWhere.unknown:
      return CheckResult(CheckState.fail, 'Ride service not available here — move into your zone'.tr, CheckFix.showMap);
  }
}

// ── Running it ──────────────────────────────────────────────────────────────

/// Everything the check reads, so a test can hand in its own.
class RideCheckEnv {
  final Future<HealthResult> Function() health;
  final Future<LocationState> Function() location;
  final bool Function() isOnline;
  final String? Function() feedBlockKind;
  /// Reloads the profile + wallet and returns the profile's `driver` (null on failure).
  final Future<Map<String, dynamic>?> Function() profile;
  final double? Function() walletBalance;
  final Future<WalletRule> Function() walletRule;
  /// Refreshes the zone map (and the position) and returns where the driver is.
  final Future<({ZoneStatus status, ZoneMapData? map, bool hasPosition})> Function() zone;
  /// The phone's alert settings; null where they cannot be read (then the
  /// check has no alert steps).
  final Future<AlertSettings> Function()? alertSettings;

  const RideCheckEnv({
    required this.health,
    required this.location,
    required this.isOnline,
    required this.feedBlockKind,
    required this.profile,
    required this.walletBalance,
    required this.walletRule,
    required this.zone,
    this.alertSettings,
  });
}

/// Driver-config is read once per app run (the admin rarely changes it).
WalletRule? _cachedRule;
Future<WalletRule> loadWalletRule() async {
  final c = _cachedRule;
  if (c != null) return c;
  try {
    final res = await DriverApiService.getDriverConfig();
    if (res['error'] == null) return _cachedRule = WalletRule.fromApi(res);
  } catch (_) {}
  return const WalletRule();
}

/// Runs the steps one by one, reporting each start and result to [onStep].
/// Each step shows for at least [minStep] so the pathway visibly animates.
Future<Map<String, CheckResult>> runRideCheck(
  RideCheckEnv env, {
  required void Function(String id, CheckState state, CheckResult? result) onStep,
  Duration minStep = const Duration(milliseconds: 420),
  bool Function()? cancelled,
}) async {
  final out = <String, CheckResult>{};
  Map<String, dynamic>? driver;
  var driverLoaded = false;
  Future<Map<String, dynamic>?> loadDriver() async {
    if (!driverLoaded) {
      driverLoaded = true;
      try { driver = await env.profile(); } catch (_) { driver = null; }
    }
    return driver;
  }
  // Read once each, for the steps that share them.
  Future<LocationState>? loc;
  Future<LocationState> loadLocation() => loc ??= env.location();
  Future<AlertSettings>? alerts;
  Future<AlertSettings> loadAlerts() => alerts ??= env.alertSettings!();
  final withAlerts = env.alertSettings != null;

  for (final id in rideCheckStepsFor(env)) {
    if (cancelled?.call() == true) break;
    onStep(id, CheckState.running, null);
    // Runs alongside the step, so a slow step is not held up any longer.
    final shown = Future<void>.delayed(minStep);
    CheckResult r;
    try {
      r = switch (id) {
        'internet' => internetCheck(await env.health()),
        'location' => locationCheck(await loadLocation(), backgroundSeparately: withAlerts),
        'background' => backgroundLocationCheck((await loadLocation()).permission),
        'notifications' => notificationsCheck((await loadAlerts()).notifications),
        'fullscreen' => fullScreenCheck((await loadAlerts()).fullScreen),
        'battery' => batteryCheck((await loadAlerts()).batteryUnrestricted),
        'online' => onlineCheck(online: env.isOnline(), feedBlockKind: env.feedBlockKind()),
        'documents' => documentsCheck(await loadDriver()),
        'face' => faceCheck(await loadDriver()),
        'wallet' => await () async {
            await loadDriver();
            return walletCheck(env.walletBalance(), await env.walletRule());
          }(),
        'zone' => await () async {
            final z = await env.zone();
            return zoneCheck(status: z.status, map: z.map, hasPosition: z.hasPosition);
          }(),
        _ => const CheckResult(CheckState.fail, ''),
      };
    } catch (_) {
      r = CheckResult(CheckState.fail, 'Could not check this'.tr, CheckFix.retry);
    }
    await shown;
    if (cancelled?.call() == true) break;
    out[id] = r;
    onStep(id, r.state, r);
  }
  return out;
}
