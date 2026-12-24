import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../models/models.dart';
import '../../../services/active_ride.dart';
import '../../../services/app_update.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../services/offline_retry.dart';
import '../../../services/online_seen.dart';
import '../../../services/ride_alert_service.dart';
import '../../../l10n/l10n.dart';
import '../../ride/widgets/ride_shell.dart' show RideShell;
import '../../wallet/online_gate.dart';
import '../logic/server_online.dart';

abstract class HomeEvent extends Equatable {
  @override List<Object?> get props => [];
}
class ToggleOnlineEvent extends HomeEvent {
  final bool isOnline;
  ToggleOnlineEvent(this.isOnline);
  @override List<Object?> get props => [isOnline];
}
class LoadHomeDataEvent extends HomeEvent {}
/// The feed says the server has this driver offline while the app says
/// online. [auto]: set offline for sending no location for 15 minutes (a
/// fresh position within the hour brings them back by itself — the home
/// screen tries that first). Offline here too, and said why: GO puts them
/// back. (The home screen used to put them back online by itself, once a
/// minute — undoing the server's "an hour without a location stays offline".)
class ServerOfflineEvent extends HomeEvent {
  final bool auto;
  /// Batch D8: taken offline for reaching today's cancel limit.
  final bool cancelLimit;
  ServerOfflineEvent({this.auto = false, this.cancelLimit = false});
  @override List<Object?> get props => [auto, cancelLimit];
}
/// The app is back in front: "online" is kept only if the driver was online
/// within [OnlineSeen.maxGap] (or is on a ride) — see [HomeBloc].
class ResumeCheckEvent extends HomeEvent {
  /// How long the app was away (paused / hidden) before coming back; zero
  /// when it only lost focus for a moment (a dialog, the notification shade).
  /// Away for [serverCheckAfterAway] or longer, the server's online state is
  /// read (item 14).
  final Duration away;
  ResumeCheckEvent({this.away = Duration.zero});
  @override List<Object?> get props => [away];
}

/// an3-1223 item 1: a required app update took the captain offline (the
/// server told, the online service stopped — AppUpdate): offline here too.
class UpdateOfflineEvent extends HomeEvent {}

/// Item 13: a ride screen opened ([open]), or the last one closed.
class RideScreensEvent extends HomeEvent {
  final bool open;
  RideScreensEvent(this.open);
  @override List<Object?> get props => [open];
}

abstract class HomeState extends Equatable {
  @override List<Object?> get props => [];
}
class HomeInitial extends HomeState {}
class HomeLoading extends HomeState {}
class HomeLoaded extends HomeState {
  final DriverModel driver;
  final Map<String, String> summary;
  HomeLoaded(this.driver, this.summary);
  @override List<Object?> get props => [driver, summary];
}
class OnlineStatusChanged extends HomeState {
  final bool isOnline;
  /// Set when going online moved the driver to another zone (zone auto-follow).
  final String? zoneChangedTo;
  OnlineStatusChanged(this.isOnline, {this.zoneChangedTo});
  @override List<Object?> get props => [isOnline, zoneChangedTo];
}
// The server refused to put this driver online: the account is on hold
// (wrong face scan, wallet mis-transaction, held by admin …).
class AccountHoldState extends HomeState {
  final String message;
  final String kind;
  /// Bumped per refusal, so tapping GO again shows the dialog again.
  final int seq;
  AccountHoldState(this.message, {this.kind = 'manual', this.seq = 0});
  @override List<Object?> get props => [message, kind, seq];
}
// Going online did not happen — the server refused or could not be reached,
// or the online service (which needs location permission) would not start.
// The driver stays offline and is told why, instead of a toggle that says
// "online" while no request can arrive.
class GoOnlineFailedState extends HomeState {
  final String message;
  /// Bumped per failure, so the same reason shows again on the next try.
  final int seq;
  /// The server's refusal code when it is about the vehicle
  /// (VEHICLE_IN_USE / VEHICLE_SHARE_REMOVED / VEHICLE_NOT_APPROVED): the
  /// screen then offers My vehicles.
  final String? code;
  GoOnlineFailedState(this.message, {this.seq = 0, this.code});
  @override List<Object?> get props => [message, seq, code];
}

