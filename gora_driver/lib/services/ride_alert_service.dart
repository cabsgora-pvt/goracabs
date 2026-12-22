import 'dart:async';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../features/ride/logic/dismissed_requests.dart';
import '../l10n/l10n.dart';
import '../models/models.dart' show RideRequestModel, requestMoneyOf;
import 'alert_launch.dart' show AlertToken;
import 'driver_api_service.dart';
import 'location_guard.dart';
import 'location_ping.dart';
import 'online_seen.dart';

// ── Layer 1: Foreground service ──────────────────────────────────────────────
// Keeps the driver receiving ride requests while the app is minimized. While
// online we run an Android foreground service (the persistent "You're online"
// notification, like Ola/Rapido). A background isolate polls for pending
// requests and, when one arrives, raises a full-screen "Incoming ride" alert
// that opens the app on tap.
//
// (Fully-killed delivery needs FCM push — see fcm_service notes. This layer
// covers the app being minimized / backgrounded.)

// v2: a channel's sound and vibration are fixed when it is first created on a
// phone, so the one with the ride-request sound and buzz pattern needs a new
// id. The old channel is deleted on start.
const _incomingChannelId = 'incoming_ride_v2';
const _oldIncomingChannelId = 'incoming_ride';

/// The request alert's vibration: buzz, pause, buzz.
final incomingVibration = Int64List.fromList([0, 700, 400, 700, 400, 700]);

/// res/raw/ride_request.mp3 — the same sound as the in-app ringtone.
const incomingSound = RawResourceAndroidNotificationSound('ride_request');

/// How long the "New ride request" heads-up may stay up: until the offer to
/// this driver lapses, else [openPoolAlertFor] (an open-pool request is
/// listed for about two minutes). At least 5 s, at most 3 min.
const openPoolAlertFor = Duration(minutes: 2);
int incomingTimeoutMs(DateTime? offerExpiresAt, {DateTime? now}) {
  final n = now ?? DriverApiService.serverNow();
  final ms = offerExpiresAt == null
      ? openPoolAlertFor.inMilliseconds
      : offerExpiresAt.difference(n).inMilliseconds;
  return ms.clamp(5000, 180000);
}

/// Title and text of the heads-up for [rides] (the pending feed, nearest
/// first): one request, or "3 new ride requests" with the nearest one's fare.
({String title, String body}) incomingAlertText(List<Map<String, dynamic>> rides) {
  final first = rides.first;
  final fare = alertMoneyText(first);
  final pickup = (first['pickupAddress'] ?? '').toString();
  final drop = (first['dropAddress'] ?? '').toString();
  final route = pickup.isEmpty ? '' : (drop.isEmpty ? pickup : '$pickup → $drop');
  if (rides.length > 1) {
    return (
      title: '{n} new ride requests'.trf({'n': rides.length}),
      body: route.isEmpty
          ? 'Nearest {fare} — tap to view'.trf({'fare': fare})
          : 'Nearest {fare} · {route}'.trf({'fare': fare, 'route': route}),
    );
  }
  return (
    title: 'New Ride Request  {fare}'.trf({'fare': fare}),
    body: route.isEmpty ? 'Tap to view and accept'.tr : route,
  );
}
/// The money on the heads-up alert: what the request card shows - the
/// driver's own part, "+ ₹20 tip" when the rider tipped - never the rider's
/// total price.
String alertMoneyText(Map<String, dynamic> ride) {
  try {
    final m = requestMoneyOf(RideRequestModel.fromJson(ride));
    final own = '₹${m.headline.round()}';
    return m.tip > 0 ? '$own + ₹${m.tip.round()} tip' : own;
  } catch (_) {
    return '₹${ride['fare'] ?? ride['totalFare'] ?? ''}';
  }
}

/// The persistent notification while online and waiting: it says plainly
/// that the driver is online and that a tap opens the app (the
/// notification's own launch intent; see
/// [RideAlertTaskHandler.onNotificationPressed]).
const onlineNotificationTitle = "You're online";
const onlineNotificationText = 'Tap to open Gora Captain · waiting for ride requests';

/// The online notification while the phone's location is off (fix 2).
const gpsOffNotificationText = 'Turn on location to get ride requests again.';

/// The online notification while positions are refused as fake (C7).
const mockNotificationTitle = 'Fake location detected';

