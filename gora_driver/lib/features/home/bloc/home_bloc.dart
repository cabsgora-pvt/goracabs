import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../services/ride_alert_service.dart';
import '../../../l10n/l10n.dart';
import '../../wallet/online_gate.dart';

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
  ServerOfflineEvent({this.auto = false});
  @override List<Object?> get props => [auto];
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
  /// (VEHICLE_IN_USE / VEHICLE_SHARE_REMOVED): the screen then offers My vehicles.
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
  ServerOfflineState(this.message, {this.seq = 0});
  @override List<Object?> get props => [message, seq];
}

const serverOfflineAutoText =
    'Your location stopped reaching Gora for a while, so you were taken offline. Turn on location, then press GO to get rides again.';
const serverOfflineText = 'You were taken offline. Press GO to get rides again.';

/// Why going online failed, for the driver.
const goOnlineNoNetworkText = 'Could not reach Gora, so you are still offline. Check your internet and try again.';

/// GO refused on the phone: notifications are blocked for the app.
const notificationsOffCode = 'NOTIFICATIONS_OFF';
const notificationsOffText =
    'You are still offline: notifications are off for Gora Captain, so ride requests could not ring. Turn on notifications, then go online again.';
const goOnlineNoServiceText =
    'You are still offline: ride alerts need location access. Allow location (and notifications) for Gora Captain, then go online again.';

/// A refusal of going online that is about the vehicle, not the driver:
/// 409 VEHICLE_IN_USE (a shared car another driver is online with right now)
/// or VEHICLE_SHARE_REMOVED (its owner took this driver's access away).
String? vehicleOnlineRefusal(Map<String, dynamic> res) {
  final c = (res['code'] ?? '').toString();
  return c == 'VEHICLE_IN_USE' || c == 'VEHICLE_SHARE_REMOVED' ? c : null;
}

/// The line for a server refusal of going online.
///
/// The two vehicle refusals are shown as the server words them — it names the
/// plate and who is driving it ("RJ19AB1234 is being driven by Ramesh right
/// now …") — not behind "Could not go online:". The server writes English, so
/// Hindi gets the same meaning in Hindi.
String goOnlineRefusedText(Map<String, dynamic> res) {
  final e = (res['error'] ?? '').toString().trim();
  final own = !L10n.isHindi && e.isNotEmpty;
  switch (vehicleOnlineRefusal(res)) {
    case 'VEHICLE_IN_USE':
      return own ? e : 'Another driver is online with this vehicle right now. Go online once they go offline, or switch vehicles in My vehicles.'.tr;
    case 'VEHICLE_SHARE_REMOVED':
      return own ? e : 'The owner has removed your access to this vehicle. Choose another vehicle in My vehicles.'.tr;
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

  @override
  void add(HomeEvent event) {
    if (event is ToggleOnlineEvent) {
      // Set here, synchronously: the handler itself starts a little later.
      if (toggling.value) return;
      toggling.value = true;
    }
    super.add(event);
  }

  /// Starts the online service. A phone with no such plugin (a test, a
  /// non-Android build) has nothing to start, which is not a failure; the
  /// plugin saying it could not start is.
  static Future<bool> _startService() async {
    try {
      return await RideAlertService.start();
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

  HomeBloc() : super(HomeInitial()) {
    on<LoadHomeDataEvent>(_onLoad);
    on<ToggleOnlineEvent>(_onToggle);
    on<ServerOfflineEvent>(_onServerOffline);
  }

  Future<void> _onServerOffline(ServerOfflineEvent e, Emitter emit) async {
    // Already offline here, or a GO / "Go offline" on its way: that decides.
    if (!isOnline || toggling.value) return;
    // Told to the server too, so a later position cannot put the driver back
    // online behind a screen that says offline.
    try { await DriverApiService.setOnline(false); } catch (_) {}
    await _goOfflineLocally();
    emit(ServerOfflineState((e.auto ? serverOfflineAutoText : serverOfflineText).tr, seq: ++_failSeq));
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
    try {
      final res = await DriverApiService.getProfile();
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
    emit(HomeLoaded(d, s));
    // Reopened while online (the app had been killed): the background service
    // died with it and the server may have timed the driver out. Nothing used
    // to restart either, so the toggle said "online" while no request could
    // arrive once the app was minimised.
    if (isOnline) await _restoreOnline(emit);
  }

  Future<void> _restoreOnline(Emitter emit) async {
    try {
      final pos = await LocationService.getCurrentLocation();
      final res = await DriverApiService.setOnline(true, pos?.latitude, pos?.longitude);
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
      try { await DriverApiService.setOnline(false); } catch (_) {}
      emit(GoOnlineFailedState(RideAlertService.lastStartFailure ?? goOnlineNoServiceText, seq: ++_failSeq,
          code: _startFailureCode()));
    }
  }

  Future<void> _goOfflineLocally() async {
    isOnline = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('driver_online', false);
    } catch (_) {}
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
      try {
        // No fix yet → send none. A made-up point (this used to be Ahmedabad)
        // put the driver in another city for dispatch until the first ping.
        final pos = await LocationService.getCurrentLocation();
        final res = await DriverApiService.setOnline(true, pos?.latitude, pos?.longitude);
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
        // Refused by an admin rule (low wallet / pass required): the sheet
        // with the way out, not just a line of text.
        final gate = OnlineGate.fromResponse(res);
        if (gate != null) {
          emit(OnlineGateRefusedState(gate, seq: ++_failSeq));
          return;
        }
        if (res['error'] != null) {
          // Refused, or no answer (an HTML error page, a 5xx): still offline.
          emit(GoOnlineFailedState(goOnlineRefusedText(res), seq: ++_failSeq, code: vehicleOnlineRefusal(res)));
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
        try { await DriverApiService.setOnline(false); } catch (_) {}
        await _goOfflineLocally();
        emit(GoOnlineFailedState(RideAlertService.lastStartFailure ?? goOnlineNoServiceText, seq: ++_failSeq,
          code: _startFailureCode()));
        return;
      }
    } else {
      try { await DriverApiService.setOnline(false); } catch (_) {}
    }

    isOnline = e.isOnline;
    // Persist so it survives navigation/app restarts
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('driver_online', e.isOnline);
    } catch (_) {}
    // Stop the foreground service when going offline (going online started it
    // above, before anything said "online").
    if (!e.isOnline) {
      try { await RideAlertService.stop(); } catch (_) {}
    }
    emit(OnlineStatusChanged(e.isOnline, zoneChangedTo: zoneChangedTo));
  }
}