/// Going online was refused by an admin rule (409 LOW_WALLET: the wallet is
/// below the minimum for the driver's services; 409 PASS_REQUIRED: only
/// Captain Pass drivers may go online). The screen shows a sheet with the
/// way out — add balance, or get a pass. The driver stays offline.
class OnlineGateRefusedState extends HomeState {
  final OnlineGate gate;
  /// Bumped per refusal, so tapping GO again shows the sheet again.
  final int seq;
  OnlineGateRefusedState(this.gate, {this.seq = 0});
  @override List<Object?> get props => [gate, seq];
}

/// Taken offline by the server (see [ServerOfflineEvent]): the screen says
/// why; GO goes online again.
class ServerOfflineState extends HomeState {
  final String message;
  /// Bumped each time, so the same reason shows again.
  final int seq;
  /// Item 14: set offline because the app was closed (no location reached
  /// the server for a while) — the dialog also says how to keep the phone
  /// from closing it, while battery optimisation is on.
  final bool appClosed;
  ServerOfflineState(this.message, {this.seq = 0, this.appClosed = false});
  @override List<Object?> get props => [message, seq, appClosed];
}

/// One document whose expiry date has passed (C8: 409 DOCS_EXPIRED
/// {docs: [{type, name, expiry}]}).
class ExpiredDoc extends Equatable {
  final String type;
  final String name;
  final DateTime? expiry;
  const ExpiredDoc({required this.type, required this.name, this.expiry});
  @override List<Object?> get props => [type, name, expiry];
}

/// The expired documents in a DOCS_EXPIRED refusal (rows it cannot read are
/// left out; a row with no name shows its type).
List<ExpiredDoc> expiredDocsOf(Map<String, dynamic> res) {
  final raw = res['docs'];
  if (raw is! List) return const [];
  return [
    for (final d in raw)
      if (d is Map)
        ExpiredDoc(
          type: (d['type'] ?? '').toString(),
          name: (d['name'] ?? '').toString().trim().isNotEmpty ? d['name'].toString().trim() : (d['type'] ?? '').toString(),
          expiry: DateTime.tryParse((d['expiry'] ?? '').toString())?.toLocal(),
        ),
  ];
}

/// C8: going online was refused because documents have expired. The screen
/// lists them, with the way to the documents page. The driver stays offline.
class DocsExpiredState extends HomeState {
  final List<ExpiredDoc> docs;
  final int seq;
  DocsExpiredState(this.docs, {this.seq = 0});
  @override List<Object?> get props => [docs, seq];
}

/// C6: "Go offline" during a ride (accepted / arrived / ongoing) — refused
/// here or by the server (409 ACTIVE_RIDE). The driver stays online.
class ActiveRideBlockedState extends HomeState {
  final int seq;
  ActiveRideBlockedState({this.seq = 0});
  @override List<Object?> get props => [seq];
}

/// Fix 1: location is allowed only as "Approximate". GO explains why the
/// precise location is needed and offers the app's settings; still offline.
class PreciseLocationNeededState extends HomeState {
  final int seq;
  PreciseLocationNeededState({this.seq = 0});
  @override List<Object?> get props => [seq];
}

/// an3-1223 item 1: offline for a required update (the update screen covers
/// the app; nothing else to say).
class UpdateOfflineState extends HomeState {
  final int seq;
  UpdateOfflineState({this.seq = 0});
  @override List<Object?> get props => [seq];
}

/// Fix 5: the app was reopened long after the driver was last online, so
/// "online" was not restored. The screen says so once.
class OnlineRestoreExpiredState extends HomeState {
  final int seq;
  OnlineRestoreExpiredState({this.seq = 0});
  @override List<Object?> get props => [seq];
}

/// C8's refusal code.
const docsExpiredCode = 'DOCS_EXPIRED';

/// Batch D8: 409 CANCEL_LIMIT {cancelsToday, limit} — the admin's daily
/// cancel limit was reached; offline until tomorrow (IST).
const cancelLimitCode = 'CANCEL_LIMIT';