/// Item 15: the notification while the phone's location is off during a ride
/// (minimised, often behind Google Maps): about the rider, not ride requests.
const rideGpsOffNotificationTitle = 'Location is off';
const rideGpsOffNotificationText = 'Turn on location so your rider can see your car.';

/// Bug 11: the notification while the server has the captain OFFLINE — the
/// service runs on only to carry a ride's location (HomeBloc item 13), or
/// the server set them offline while the app was minimised. It used to say
/// "You're online · waiting for ride requests" all the same.
const offlineNotificationTitle = "You're offline";
const offlineRideNotificationText = 'Sharing your location for your ride. Go online in the app to get new ride requests.';
const offlineNotificationText = 'Open Gora Captain and go online to get ride requests.';

/// What the online notification says while no request is showing: online
/// and waiting — or, first, why no request can come (location off, a fake
/// location refused, offline on the server). In the app's language.
/// [onRide]: a ride is on, so location off is about the rider following the
/// car. [offline]: the server has the captain offline (never "You're online").
({String title, String text}) onlineNotificationFor(
    {bool gpsOff = false, bool mocked = false, bool onRide = false, bool offline = false}) {
  if (gpsOff && onRide) return (title: rideGpsOffNotificationTitle.tr, text: rideGpsOffNotificationText.tr);
  if (gpsOff) return (title: gpsOffText.tr, text: gpsOffNotificationText.tr);
  if (mocked) return (title: mockNotificationTitle.tr, text: mockLocationText.tr);
  if (offline) {
    return (title: offlineNotificationTitle.tr, text: (onRide ? offlineRideNotificationText : offlineNotificationText).tr);
  }
  return (title: onlineNotificationTitle.tr, text: onlineNotificationText.tr);
}

/// Bug 11: whether the request feed's reply [res] (rides/driver/pending)
/// says a ride is on. True / false once the server has looked; null when it
/// answered before looking — offline, on hold, not approved, wallet blocked
/// all come back without `busy` — so the trip state is left as it is. A
/// missing `busy` there read as "no ride": the position slowed from every
/// 4 s to every 16 s mid-ride.
bool? feedBusy(Map<String, dynamic> res) {
  if (res['busy'] == true) return true;
  for (final k in const ['offline', 'hold', 'notApproved', 'walletBlocked']) {
    if (res[k] == true) return null;
  }
  return false;
}

/// The monochrome status-bar icon (android/app/src/main/res/drawable/
/// ic_stat_gora.xml): the launcher icon showed as a plain white blob there.
const statusBarIcon = '@drawable/ic_stat_gora';

/// The manifest meta-data that names [statusBarIcon] for the online service's
/// notification (flutter_foreground_task reads its icon from meta-data).
const statusBarIconMetaData = 'com.gora.gora_driver.STATUS_BAR_ICON';

const _fgBeat = 'app-foreground';

/// Sent from the background task to the app when the server ended the
/// session (401, or a blocked / deleted account), as
/// `session-unauthorized:<reason>`: the app then signs out (see Session).
const unauthorizedMessage = 'session-unauthorized';

/// The reason in a background-task message, or null when [data] is not a
/// session-ended message. A bare [unauthorizedMessage] (older format) reads as
/// an expired session.
String? unauthorizedReasonOf(Object? data) {
  if (data is! String || !data.startsWith(unauthorizedMessage)) return null;
  final rest = data.substring(unauthorizedMessage.length);
  return rest.startsWith(':') && rest.length > 1 ? rest.substring(1) : sessionExpiredText;
}

/// Why the online service did not start: notifications are blocked.
const notificationsOffStartText =
    'You are still offline: notifications are off for Gora Captain, so ride requests could not ring. Turn on notifications, then go online again.';

/// Android's FLAG_INSISTENT: the alert's sound and vibration repeat until the
/// notification is tapped or taken down — a single ring was easy to miss on a
/// noisy road. Taken down on accept / decline / timeout (clearIncomingAlert),
/// when the request leaves the feed, and when the offer lapses (timeoutAfter).
const insistentFlag = 4;

/// How often the background task sends the driver's position, in 4 s ticks
/// (every 16 s) — the same rate as the on-screen app's own ping — while no
/// ride is on.
const locationEveryTicks = 4;

/// During a ride (accepted / arrived / ongoing) the position goes on every
/// tick (about 4 s): minimised, it was every 16 s, and the rider's map of the
/// car jumped while the trip screen itself sends every 5 s.
const tripLocationEveryTicks = 1;

/// The background poll's wait after [failures] failed polls in a row: the
/// 4 s tick normally, doubling on each failure up to 30 s, so an outage is
/// not hammered every 4 s by every online phone (as home's own poll does).
Duration backgroundPollDelay(int failures) {
  if (failures <= 0) return const Duration(seconds: 4);
  final s = 4 * (1 << failures.clamp(0, 4));
  return Duration(seconds: s > 30 ? 30 : s);
}

/// Message from the app to the background task: a ride screen is open (1) or
/// closed (0), so the position goes every tick at once — the next poll's
/// `busy` confirms it either way.
const tripOnMessage = 'onride|1';
const tripOffMessage = 'onride|0';

/// Bug 11: where the app keeps whether a ride is on for the background task
/// (FlutterForegroundTask.saveData, shared by both isolates). Saved before
/// the service starts and read in [RideAlertTaskHandler.onStart]: a message
/// sent while the task was not running yet was lost, so a service started
/// after the ride screen opened never heard of the ride.
const tripStateKey = 'gora_trip_on';

/// Why the online service was not started from the background.
const notInForegroundStartText =
    'You are still offline: open Gora Captain and go online again.';
const locationBlockedStartText =
    'You are still offline: location is turned off for Gora Captain. Allow it in the phone\'s Settings › Apps, then go online again.';
const locationNeededStartText =
    'You are still offline: ride alerts need location access. Allow location for Gora Captain, then go online again.';

/// Whether the app is in front, as far as starting a foreground service goes:
/// resumed, or inactive (a dialog — the permission prompt — over it). Null
/// (not known yet) counts as in front.
bool inForegroundFor(AppLifecycleState? s) =>
    s == null || s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

/// Why the online service must not start now, or null when it may.
///
/// It is a "location" foreground service holding while-in-use location
/// only (no ACCESS_BACKGROUND_LOCATION). Android lets such a service start
/// only from the foreground with the location grant — from the background it
/// throws (12+: ForegroundServiceStartNotAllowedException; 14+:
/// SecurityException) and the app crashed. So it is started only from the
/// screen, with "while in use" (or a leftover "always") granted.
String? serviceStartBlocker({required bool foreground, required LocationPermission permission}) {
  if (!foreground) return notInForegroundStartText;
  if (permission == LocationPermission.always || permission == LocationPermission.whileInUse) return null;
  return permission == LocationPermission.deniedForever ? locationBlockedStartText : locationNeededStartText;
}

/// The background task was started by the system (a restart after the app's
/// process died, a reboot, an app update) or without location access: it
/// stops at once. The plugin's boot and restart receivers are removed (see
/// AndroidManifest.xml); this is the last guard.
bool taskShouldStopOnStart({required TaskStarter starter, required bool locationGranted}) =>
    starter == TaskStarter.system || !locationGranted;

class RideAlertService {
  /// The id of the full-screen "New Ride Request" heads-up. One fixed id, so
  /// a newer request replaces it and it can be cancelled from either isolate.
  static const incomingNotificationId = 1001;

  /// Takes the "New Ride Request ₹…" heads-up off the screen and puts the
  /// online notification back to its waiting text. Called once a request has
  /// been dealt with — accepted, declined, timed out, or gone from the feed —
  /// so the alert no longer sits over the app for minutes (it was swallowing
  /// Back presses). Display only: dispatch and polling are untouched.
  static Future<void> clearIncomingAlert() async {
    try {
      await FlutterLocalNotificationsPlugin().cancel(incomingNotificationId);
    } catch (_) {}
    await showOnlineStatus();
  }