/// The driver's own words for a cancel-limit refusal / cancel reply.
String cancelLimitText(Map<String, dynamic> res) {
  int? n(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  final count = n(res['cancelsToday']), limit = n(res['limit']);
  if (count == null || limit == null) return cancelLimitOfflineText.tr;
  return 'You cancelled {n} rides today. The daily limit is {limit}. You can go online again tomorrow.'
      .trf({'n': count, 'limit': limit});
}

const cancelLimitOfflineText = "You reached today's ride-cancel limit. You can go online again tomorrow.";

/// Fix 1, shown in the dialog (English; `.tr`).
const preciseLocationText =
    'Gora Captain needs your precise location. With "Approximate" location the map can be off by a kilometre or more, so ride requests would go to the wrong place and "Arrived" could not be marked. In Settings, open Location and turn on "Use precise location".';

/// Fix 5 (English; `.tr`).
const onlineRestoreExpiredText = "You're offline — tap GO";

const serverOfflineAutoText =
    'Your location stopped reaching Gora for a while, so you were taken offline. Turn on location, then press GO to get rides again.';
const serverOfflineText = 'You were taken offline. Press GO to get rides again.';

/// Item 14: found offline on the server when the app starts or comes back —
/// the phone closed the app, no location reached Gora, and the server set
/// the captain offline after 15 minutes (English; `.tr`).
const appClosedOfflineText = 'You were set offline because the app was closed. Tap Go online to get rides again.';

/// Why going online failed, for the driver.
const goOnlineNoNetworkText = 'Could not reach Gora, so you are still offline. Check your internet and try again.';

/// GO refused on the phone: notifications are blocked for the app.
const notificationsOffCode = 'NOTIFICATIONS_OFF';
const notificationsOffText =
    'You are still offline: notifications are off for Gora Captain, so ride requests could not ring. Turn on notifications, then go online again.';
const goOnlineNoServiceText =
    'You are still offline: ride alerts need location access. Allow location (and notifications) for Gora Captain, then go online again.';

/// A refusal of going online that is about the vehicle, not the driver:
/// 409 VEHICLE_IN_USE (a shared car another driver is online with right now),
/// VEHICLE_SHARE_REMOVED (its owner took this driver's access away) or
/// VEHICLE_NOT_APPROVED (1.7.9: the active vehicle is waiting for, or was
/// refused, Gora's approval — should not happen, as only an approved one can
/// be set active).
String? vehicleOnlineRefusal(Map<String, dynamic> res) {
  final c = (res['code'] ?? '').toString();
  return c == 'VEHICLE_IN_USE' || c == 'VEHICLE_SHARE_REMOVED' || c == 'VEHICLE_NOT_APPROVED' ? c : null;
}

/// The line for a server refusal of going online.
///
/// The two vehicle refusals are shown as the server words them — it names the
/// plate and who is driving it ("RJ19AB1234 is being driven by Ramesh right
/// now …") — not behind "Could not go online:". The server writes English, so
/// Hindi gets the same meaning in Hindi.
String goOnlineRefusedText(Map<String, dynamic> res) {
  if ((res['code'] ?? '') == cancelLimitCode) return cancelLimitText(res);
  final e = (res['error'] ?? '').toString().trim();
  final own = L10n.isEnglish && e.isNotEmpty;
  switch (vehicleOnlineRefusal(res)) {
    case 'VEHICLE_IN_USE':
      return own ? e : 'Another driver is online with this vehicle right now. Go online once they go offline, or switch vehicles in My vehicles.'.tr;
    case 'VEHICLE_SHARE_REMOVED':
      return own ? e : 'The owner has removed your access to this vehicle. Choose another vehicle in My vehicles.'.tr;
    case 'VEHICLE_NOT_APPROVED':
      // Always the phone's own words: the server's English names no plate.
      return res['reviewStatus'] == 'rejected'
          ? 'Your active vehicle was not approved by Gora. Open My vehicles to see why, or choose another vehicle.'.tr
          : 'Your active vehicle is waiting for Gora\'s approval. Choose an approved vehicle in My vehicles, or go online once it is approved.'.tr;
  }
  return e.isEmpty ? 'Could not go online. Please try again.'.tr : 'Could not go online: {e}'.trf({'e': e});
}

// A mid-ride face check came back mismatched/unanswered on a previous ride —
// the server refused to let this driver go online again until they re-verify.
class FaceVerificationLockedState extends HomeState {
  final String reason;
  FaceVerificationLockedState(this.reason);
  @override List<Object?> get props => [reason];
}

class HomeBloc extends Bloc<HomeEvent, HomeState> {
  bool isOnline = false;
  DriverModel? driver;
  Map<String, String> summary = {};
  int _holdSeq = 0;
  int _failSeq = 0;

  /// True from a GO / "Go offline" tap until its answer is in: the buttons
  /// show a spinner, and further taps are ignored. Handlers run concurrently,
  /// so a double tap on GO used to run two go-online flows at once (two
  /// setOnline calls, two service starts) and a GO straight after "Go
  /// offline" could finish in either order.
  final ValueNotifier<bool> toggling = ValueNotifier(false);

  /// Item 13: the ride screens (RideShell.openNotifier in the app).
  final ValueListenable<bool> _rideScreens;

  /// Item 13: the online service is running only to carry a ride's location
  /// while this captain is offline here; it stops once the ride is over.
  bool _keptForRide = false;

  /// Item 14: true while a resume reads the server's online state. The home
  /// poller leaves the feed's "offline" answers to it meanwhile (they would
  /// otherwise quietly put the captain back online first).
  bool checkingServer = false;

  @override
  void add(HomeEvent event) {
    if (event is ToggleOnlineEvent) {
      // Set here, synchronously: the handler itself starts a little later.
      if (toggling.value) return;
      toggling.value = true;
    }
    if (event is ResumeCheckEvent && isOnline && event.away >= serverCheckAfterAway) checkingServer = true;
    super.add(event);
  }

  /// Starts the online service. A phone with no such plugin (a test, a
  /// non-Android build) has nothing to start, which is not a failure; the
  /// plugin saying it could not start is. [forRide]: see
  /// RideAlertService.start (kept only for a ride's location, offline).
  static Future<bool> _startService({bool forRide = false}) async {
    try {
      return await RideAlertService.start(forRide: forRide);
    } on MissingPluginException {
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The online service did not start because notifications are blocked:
  /// the screen then offers the way to turn them on.
  static String? _startFailureCode() =>
      RideAlertService.lastStartFailure == notificationsOffStartText ? notificationsOffCode : null;

  /// [rideScreens]: whether a ride screen is open (a test passes its own).
  HomeBloc({ValueListenable<bool>? rideScreens})
      : _rideScreens = rideScreens ?? RideShell.openNotifier,
        super(HomeInitial()) {
    on<LoadHomeDataEvent>(_onLoad);
    on<ToggleOnlineEvent>(_onToggle);
    on<ServerOfflineEvent>(_onServerOffline);
    on<ResumeCheckEvent>(_onResumeCheck);
    on<RideScreensEvent>(_onRideScreens);
    on<UpdateOfflineEvent>(_onUpdateOffline);
    _rideScreens.addListener(_rideScreensChanged);
    AppUpdate.wentOffline.addListener(_updateWentOffline);
  }

  void _rideScreensChanged() {
    if (!isClosed) add(RideScreensEvent(_rideScreens.value));
  }

  void _updateWentOffline() {
    if (!isClosed) add(UpdateOfflineEvent());
  }

  @override
  Future<void> close() {
    _rideScreens.removeListener(_rideScreensChanged);
    AppUpdate.wentOffline.removeListener(_updateWentOffline);
    return super.close();
  }

  /// an3-1223 item 1: AppUpdate already told the server and stopped the
  /// service; the home screen stops saying online.
  void _onUpdateOffline(UpdateOfflineEvent e, Emitter emit) {
    if (!isOnline && !_keptForRide) return;
    isOnline = false;
    _keptForRide = false;
    emit(UpdateOfflineState(seq: ++_failSeq));
  }

  /// an3-1223 item 1: the required-update screen came up while going online
  /// (a restore on opening the app, or a toggle in flight) — the GO may have
  /// reached the server after AppUpdate's "offline". Offline again, the
  /// server too; nothing else to say (the update screen covers the app).
  /// True when it did.
  Future<bool> _offlineForUpdate(Emitter emit) async {
    if (!AppUpdate.wall.value) return false;
    await _tellOffline();
    await _goOfflineLocally();
    _keptForRide = false;
    emit(UpdateOfflineState(seq: ++_failSeq));
    return true;
  }

  /// Tells the server "offline". an3-1223 item 11c: when it does not get
  /// there (no connection, a timeout, a 5xx) it is told again in the
  /// background until it does ([OfflineRetry]) — the captain is offline
  /// here at once either way. The reply; empty when none came.
  static Future<Map<String, dynamic>> _tellOffline() async {
    Map<String, dynamic>? res;
    try {
      res = await DriverApiService.setOnline(false);
    } catch (_) {}
    OfflineRetry.note(res);
    return res ?? const {};
  }

  // ── Item 13: a ride's location is never stopped by an online gate ─────────
  //
  // The online service ("You're online") also sends the position while the
  // app is minimised during a ride: the rider's map of the car, and a round
  // trip's extra km, come from it. A captain who reopened the app mid-ride
  // and met a gate (documents expired, low wallet, pass required, the cancel
  // limit, an old "online" …) was put offline — and the service was stopped
  // with it, so the rider's map froze for the rest of the ride. Gates stop
  // NEW rides only (the server keeps them from being offered); while a ride
  // is in progress the service keeps running, started again if need be, and
  // it stops once the ride is over if the captain is still offline.

  /// Whether a ride is in progress now: the server's word, or — when it
  /// cannot be asked — whether a ride screen is open.
  Future<bool> _rideOn() async => await rideInProgressNow() ?? _rideScreens.value;

  /// Keeps (or starts) the online service for the ride's location. Bug 11:
  /// the service is told a ride is on (its position every 4 s, not 16 s) and
  /// that the captain is offline (not "You're online · waiting …").
  Future<void> _trackRide() async {
    _keptForRide = true;
    await _startService(forRide: true);
  }

  /// Offline here: the service runs only while a ride is in progress —
  /// started when one is, stopped (and the server told "offline") once the
  /// ride it was kept for is over. No answer from the server: as it is.
  Future<void> _syncRideTracking() async {
    final on = await rideInProgressNow();
    if (isOnline || toggling.value) return;
    if (on == true) {
      await _trackRide();
    } else if (on == false && _keptForRide && !_rideScreens.value) {
      _keptForRide = false;
      await _tellOffline();
      try { await RideAlertService.stop(); } catch (_) {}
    }
  }

  Future<void> _onRideScreens(RideScreensEvent e, Emitter emit) async {
    if (isOnline || toggling.value) return; // online: the service runs anyway
    // Opened: a ride in progress has its location carried while minimised.
    // The last one closed: the service kept for it can stop.
    if (e.open || _keptForRide) await _syncRideTracking();
  }

  /// Whether "online" may be restored by itself: the driver was online on
  /// this phone within [OnlineSeen.maxGap], or has a ride in progress (which
  /// always resumes, as before) — not a booking accepted for later.
  Future<bool> _mayRestoreOnline() async {
    if (await OnlineSeen.isRecent()) return true;
    return hasActiveRide();
  }

  /// Online too long ago to restore: offline here and on the server, said once.
  Future<void> _restoreExpired(Emitter emit) async {
    await _goOfflineLocally();
    await _tellOffline();
    emit(OnlineRestoreExpiredState(seq: ++_failSeq));
  }

  Future<void> _onResumeCheck(ResumeCheckEvent e, Emitter emit) async {
    try {
      if (!isOnline) {
        // Offline here, but on a ride (item 13): its location goes on — the
        // service starts again if the phone stopped it meanwhile.
        if (!toggling.value && (_rideScreens.value || _keptForRide)) await _syncRideTracking();
        return;
      }
      // A GO / "Go offline" on its way: that decides.
      if (toggling.value) return;
      // Item 14: away long enough for the server to have set a silent captain
      // offline — what it says now, said plainly.
      if (e.away >= serverCheckAfterAway) {
        final s = await _serverOnline();
        if (s != null && !s.online && isOnline && !toggling.value) {
          await _goOfflineLocally();
          await _offlineByServer(emit, s);
          return;
        }
      }
      if (await _mayRestoreOnline()) return;
      if (!isOnline || toggling.value) return;
      await _restoreExpired(emit);
    } finally {
      checkingServer = false;
    }
  }

  /// The server's online state, from the profile; null when it cannot be read.
  static Future<ServerOnline?> _serverOnline() async {
    try {
      return ServerOnline.of(await DriverApiService.getProfile());
    } catch (_) {
      return null;
    }
  }

  /// Item 14: the server has this captain offline while the app said online
  /// (already offline here — see the callers): the server is told too, so a
  /// later position cannot bring them back behind a screen that says offline,
  /// and the captain is told why, with Go online.
  Future<void> _offlineByServer(Emitter emit, ServerOnline s) async {
    await _tellOffline();
    final text = s.cancelLimit ? cancelLimitOfflineText : s.auto ? appClosedOfflineText : serverOfflineText;
    emit(ServerOfflineState(text.tr, seq: ++_failSeq, appClosed: s.auto && !s.cancelLimit));
  }

  Future<void> _onServerOffline(ServerOfflineEvent e, Emitter emit) async {
    // Already offline here, or a GO / "Go offline" on its way: that decides.
    if (!isOnline || toggling.value) return;
    // Told to the server too, so a later position cannot put the driver back
    // online behind a screen that says offline.
    await _tellOffline();
    await _goOfflineLocally();
    emit(ServerOfflineState((e.cancelLimit ? cancelLimitOfflineText : e.auto ? serverOfflineAutoText : serverOfflineText).tr, seq: ++_failSeq));
  }

  Future<void> _onLoad(LoadHomeDataEvent e, Emitter emit) async {
    emit(HomeLoading());
    // Restore the driver's online status (survives the home screen being rebuilt
    // after a ride — it must NOT auto-go-offline; only manual toggle changes it).
    try {
      final prefs = await SharedPreferences.getInstance();
      isOnline = prefs.getBool('driver_online') ?? false;
    } catch (_) {}
    DriverModel d;
    ServerOnline? server;
    try {
      final res = await DriverApiService.getProfile();
      server = ServerOnline.of(res);
      final data = res['driver'] as Map<String, dynamic>?;
      d = data != null ? DriverModel.fromApi(data) : (driver ?? DriverModel.fromApi(const {}));
    } catch (_) {
      // Keep whatever was last loaded rather than wiping the driver's own
      // name/photo/wallet off the home screen on a transient network blip.
      d = driver ?? DriverModel.fromApi(const {});
    }
    driver = d;
    // Real earnings summary (today / week / rides / distance)
    Map<String, String> s;
    try {
      final r = await DriverApiService.getEarningsSummary();
      s = {
        'today': '₹ ${r['today'] ?? 0}',
        'week': '₹${r['week'] ?? 0}',
        'totalRides': '${r['totalRides'] ?? 0}',
        'totalDistance': '${r['todayDistance'] ?? 0} km',
        // Trips completed today (totalRides above is the all-time count).
        if (r['todayRides'] != null) 'todayRides': '${r['todayRides']}',
        if (r['error'] == null) 'loaded': '1',
      };
    } catch (_) {
      s = {'today': '₹ 0', 'week': '₹0', 'totalRides': '0', 'totalDistance': '0 km'};
    }
    summary = s;
    // Item 14: "online" here, but the server set the captain offline while
    // the app was closed (or support / the cancel limit did): offline here
    // before the screen ever shows "online", then said plainly, with Go
    // online — not quietly put back online as if nothing had happened.
    final offlineOnServer = isOnline && !toggling.value && server != null && !server.online;
    if (offlineOnServer) await _goOfflineLocally();
    emit(HomeLoaded(d, s));
    if (offlineOnServer) {
      await _offlineByServer(emit, server);
      return;
    }
    // Reopened while online (the app had been killed): the background service
    // died with it and the server may have timed the driver out. Nothing used
    // to restart either, so the toggle said "online" while no request could
    // arrive once the app was minimised.
    // Only when the driver was online within the last 30 minutes (or has a
    // ride on): a driver who closed the app last night is not put back
    // online by opening it this morning.
    if (isOnline) {
      if (await _mayRestoreOnline()) {
        await _restoreOnline(emit);
      } else {
        await _restoreExpired(emit);
      }
    }
  }

  Future<void> _restoreOnline(Emitter emit) async {
    // an3-1223 item 1: not back online behind the required-update screen.
    if (AppUpdate.wall.value) {
      await _goOfflineLocally();
      emit(UpdateOfflineState(seq: ++_failSeq));
      return;
    }
    await OfflineRetry.stop();
    try {
      final pos = await LocationService.getCurrentLocation();
      // Fix 1: the location became "Approximate" meanwhile — nothing to
      // dispatch on. Offline (the server too), and the way to fix it.
      if (await LocationService.isApproximate()) {
        await _goOfflineLocally();
        await _tellOffline();
        emit(PreciseLocationNeededState(seq: ++_failSeq));
        return;
      }
      final res = await DriverApiService.setOnline(true, pos?.latitude, pos?.longitude, pos?.isMocked ?? false);
      // C8: documents expired since the driver went online: offline, and
      // which ones.
      if ((res['code'] ?? '') == docsExpiredCode) {
        await _goOfflineLocally();
        emit(DocsExpiredState(expiredDocsOf(res), seq: ++_failSeq));
        return;
      }
      if (res['accountHold'] == true || res['faceVerificationRequired'] == true) {
        // Refused now: show it, and stop claiming to be online.
        await _goOfflineLocally();
        if (res['accountHold'] == true) {
          final msg = (res['error'] ?? '').toString();
          emit(AccountHoldState(
            msg.isNotEmpty ? msg : 'Your account is on hold. Please contact support.'.tr,
            kind: (res['holdKind'] ?? 'manual').toString(),
            seq: ++_holdSeq,
          ));
        } else {
          emit(FaceVerificationLockedState((res['faceVerificationReason'] ?? 'mismatch').toString()));
        }
        return;
      }
      // Batch D8: reopened while online after reaching today's cancel limit.
      if ((res['code'] ?? '') == cancelLimitCode) {
        await _goOfflineLocally();
        emit(GoOnlineFailedState(cancelLimitText(res), seq: ++_failSeq, code: cancelLimitCode));
        return;
      }
      // Reopened while online, but the shared vehicle is with another driver
      // now (or no longer shared with this one): offline, and say why.
      final vehicle = vehicleOnlineRefusal(res);
      if (vehicle != null) {
        await _goOfflineLocally();
        emit(GoOnlineFailedState(goOnlineRefusedText(res), seq: ++_failSeq, code: vehicle));
        return;
      }
      // Reopened while online, but the wallet fell below the minimum (or a
      // pass is now required): offline, and the way back.
      final gate = OnlineGate.fromResponse(res);
      if (gate != null) {
        await _goOfflineLocally();
        emit(OnlineGateRefusedState(gate, seq: ++_failSeq));
        return;
      }
    } catch (_) {/* network blip: the service still polls, and the next toggle re-posts */}
    if (!await _startService()) {
      // No alerts could arrive: say so instead of showing "online".
      await _goOfflineLocally();
      await _tellOffline();
      emit(GoOnlineFailedState(RideAlertService.lastStartFailure ?? goOnlineNoServiceText, seq: ++_failSeq,
          code: _startFailureCode()));
      return;
    }
    if (await _offlineForUpdate(emit)) return;
    // Restored: online as of now (the service serves "online" again).
    _keptForRide = false;
    await OnlineSeen.touch(force: true);
  }

  Future<void> _goOfflineLocally() async {
    isOnline = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('driver_online', false);
    } catch (_) {}
    await OnlineSeen.clear();
    // Item 13: offline stops NEW rides only. During a ride the service keeps
    // carrying its location (started if the app was reopened without it).
    if (await _rideOn()) {
      await _trackRide();
      return;
    }
    _keptForRide = false;
    try { await RideAlertService.stop(); } catch (_) {}
  }

  Future<void> _onToggle(ToggleOnlineEvent e, Emitter emit) async {
    try {
      await _toggle(e, emit);
    } finally {
      toggling.value = false;
    }
  }

  Future<void> _toggle(ToggleOnlineEvent e, Emitter emit) async {
    // Going online specifically can be refused server-side (face verification
    // lock) — check that BEFORE touching local state or the foreground
    // service, so a refusal doesn't leave the UI showing "online" anyway.
    String? zoneChangedTo;
    if (e.isOnline) {
      // Ride requests reach a minimised app only as notifications: with them
      // blocked, "online" would mean requests that never ring. Asked for
      // here (Android 13+); refused, the driver stays offline and is shown
      // how to turn them on — before the server is told anything.
      if (!await RideAlertService.notificationsAllowed()) {
        emit(GoOnlineFailedState(notificationsOffText, seq: ++_failSeq, code: notificationsOffCode));
        return;
      }
      // 11c: an "offline" still being retried must not land after this GO.
      await OfflineRetry.stop();
      try {
        // No fix yet → send none. A made-up point (this used to be Ahmedabad)
        // put the driver in another city for dispatch until the first ping.
        final pos = await LocationService.getCurrentLocation();
        // Fix 1: location allowed only as "Approximate" (Android 12+). The
        // service started anyway, and dispatch matched riders to a point a
        // kilometre or more off. Explain and offer Settings; not online.
        if (await LocationService.isApproximate()) {
          emit(PreciseLocationNeededState(seq: ++_failSeq));
          return;
        }
        final res = await DriverApiService.setOnline(true, pos?.latitude, pos?.longitude, pos?.isMocked ?? false);
        if (res['accountHold'] == true) {
          final msg = (res['error'] ?? '').toString();
          emit(AccountHoldState(
            msg.isNotEmpty ? msg : 'Your account is on hold. Please contact support.'.tr,
            kind: (res['holdKind'] ?? 'manual').toString(),
            seq: ++_holdSeq,
          ));
          return;
        }
        if (res['faceVerificationRequired'] == true) {
          emit(FaceVerificationLockedState((res['faceVerificationReason'] ?? 'mismatch').toString()));
          return;
        }
        // C8: a licence / RC / insurance … has expired: which ones, and the
        // way to the documents page.
        if ((res['code'] ?? '') == docsExpiredCode) {
          emit(DocsExpiredState(expiredDocsOf(res), seq: ++_failSeq));
          return;
        }
        // Refused by an admin rule (low wallet / pass required): the sheet
        // with the way out, not just a line of text.
        final gate = OnlineGate.fromResponse(res);
        if (gate != null) {
          emit(OnlineGateRefusedState(gate, seq: ++_failSeq));
          return;
        }
        if (res['error'] != null) {
          // Refused, or no answer (an HTML error page, a 5xx): still offline.
          emit(GoOnlineFailedState(goOnlineRefusedText(res), seq: ++_failSeq,
              code: (res['code'] ?? '') == cancelLimitCode ? cancelLimitCode : vehicleOnlineRefusal(res)));
          return;
        }
        final z = (res['zoneChangedTo'] ?? '').toString();
        if (z.isNotEmpty) zoneChangedTo = z;
      } catch (_) {
        // Timed out / no connection: the server never put us online.
        emit(GoOnlineFailedState(goOnlineNoNetworkText, seq: ++_failSeq));
        return;
      }
      // The online service is what delivers requests while minimised, and it
      // cannot run without location permission: no service, no "online".
      if (!await _startService()) {
        await _tellOffline();
        await _goOfflineLocally();
        emit(GoOnlineFailedState(RideAlertService.lastStartFailure ?? goOnlineNoServiceText, seq: ++_failSeq,
          code: _startFailureCode()));
        return;
      }
      if (await _offlineForUpdate(emit)) return;
    } else {
      // C6: not during a ride (at the pickup, under way, or accepted and due
      // within the hour) — the rider is waiting for this driver. A booking
      // accepted for later does not hold the captain (hasActiveRide). Asked
      // first; the server refuses too (409 ACTIVE_RIDE). Unknown (no
      // connection): the server decides.
      if (await hasActiveRide()) {
        emit(ActiveRideBlockedState(seq: ++_failSeq));
        return;
      }
      final res = await _tellOffline();
      if (isActiveRideRefusal(res)) {
        emit(ActiveRideBlockedState(seq: ++_failSeq));
        return;
      }
    }

    isOnline = e.isOnline;
    _keptForRide = false;
    // Persist so it survives navigation/app restarts
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('driver_online', e.isOnline);
    } catch (_) {}
    // When the driver was last online (fix 5): restored on reopen only if recent.
    if (e.isOnline) {
      await OnlineSeen.touch(force: true);
    } else {
      await OnlineSeen.clear();
    }
    // Stop the foreground service when going offline (going online started it
    // above, before anything said "online").
    if (!e.isOnline) {
      try { await RideAlertService.stop(); } catch (_) {}
    }
    emit(OnlineStatusChanged(e.isOnline, zoneChangedTo: zoneChangedTo));
  }
}