  /// Puts the online notification to what is true now: waiting for requests,
  /// or location off / a fake location refused (see [onlineNotificationFor]).
  /// From the app; minimised, the background task keeps it up to date.
  static Future<void> showOnlineStatus() async {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        final n = onlineNotificationFor(gpsOff: GpsWatch.off.value, mocked: MockLocation.blocked.value,
            onRide: tripOn, offline: _forRide);
        await FlutterForegroundTask.updateService(notificationTitle: n.title, notificationText: n.text);
      }
    } catch (_) {}
  }

  /// Wires the app to the background task: a request timed out or declined
  /// on screen is passed on (so the background poll never rings it again),
  /// and so is a ride screen opening or closing ([tripOpen]). The online
  /// notification follows the location switch and fake-location refusals.
  static ValueListenable<bool>? _tripOpen;

  /// Bug 11: the service was started (or kept) only to carry a ride's
  /// location while the captain is offline ([start] forRide; HomeBloc item
  /// 13). Until [stop], or a [start] for going online.
  static bool _forRide = false;

  /// Whether a ride is on, as the app knows it: a ride screen is open, or
  /// the service is kept for a ride.
  static bool get tripOn => (_tripOpen?.value ?? false) || _forRide;

  /// For tests: whether the service is kept for a ride.
  @visibleForTesting
  static bool get forRide => _forRide;

  static void wireApp({required ValueListenable<bool> tripOpen}) {
    _tripOpen = tripOpen;
    DismissedRequests.onDismiss = (id, expires) => _toTask(DismissedRequests.messageFor(id, expires));
    tripOpen.addListener(() {
      final on = tripOn;
      unawaited(_saveTripState(on));
      _toTask(on ? tripOnMessage : tripOffMessage);
    });
    void status() {
      // Minimised, the background task owns the notification's text.
      if (inForegroundFor(lifecycle())) unawaited(showOnlineStatus());
    }
    GpsWatch.off.addListener(status);
    MockLocation.blocked.addListener(status);
  }

  static void _toTask(Object message) {
    try { FlutterForegroundTask.sendDataToTask(message); } catch (_) {}
  }

  /// Bug 11: where a task starting now reads whether a ride is on.
  static Future<void> _saveTripState(bool on) async {
    try { await FlutterForegroundTask.saveData(key: tripStateKey, value: on); } catch (_) {}
  }

  /// Bug 11: tells a running task whether a ride is on. Only when one runs:
  /// with no service there is nobody to tell (and the message would be lost).
  static Future<void> _tellTask(bool on) async {
    try {
      if (!await FlutterForegroundTask.isRunningService) return;
    } catch (_) {
      return;
    }
    _toTask(on ? tripOnMessage : tripOffMessage);
  }

  /// Sent by the in-app poller on each of its polls while the app is on
  /// screen. The background task then skips its own poll: both used to hit
  /// /rides/driver/pending every 4 s while the driver was looking at the app.
  /// Only sent while resumed, so once the app is minimised the heartbeats stop
  /// and the background poll is back within [foregroundWindow].
  static void foregroundHeartbeat() {
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    try { FlutterForegroundTask.sendDataToTask(_fgBeat); } catch (_) {}
  }

  // Configure the foreground service + notification channels. Call once at startup.
  static Future<void> init() async {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'ride_online_service',
        channelName: 'Online Status'.tr,
        channelDescription: 'Shown while you are online and available for rides'.tr,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.repeat(4000), // poll every 4s
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  /// What [start] / [stop] run. Tests replace them — the real ones talk to
  /// the Android service.
  @visibleForTesting
  static Future<bool> Function() startImpl = _startService;
  @visibleForTesting
  static Future<void> Function() stopImpl = _stopService;

  /// Starts the online service (idempotent: a running service is left as it
  /// is). False when it could not be started.
  ///
  /// [forRide]: only to carry a ride's location while the captain is
  /// offline (HomeBloc item 13) — the notification says offline, not
  /// "You're online". Bug 11: the task is told whether a ride is on every
  /// time, not only when a ride screen opens or closes: saved before the
  /// service starts (read in onStart), sent to one already running.
  static Future<bool> start({bool forRide = false}) async {
    _forRide = forRide;
    final on = tripOn;
    await _saveTripState(on);
    final ok = await startImpl();
    if (ok) {
      await _tellTask(on);
      // A running service kept its old text: say what is true now.
      if (inForegroundFor(lifecycle())) await showOnlineStatus();
    }
    return ok;
  }

  /// Why the last [start] returned false, in words for the driver; null when
  /// it did not fail (or the reason is unknown).
  static String? lastStartFailure;

  /// Stops the online service, if it is running.
  static Future<void> stop() {
    _forRide = false;
    return stopImpl();
  }

  /// Whether this app's notifications can show — the ride alerts are
  /// notifications. Asks once (Android 13+'s permission dialog) when they are
  /// not on yet. A test replaces it.
  @visibleForTesting
  static Future<bool> Function() notificationsAllowedImpl = _notificationsAllowed;
  static Future<bool> notificationsAllowed() => notificationsAllowedImpl();

  static Future<bool> _notificationsAllowed() async {
    // No such notifications on a desktop host (tests); iOS asks on its own.
    if (!Platform.isAndroid) return true;
    try {
      if (await notificationsEnabled()) return true;
      final perm = await FlutterForegroundTask.requestNotificationPermission();
      if (perm != NotificationPermission.granted) return false;
      return await notificationsEnabled();
    } catch (_) {
      // The phone could not say: going online is not blocked on a guess.
      return true;
    }
  }

  /// Whether this app's notifications can show right now — asks nothing.
  /// A test replaces it.
  @visibleForTesting
  static Future<bool> Function() notificationsEnabledImpl = _notificationsEnabled;
  static Future<bool> notificationsEnabled() => notificationsEnabledImpl();

  static Future<bool> _notificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    try {
      // On every Android version: the permission (13+) AND the app's own
      // notification switch in Settings, which a driver can turn off on any.
      final android = FlutterLocalNotificationsPlugin()
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      return await android?.areNotificationsEnabled() ?? true;
    } catch (_) {
      return true;
    }
  }

  /// The app's lifecycle for [serviceStartBlocker]. A test replaces it.
  @visibleForTesting
  static AppLifecycleState? Function() lifecycle = () => WidgetsBinding.instance.lifecycleState;

  static Future<bool> _startService() async {
    lastStartFailure = null;
    // No such service on a desktop host (tests): nothing to start, not a failure.
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    // Notifications are how a request rings while the app is minimised: no
    // "online" without them (GO checks first; this covers a reopened app
    // that was left online).
    if (!await notificationsAllowed()) {
      lastStartFailure = notificationsOffStartText;
      return false;
    }
    if (await FlutterForegroundTask.isRunningService) return true;
    // Only from the screen, with a location grant (serviceStartBlocker).
    final blocked = serviceStartBlocker(
      foreground: inForegroundFor(lifecycle()),
      permission: await Geolocator.checkPermission(),
    );
    if (blocked != null) {
      lastStartFailure = blocked;
      return false;
    }
    // Bug 11: kept for a ride while offline, it says so from the start.
    final n = _forRide
        ? onlineNotificationFor(offline: true, onRide: true)
        : (title: onlineNotificationTitle.tr, text: onlineNotificationText.tr);
    try {
      // The secret the ride alert's payload carries (MainActivity.kt shows
      // the app over the lock screen only for it): made before the service
      // reads it.
      await AlertToken.ensure();
      final r = await FlutterForegroundTask.startService(
        serviceId: 256,
        notificationTitle: n.title,
        notificationText: n.text,
        // The monochrome status-bar icon (see statusBarIconMetaData).
        notificationIcon: const NotificationIcon(metaDataName: statusBarIconMetaData),
        callback: startCallback,
      );
      if (r is ServiceRequestSuccess) return true;
    } catch (_) {}
    lastStartFailure = 'You are still offline: the online service could not start. Please try again.';
    return false;
  }

  static Future<void> _stopService() async {
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }
}

// Entry point for the background isolate that runs the polling task.
@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(RideAlertTaskHandler());
}

/// How long one heartbeat from the on-screen app holds off the background
/// poll. A bit over the app's own 4 s poll, so one late heartbeat does not
/// double up.
const foregroundWindow = Duration(seconds: 6);

/// True while the last heartbeat from the on-screen app is recent enough for
/// the background task to leave polling to it.
bool appOnScreen(DateTime? lastBeat, DateTime now) =>
    lastBeat != null && now.difference(lastBeat) < foregroundWindow;

/// The background isolate's task: polls for requests and sends the driver's
/// position while the app is not on screen.
class RideAlertTaskHandler extends TaskHandler {
  RideAlertTaskHandler() {
    // A 401 here used to read as "no rides" for ever. Now the session ends.
    DriverApiService.onUnauthorized = _unauthorized;
  }

  final _fln = FlutterLocalNotificationsPlugin();
  String _lastNotifiedId = '';
  int _lastCount = 0;
  DateTime? _appSeenAt;
  int _ticks = 0;
  bool _signedOut = false;
  bool _stopped = false;

  /// A poll is on its way: the next tick does not start another, so two
  /// replies can never arrive out of order.
  bool _polling = false;
  /// Failed polls in a row, and when the next poll may go (backoff).
  int _pollFailures = 0;
  DateTime? _nextPollAt;
  /// Bumped per poll; a reply for an older poll is dropped.
  int _pollSeq = 0;
  /// The offers already rung, by ride id → their offerExpiresAt (ms, or 0 for
  /// an open-pool request). The same offer seen again — after it left the
  /// feed for a poll, say — never rings a second time.
  final Map<String, int> _rung = {};
  /// A ride is on (the feed says busy, or a ride screen is open): the
  /// position goes every tick.
  bool _tripActive = false;
  /// A location send is on its way (a fix can take up to 10 s).
  bool _locating = false;
  /// The phone's location is off (checked on each tick while minimised).
  bool _gpsOff = false;
  /// Bug 11: the feed's last answer was `offline` — the server has this
  /// captain offline (the notification must not say "You're online").
  bool _serverOffline = false;

  /// For tests: the server's last word was offline.
  @visibleForTesting
  bool get serverOffline => _serverOffline;

  /// For tests: the poll in flight / failures in a row / trip on.
  @visibleForTesting
  bool get polling => _polling;
  @visibleForTesting
  int get pollFailures => _pollFailures;
  @visibleForTesting
  bool get tripActive => _tripActive;
  @visibleForTesting
  bool get gpsOff => _gpsOff;
  @visibleForTesting
  DateTime? get nextPollAt => _nextPollAt;

  /// True once [onStart] refused to run (taskShouldStopOnStart).
  @visibleForTesting
  bool get stoppedOnStart => _stopped;

  /// The payload the next ride alert carries (tests).
  @visibleForTesting
  String get alertPayload => _payload;

  @override
  void onReceiveData(Object data) {
    if (data == _fgBeat) {
      _appSeenAt = DateTime.now();
      return;
    }
    // A request timed out / declined on screen: never rung from here again.
    if (DismissedRequests.applyMessage(data)) {
      if (_lastNotifiedId.isNotEmpty && DismissedRequests.isSuppressed(_lastNotifiedId)) {
        unawaited(_takeDownAlert());
      }
      return;
    }
    if (data == tripOnMessage) _tripActive = true;
    if (data == tripOffMessage) _tripActive = false;
  }

  Future<void> _takeDownAlert() async {
    try { await _fln.cancel(RideAlertService.incomingNotificationId); } catch (_) {}
    _lastNotifiedId = '';
    _lastCount = 0;
  }

  /// The ride alert's payload: [rideRequestPayload] with this install's
  /// [AlertToken] (read in [onStart]).
  String _payload = '';

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    // Never wanted from the system, nor without location: stop cleanly (the
    // server takes a silent driver offline) instead of running half-broken.
    var located = false;
    try {
      final p = await Geolocator.checkPermission();
      located = p == LocationPermission.always || p == LocationPermission.whileInUse;
    } catch (_) {}
    if (taskShouldStopOnStart(starter: starter, locationGranted: located)) {
      _stopped = true; // the repeat events do nothing more
      try { await FlutterForegroundTask.stopService(); } catch (_) {}
      return;
    }
    // Bug 11: whether a ride is on, as the app saved it just before starting
    // this service — a message sent before this task ran was lost.
    await readSavedTripState();
    try { _payload = AlertToken.payloadFor(await AlertToken.ensure()); } catch (_) {}
    // This isolate's own copy of the language (Hindi / English) for the
    // online notification's text.
    try { await L10n.instance.load(); } catch (_) {}
    // Init the local-notifications plugin inside this isolate + create the
    // high-importance channel used for the full-screen ride alert.
    await _fln.initialize(const InitializationSettings(
      android: AndroidInitializationSettings(statusBarIcon),
    ));
    final android = _fln.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    try { await android?.deleteNotificationChannel(_oldIncomingChannelId); } catch (_) {}
    await android?.createNotificationChannel(AndroidNotificationChannel(
          _incomingChannelId,
          'Incoming Ride Requests'.tr,
          description: 'Alerts when a new ride request arrives'.tr,
          importance: Importance.max,
          playSound: true,
          sound: incomingSound,
          enableVibration: true,
          vibrationPattern: incomingVibration,
        ));
  }

  /// The trip state the app saved ([tripStateKey]); unchanged when none.
  @visibleForTesting
  Future<void> readSavedTripState() async {
    try {
      final saved = await FlutterForegroundTask.getData<bool>(key: tripStateKey);
      if (saved != null) _tripActive = saved;
    } catch (_) {}
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    if (_signedOut || _stopped) return;
    // While the app is on screen it polls and pings itself.
    final now = DateTime.now();
    if (appOnScreen(_appSeenAt, now)) return;
    // Online and running: "online" may be restored if the app is reopened
    // soon (see OnlineSeen).
    unawaited(OnlineSeen.touch(now: now));
    // One poll at a time, and after failures only once the backoff is over.
    if (!_polling && (_nextPollAt == null || !now.isBefore(_nextPollAt!))) unawaited(_poll());
    // The driver's position, from here — the app's own timer stops once it is
    // in the background. Only a fresh fix is sent (see pushFreshLocation).
    // Every tick during a ride, every 4th otherwise.
    if (_ticks++ % (_tripActive ? tripLocationEveryTicks : locationEveryTicks) == 0) unawaited(_pushLocation());
  }

  /// One tick's position, with the location switch looked at first: off, the
  /// online notification says so (and nothing can be sent).
  @visibleForTesting
  Future<void> locateOnce() => _pushLocation();

  Future<void> _pushLocation() async {
    if (_locating) return;
    _locating = true;
    try {
      final wasOff = _gpsOff, wasMocked = MockLocation.blocked.value;
      try {
        _gpsOff = !await GpsWatch.enabledNow();
      } catch (_) {}
      if (!_gpsOff) await pushFreshLocation(await quietFix());
      // Location switched off or on, or a fake one refused / a real one
      // taken: the notification says so (unless a request is showing).
      if ((_gpsOff != wasOff || MockLocation.blocked.value != wasMocked) && _lastNotifiedId.isEmpty) {
        _showStatus();
      }
    } catch (_) {
    } finally {
      _locating = false;
    }
  }

  /// The online notification for no request showing (see onlineNotificationFor).
  void _showStatus() {
    final n = onlineNotificationFor(gpsOff: _gpsOff, mocked: MockLocation.blocked.value, onRide: _tripActive,
        offline: _serverOffline);
    try {
      FlutterForegroundTask.updateService(notificationTitle: n.title, notificationText: n.text);
    } catch (_) {}
  }

  /// The server no longer accepts this session: clear it here, tell the app
  /// (if it is running) and stop the service.
  Future<void> _unauthorized() async {
    if (_signedOut) return;
    _signedOut = true;
    try { await DriverApiService.clearToken(); } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('driver_online');
    } catch (_) {}
    try {
      FlutterForegroundTask.sendDataToMain('$unauthorizedMessage:${DriverApiService.signOutReason}');
    } catch (_) {}
    try { await FlutterForegroundTask.stopService(); } catch (_) {}
  }

  /// True once the server refused the session; the task does nothing more.
  @visibleForTesting
  bool get signedOut => _signedOut;

  /// One background poll of the request feed.
  @visibleForTesting
  Future<void> pollOnce() => _poll();

  /// After a failed poll: the next one waits (backgroundPollDelay).
  void _failedPoll() {
    _pollFailures++;
    _nextPollAt = DateTime.now().add(backgroundPollDelay(_pollFailures));
  }

  /// An offer's key for [_rung]: its offerExpiresAt in ms, 0 for none.
  static int _offerKey(Map<String, dynamic> r) =>
      DateTime.tryParse((r['offerExpiresAt'] ?? '').toString())?.millisecondsSinceEpoch ?? 0;

  /// An offer made to this driver whose window has already closed.
  static bool _lapsed(Map<String, dynamic> r) {
    if (r['offeredToMe'] != true) return false;
    final t = DateTime.tryParse((r['offerExpiresAt'] ?? '').toString());
    return t != null && !t.isAfter(DriverApiService.serverNow());
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    final seq = ++_pollSeq;
    try {
      final res = await DriverApiService.getPendingRequests();
      // Overtaken (cannot happen while one poll runs at a time — kept so a
      // late reply can never ring a request that is gone).
      if (seq != _pollSeq || _signedOut) return;
      // A refusal is not an empty feed (401 is handled by _unauthorized); the
      // next poll waits a little longer.
      if (res['error'] != null) {
        _failedPoll();
        return;
      }
      _pollFailures = 0;
      _nextPollAt = null;
      // The server's own word on whether a ride is on (busy: on a ride, or an
      // accepted one due within the hour) — when it has one (bug 11: an
      // offline / on hold / wallet-blocked reply has none; see feedBusy).
      final busy = feedBusy(res);
      if (busy != null) _tripActive = busy;
      _serverOffline = res['offline'] == true;
      final rides = (res['rides'] as List?) ?? [];
      // Requests timed out or declined on screen (DismissedRequests, passed
      // from the app) and offers already lapsed never ring.
      final list = [
        for (final r in rides)
          if (r is Map && !DismissedRequests.isSuppressedJson(r) && !_lapsed(Map<String, dynamic>.from(r)))
            Map<String, dynamic>.from(r),
      ];
      // The request this alert was for is no longer pending (taken, accepted,
      // cancelled, dismissed): take its heads-up down.
      if (_lastNotifiedId.isNotEmpty && !list.any((r) => r['id']?.toString() == _lastNotifiedId)) {
        await _fln.cancel(RideAlertService.incomingNotificationId);
      }
      if (list.isEmpty) {
        _lastNotifiedId = '';
        _lastCount = 0;
        _showStatus();
        return;
      }
      final first = list.first;
      final id = first['id']?.toString() ?? '';
      if (id.isEmpty) return;
      // Same top request, same count: nothing new to say.
      if (id == _lastNotifiedId && list.length == _lastCount) return;
      // A new top request rings; only the count changing updates it quietly —
      // and so does an offer already rung once (it left the feed and came
      // back): it is not new.
      final offer = _offerKey(first);
      final quiet = id == _lastNotifiedId || _rung[id] == offer;
      _lastNotifiedId = id;
      _lastCount = list.length;
      _rung[id] = offer;
      if (_rung.length > 50) _rung.remove(_rung.keys.first);

      final text = incomingAlertText(list);
      final expires = DateTime.tryParse((first['offerExpiresAt'] ?? '').toString());
      try {
        await _showIncoming(text.title, text.body,
            timeoutMs: incomingTimeoutMs(expires), count: list.length, quiet: quiet);
      } catch (_) {}
      final fare = alertMoneyText(first);
      FlutterForegroundTask.updateService(
        notificationTitle: list.length > 1 ? '{n} new ride requests'.trf({'n': list.length}) : 'New ride request!'.tr,
        notificationText: '{fare} — tap to open'.trf({'fare': fare}),
      );
    } catch (_) {
      // No connection / timeout: keep the service alive, and wait longer.
      if (seq == _pollSeq) _failedPoll();
    } finally {
      if (seq == _pollSeq) _polling = false;
    }
  }

  Future<void> _showIncoming(String title, String body,
      {required int timeoutMs, int count = 1, bool quiet = false}) async {
    await _fln.show(
      RideAlertService.incomingNotificationId,
      title,
      body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          _incomingChannelId,
          'Incoming Ride Requests'.tr,
          channelDescription: 'Alerts when a new ride request arrives'.tr,
          importance: Importance.max,
          priority: Priority.max,
          category: AndroidNotificationCategory.call, // ring-style, shows over lock screen
          fullScreenIntent: !quiet,
          autoCancel: true,
          ongoing: false,
          sound: incomingSound,
          enableVibration: true,
          vibrationPattern: incomingVibration,
          // Comes down by itself once the offer has lapsed, instead of sitting
          // on the lock screen for a request that is gone.
          timeoutAfter: timeoutMs,
          number: count > 1 ? count : null,
          onlyAlertOnce: quiet,
          // Fix 3: an offer already rung once that left the feed and came
          // back is shown again without a sound (onlyAlertOnce alone rings a
          // notification that is not showing any more).
          silent: quiet,
          icon: statusBarIcon,
          additionalFlags: Int32List.fromList([insistentFlag]),
          styleInformation: count > 1 ? BigTextStyleInformation(body, contentTitle: title) : null,
        ),
      ),
      // MainActivity shows over the lock screen and turns the screen on only
      // for a launch carrying this payload with this install's token (see
      // AlertToken, MainActivity.kt). No token read: an ordinary launch.
      payload: _payload.isEmpty ? null : _payload,
    );
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {}

  // Tapping the persistent "online" notification brings the app forward by
  // itself (the notification's own launch intent); the in-app poller then
  // opens the incoming-request screen. Not FlutterForegroundTask.launchApp():
  // a start from the background, which needs "Display over other apps"
  // (removed) and which the plugin (8.17) says not to call here.
  @override
  void onNotificationPressed() {}
}
