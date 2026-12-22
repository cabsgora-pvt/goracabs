import 'dart:async';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import '../../../l10n/l10n.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../providers/driver_provider.dart';
import '../../account/service_prefs.dart' show servicesSummaryOf;
import '../../../services/alert_launch.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_guard.dart';
import '../../../services/location_service.dart';
import '../../../services/online_seen.dart';
import '../../../services/push_open.dart';
import '../../../services/ride_alert_service.dart';
import '../../../services/device_channel.dart';
import '../../../widgets/status_banners.dart';
import '../../earnings/pages/earnings_page.dart';
import '../../history/pages/trip_detail_page.dart';
import '../../history/ride_record.dart';
import '../../ride/pages/emergency_actions_page.dart';
import '../../ride/pages/incoming_requests_page.dart';
import '../../ride/pages/on_ride_page.dart';
import '../../ride/pages/rental_progress_page.dart';
import '../../ride/pages/hire_progress_page.dart';
import '../../ride/pages/delivery_progress_page.dart';
import '../../ride/widgets/ride_shell.dart';
import '../../ride/logic/share_location.dart';
import '../../../models/models.dart';
import '../../wallet/pages/wallet_page.dart';
import '../../wallet/widgets/add_balance_sheet.dart';
import '../../wallet/online_gate.dart';
import '../widgets/alert_permission_dialogs.dart';
import '../widgets/driver_island.dart';
import '../widgets/go_home_tile.dart';
import '../widgets/home_overlays.dart';
import '../widgets/home_popup.dart';
import '../widgets/ride_check_sheet.dart';
import '../widgets/zone_ask_host.dart';
import '../../account/pages/face_reverify_page.dart';
import '../../account/pages/sos_page.dart' show sosConfirmText;
import '../../../services/location_ping.dart';
import '../bloc/home_bloc.dart';
import '../logic/feed_status.dart';
import '../logic/home_map_feed.dart';
import '../logic/home_sounds.dart';
import '../logic/ride_check.dart';
import '../logic/screen_awake.dart';
import 'account_host_page.dart';
import 'map_placeholder.dart';
import 'rides_tab.dart';
import '../../vehicles/my_vehicles_page.dart';

/// The home screen: the live map (Home tab) and the bookings this driver got
/// (Rides tab). Account opens from the avatar, Earnings from the island and
/// from Account.
class HomePage extends StatefulWidget {
  static const route = '/home';
  const HomePage({super.key});
  /// Tests: forget that this launch already auto-opened the active ride.
  @visibleForTesting
  static void resetRideResume() {
    _ActiveRideResumerState._autoResumed = false;
    _ActiveRideResumerState._resumedId = null;
  }
  @override State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  int _tab = 0;
  /// The Rides tab is built on first visit, and fresh on each visit after
  /// (so a ride finished since shows).
  bool _ridesBuilt = false;
  int _ridesGen = 0;
  late final HomeBloc _bloc;
  late final HomeMapFeed _feed;
  final MapFollow _follow = MapFollow();
  Timer? _awakeTimer;
  /// When the app went to the background (paused / hidden); null in front.
  DateTime? _awaySince;

  @override
  void initState() {
    super.initState();
    _bloc = HomeBloc()..add(LoadHomeDataEvent());
    _feed = HomeMapFeed()..start();
    WidgetsBinding.instance.addObserver(this);
    ScreenAwake.reset();
    // A ride screen opened over home (or closed) changes whether the screen
    // must stay on; RideShell has no listener, so look every few seconds.
    _awakeTimer = Timer.periodic(const Duration(seconds: 5), (_) => _syncAwake());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<DriverProvider>().loadProfile();
      // A push tapped while the app was closed (a lost item report) opens now.
      if (mounted) PushOpen.homeReady(this);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _awakeTimer?.cancel();
    _feed.dispose();
    _follow.dispose();
    _bloc.close();
    PushOpen.homeGone(this);
    // Signed out / replaced: the screen may sleep.
    ScreenAwake.set(false);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _syncAwake(state);
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) _awaySince ??= DateTime.now();
    if (state == AppLifecycleState.resumed) {
      // Back in front: still online only if the driver was online recently
      // (fix 5), and the location switch as it is now (fix 2). Away a while:
      // the server's own online state too (item 14).
      final since = _awaySince;
      _awaySince = null;
      _bloc.add(ResumeCheckEvent(away: since == null ? Duration.zero : DateTime.now().difference(since)));
      if (GpsWatch.watching) unawaited(GpsWatch.check());
    }
  }

  void _syncAwake([AppLifecycleState? state]) {
    ScreenAwake.update(
      online: _bloc.isOnline,
      onRide: RideShell.tripOpen,
      lifecycle: state ?? WidgetsBinding.instance.lifecycleState,
    );
  }

  void _openTab(int i) {
    setState(() {
      if (i == 1 && (_tab != 1 || !_ridesBuilt)) {
        _ridesBuilt = true;
        _ridesGen++;
      }
      _tab = i;
    });
  }

  // ── Actions shared by the tabs ────────────────────────────────────────────

  Future<void> _toggleOnline(bool online) async {
    // A GO / "Go offline" already on its way: the tap is ignored (a double
    // tap used to start two flows at once). Location is "while using the
    // app" only: GO asks for it (with the explanation first, see
    // LocationService.explainBeforeAsk) and starts the online service from
    // this screen, which keeps it while the app is minimised.
    if (_bloc.toggling.value) return;
    if (!online) feedBlock.value = null;
    _bloc.add(ToggleOnlineEvent(online));
  }

  /// The wallet's own top-up flow (Razorpay sheet), straight from home.
  Future<void> _topUp() async {
    final dp = context.read<DriverProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final newBalance = await showAddBalanceSheet(context, phone: dp.phone);
    if (newBalance == null || !mounted) return;
    await dp.loadProfile();
    messenger.showSnackBar(SnackBar(
      content: Text('Money added. Wallet balance ₹{amount}'.trf({'amount': newBalance.toStringAsFixed(2)})),
      backgroundColor: Cap.green,
    ));
  }

  void _openAccount() => Navigator.push(context, MaterialPageRoute(builder: (_) => const AccountHostPage()));
  void _openEarnings() => Navigator.push(context, MaterialPageRoute(builder: (_) => const EarningsPage()));
  void _openWallet() => Navigator.push(context, MaterialPageRoute(builder: (_) => const WalletPage()));
  /// Home SOS: opening the emergency screen alerts the safety team at once (as
  /// on a ride), so off a ride — where a pocket tap is likelier than a real
  /// emergency — it asks first.
  Future<void> _openSos() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('home_sos_confirm'),
        icon: const Icon(Icons.sos_rounded, color: Colors.red, size: 36),
        title: Text('Send an SOS alert?'.tr),
        // C4: no promise that someone calls back — 112 is the sure way.
        content: Text(sosConfirmText.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          FilledButton(
            key: const ValueKey('home_sos_send'),
            style: FilledButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Send SOS'.tr),
          ),
        ],
      ),
    );
    if (go == true && mounted) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => const EmergencyActionsPage()));
    }
  }
  void _openRide(LastTrip last) {
    final raw = last.ride;
    if (raw == null) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => TripDetailPage.record(ride: RideRecord(raw))));
  }

  void _explain(String id) {
    final dp = context.read<DriverProvider>();
    showIslandExplainer(context, id, rate: acceptanceRate(dp.data?['dispatchStats']), rating: dp.rating);
  }

  /// "Check if I can get rides".
  Future<void> _openCheck() {
    final dp = context.read<DriverProvider>();
    return showRideCheck(
      context,
      env: RideCheckEnv(
        health: probeHealth,
        location: probeLocation,
        isOnline: () => _bloc.isOnline,
        feedBlockKind: () => feedBlock.value?.kind,
        profile: () async {
          await dp.loadProfile();
          return dp.data;
        },
        walletBalance: () => dp.balanceLoaded ? dp.walletBalance : null,
        walletRule: loadWalletRule,
        zone: () async {
          if (_feed.position == null) {
            // No fix from the map yet: the last one the phone has, if any
            // (nothing here turns GPS on or opens settings).
            final p = LocationService.recentFix(maxAge: const Duration(minutes: 2)) ??
                await Geolocator.getLastKnownPosition().catchError((_) => null);
            if (p != null) _feed.setPosition(LatLng(p.latitude, p.longitude));
          }
          await _feed.refreshZone();
          return (status: _feed.zoneStatus, map: _feed.zoneMap, hasPosition: _feed.position != null);
        },
        // Notifications, full-screen alerts, battery:
        // read on an Android phone only.
        alertSettings: rideCheckAlertsApply() ? probeAlertSettings : null,
      ),
      actions: RideCheckActions(
        goOnline: () {
          _openTab(0);
          _toggleOnline(true);
        },
        topUp: _topUp,
        showMap: () {
          _openTab(0);
          _follow.recenter();
        },
        faceReason: (dp.data?['faceVerificationReason'] ?? 'mismatch').toString(),
      ),
    );
  }

  void _onState(BuildContext context, HomeState state) {
    if (state is PreciseLocationNeededState) {
      // Fix 1: "Approximate" location — why precise is needed, and Settings.
      unawaited(showPreciseLocationDialog(context));
    } else if (state is DocsExpiredState) {
      // C8: which documents expired, and the way to update them.
      unawaited(showDocsExpiredDialog(context, state.docs));
    } else if (state is ActiveRideBlockedState) {
      // C6: no going offline during a ride.
      unawaited(showActiveRideBlocked(context));
    } else if (state is OnlineRestoreExpiredState) {
      // Fix 5: reopened long after the driver was last online.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('online_restore_expired'),
        content: Text(onlineRestoreExpiredText.tr),
        duration: const Duration(seconds: 6),
      ));
    } else if (state is FaceVerificationLockedState) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => FaceReverifyPage(reason: state.reason)));
    } else if (state is AccountHoldState) {
      // Refresh so the red hold banner shows on the map too.
      context.read<DriverProvider>().loadProfile();
      showAccountHoldDialog(context, state.message);
    } else if (state is OnlineGateRefusedState) {
      // Low wallet / Captain Pass only: add balance (then GO again) or get a pass.
      showOnlineGateSheet(context, state.gate,
          phone: context.read<DriverProvider>().phone, goOnline: () => _toggleOnline(true));
    } else if (state is GoOnlineFailedState && state.code == notificationsOffCode) {
      // Notifications blocked: no request could ring. Why, and the way there.
      unawaited(showNotificationsOffDialog(context, state.message));
    } else if (state is GoOnlineFailedState && state.code == cancelLimitCode) {
      // Batch D8: today's cancel limit — nothing to fix today, just why.
      unawaited(showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          key: const Key('cancel_limit_dialog'),
          title: Text('Daily cancel limit reached'.tr),
          content: Text(state.message),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text('OK'.tr))],
        ),
      ));
    } else if (state is GoOnlineFailedState && state.code != null) {
      // About the vehicle (shared with another driver who is online with it,
      // or taken back by its owner): the server's own words, and the way out.
      showVehicleOnlineRefusal(context, state.message);
    } else if (state is ServerOfflineState) {
      // Taken offline by the server: why, and GO from right here.
      unawaited(showServerOfflineDialog(context, state.message,
          appClosed: state.appClosed, onGoOnline: () => _toggleOnline(true)));
    } else if (state is GoOnlineFailedState) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('go_online_failed'),
        content: Text(state.message.tr),
        backgroundColor: Cap.red,
        duration: const Duration(seconds: 6),
      ));
    } else if (state is OnlineStatusChanged && state.zoneChangedTo != null) {
      context.read<DriverProvider>().loadProfile();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Your zone changed to {zone}'.trf({'zone': state.zoneChangedTo}))),
      );
    }
    if (state is OnlineStatusChanged) {
      // The chime once the change really happened — GO, "Go offline", or the
      // ride check's "Go online".
      unawaited(state.isOnline ? HomeSounds.playOnline() : HomeSounds.playOffline());
      if (state.isOnline && _feed.zoneStatus.isOutside && state.zoneChangedTo == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('online_outside_zone'),
          content: Text("You're online, but outside every service zone. Move into your zone to get ride requests.".tr),
          backgroundColor: Cap.red,
          duration: const Duration(seconds: 6),
        ));
      }
    }
    _syncAwake();
    // Online for the first time on this phone: say (once, with the reason)
    // how to leave the app out of battery optimisation, so the online service
    // keeps alerting requests with the screen off.
    if (state is OnlineStatusChanged && state.isOnline) {
      unawaited(() async {
        await BatteryOptimisation.askOnce(context);
        // Android 14+: full-screen alerts switched off for the app — a
        // request on a locked phone is then only a small banner.
        if (context.mounted) await maybeAskFullScreenAlerts(context);
      }());
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _bloc,
      child: BlocConsumer<HomeBloc, HomeState>(
        listener: _onState,
        builder: (context, state) {
          return PopScope(
            // If we're not on Home tab, intercept back → switch to Home tab (index 0).
            // If we're already on Home → allow system to close app.
            canPop: _tab == 0,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              if (_tab != 0) {
                setState(() => _tab = 0);
              } else {
                SystemNavigator.pop();
              }
            },
            child: Scaffold(
              body: IndexedStack(index: _tab, children: [
                _HomeTab(
                  homeBloc: _bloc,
                  feed: _feed,
                  follow: _follow,
                  onToggleOnline: _toggleOnline,
                  onTopUp: _topUp,
                  onOpenAccount: _openAccount,
                  onOpenRides: () => _openTab(1),
                  onOpenCheck: _openCheck,
                  onSos: _openSos,
                  islandActions: IslandActions(
                    onEarnings: _openEarnings,
                    onRides: () => _openTab(1),
                    onWallet: _openWallet,
                    onLastRide: _openRide,
                    onExplain: _explain,
                  ),
                ),
                if (_ridesBuilt)
                  RidesTab(key: ValueKey('rides_$_ridesGen'), onCheck: _openCheck)
                else
                  const SizedBox.shrink(),
              ]),
              bottomNavigationBar: _BottomNav(tab: _tab, onTap: _openTab),
            ),
          );
        },
      ),
    );
  }
}

/// Item 14: the tip under "set offline because the app was closed", while the
/// phone still optimises Gora Captain's battery (English; `.tr`).
const appClosedBatteryTip =
    'Your phone may be closing Gora Captain to save battery. To stay online, set Gora Captain to "Don\'t optimise" (or "Unrestricted") in the battery settings.';

/// Taken offline by the server — while the app was closed (item 14), or for
/// another reason: [message] says which, and "Go online" ([onGoOnline]) puts
/// the captain back from right here. [appClosed]: while the phone still
/// optimises the app's battery (the likely reason it was closed), a short tip
/// and "Battery settings" too. Only in this dialog, only when it happened —
/// no reminder anywhere else.
Future<void> showServerOfflineDialog(BuildContext context, String message,
    {bool appClosed = false, required VoidCallback onGoOnline}) async {
  var batteryTip = false;
  if (appClosed) {
    try {
      batteryTip = !await BatteryOptimisation.isUnrestricted();
    } catch (_) {}
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      key: const ValueKey('server_offline_dialog'),
      title: Text("You're offline".tr),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(message),
          if (batteryTip) ...[
            const SizedBox(height: 12),
            Text(appClosedBatteryTip.tr, key: const ValueKey('server_offline_battery_tip'), style: Cap.caption(size: 13)),
          ],
        ]),
      ),
      actions: [
        if (batteryTip)
          TextButton(
            key: const ValueKey('server_offline_battery'),
            // The dialog stays: back from Settings, "Go online" is still here.
            onPressed: () async {
              try { await BatteryOptimisation.openList(); } catch (_) {}
            },
            child: Text('Battery settings'.tr),
          ),
        TextButton(onPressed: () => Navigator.pop(d), child: Text('OK'.tr)),
        FilledButton(
          key: const ValueKey('server_offline_go'),
          onPressed: () {
            Navigator.pop(d);
            onGoOnline();
          },
          child: Text('Go online'.tr),
        ),
      ],
    ),
  );
}

/// Fix 1: GO with location allowed only as "Approximate". Why the precise
/// location is needed, and the app's settings (where "Use precise location"
/// is). The driver stays offline.
class PreciseLocationDialog {
  PreciseLocationDialog._();
  /// Opens the app's settings. A test replaces it.
  @visibleForTesting
  static Future<void> Function() openSettings = () async {
    try { await Geolocator.openAppSettings(); } catch (_) {}
  };
}

Future<void> showPreciseLocationDialog(BuildContext context) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('precise_location_dialog'),
        icon: const Icon(Icons.my_location_rounded, color: Cap.orange, size: 32),
        title: Text('Turn on precise location'.tr),
        content: SingleChildScrollView(child: Text(preciseLocationText.tr)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Not now'.tr)),
          FilledButton(
            key: const ValueKey('precise_location_settings'),
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(PreciseLocationDialog.openSettings());
            },
            child: Text('Open settings'.tr),
          ),
        ],
      ),
    );

/// C8: going online was refused — these documents have expired. Each with
/// its expiry date, and "Update documents" (Account → Documents).
Future<void> showDocsExpiredDialog(BuildContext context, List<ExpiredDoc> docs) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('docs_expired_dialog'),
        icon: const Icon(Icons.event_busy_rounded, color: Cap.red, size: 32),
        title: Text('Documents expired'.tr),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('You can go online again once you upload the renewed documents and they are approved.'.tr),
            const SizedBox(height: 12),
            for (final d in docs)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.description_outlined, size: 18, color: Cap.red),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(d.name.tr, style: Cap.body(size: 14, weight: FontWeight.w800)),
                      if (d.expiry != null)
                        Text('Expired on {date}'.trf({'date': fmtDate(d.expiry)}), style: Cap.caption(size: 12.5)),
                    ]),
                  ),
                ]),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Later'.tr)),
          FilledButton(
            key: const ValueKey('docs_expired_open'),
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, '/documents');
            },
            child: Text('Update documents'.tr),
          ),
        ],
      ),
    );

/// Going online was refused over the vehicle: [message] as the server worded
/// it, with "My vehicles" to switch to another vehicle.
Future<void> showVehicleOnlineRefusal(BuildContext context, String message) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('vehicle_online_refused'),
        icon: const Icon(Icons.no_crash_outlined, color: Cap.red, size: 34),
        title: Text('You are still offline'.tr),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('OK'.tr)),
          FilledButton(
            key: const ValueKey('vehicle_online_refused_vehicles'),
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, MyVehiclesPage.route);
            },
            child: Text('My vehicles'.tr),
          ),
        ],
      ),
    );

class _HomeTab extends StatefulWidget {
  final HomeBloc homeBloc;
  final HomeMapFeed feed;
  final MapFollow follow;
  final Future<void> Function(bool online) onToggleOnline;
  final Future<void> Function() onTopUp;
  final VoidCallback onOpenAccount;
  final VoidCallback onOpenRides;
  final VoidCallback onOpenCheck;
  final VoidCallback onSos;
  final IslandActions islandActions;
  const _HomeTab({
    required this.homeBloc,
    required this.feed,
    required this.follow,
    required this.onToggleOnline,
    required this.onTopUp,
    required this.onOpenAccount,
    required this.onOpenRides,
    required this.onOpenCheck,
    required this.onSos,
    required this.islandActions,
  });
  @override
  State<_HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<_HomeTab> {
  bool _statsOpen = false;

  void _closeStats() {
    if (_statsOpen) setState(() => _statsOpen = false);
  }

  /// Closes the island before going wherever one of its parts leads.
  VoidCallback _fromIsland(VoidCallback? go) => () {
        _closeStats();
        go?.call();
      };

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<HomeBloc, HomeState>(
      builder: (context, state) {
        final isOnline = widget.homeBloc.isOnline;
        final summary = widget.homeBloc.summary;
        // Anything after the first load (a refusal state included) keeps the stats.
        final loaded = state is! HomeInitial && state is! HomeLoading;
        final dp = context.watch<DriverProvider>();
        final safeTop = MediaQuery.of(context).padding.top;
        final a = widget.islandActions;

        return Scaffold(
          // StackFit.expand: every visible child here is Positioned, and the
          // unpositioned ones (the online-only poller, the popup host) are
          // empty. With the default loose fit the Stack sized itself to that
          // 0x0 poller the moment the driver went online, collapsing the map
          // and both panels to nothing — a blank home screen.
          body: Stack(fit: StackFit.expand, children: [
            // Full-bleed live map, with the zone border and peak areas.
            Positioned.fill(
              child: MapPlaceholder(
                padding: EdgeInsets.only(top: safeTop + 70, bottom: 260),
                feed: widget.feed,
                follow: widget.follow,
              ),
            ),
            // Background poller for incoming ride requests (no visual change)
            if (isOnline) const _RidePoller(),
            // The admin's app-open popup, once home has drawn (no visual
            // change; like the poller it is empty and lets taps through).
            const HomePopupHost(),
            // "You are now in X Zone. Switch?" after a long stay in another
            // city (no visual change until the server asks).
            const ZoneAskHost(),
            // Bottom: resume banner · map controls (+ GO) · status sheet
            Positioned(
              left: 0, right: 0, bottom: 0,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                // Resume an in-progress ride (auto on reopen + tappable banner)
                const _ActiveRideResumer(),
                _MapControls(
                  feed: widget.feed,
                  follow: widget.follow,
                  online: isOnline,
                  busy: widget.homeBloc.toggling,
                  onGo: () => widget.onToggleOnline(true),
                  onSos: widget.onSos,
                ),
                const SizedBox(height: 12),
                _StatusSheet(
                  online: isOnline,
                  busy: widget.homeBloc.toggling,
                  onGoOffline: () => widget.onToggleOnline(false),
                  onPrefs: () => Navigator.pushNamed(context, '/preferences'),
                  onCheck: widget.onOpenCheck,
                ),
              ]),
            ),
            // Tap outside the open island closes it.
            if (_statsOpen)
              Positioned.fill(
                child: GestureDetector(
                  key: const ValueKey('island_barrier'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeStats,
                  child: const ColoredBox(color: Color(0x33000000)),
                ),
              ),
            // Top bar: avatar · today's earnings island · notifications
            Positioned(
              top: safeTop + 10, left: 14, right: 14,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                LayoutBuilder(builder: (context, box) {
                  final full = box.maxWidth;
                  return Stack(alignment: Alignment.topCenter, children: [
                    Row(children: [
                      _AvatarButton(name: dp.name, url: dp.profilePicUrl, onTap: widget.onOpenAccount),
                      const Spacer(),
                      MapCircleButton(
                        icon: Icons.notifications_none_rounded,
                        tooltip: 'Notifications'.tr,
                        onTap: () => Navigator.pushNamed(context, '/notifications'),
                      ),
                    ]),
                    DriverIsland(
                      summary: summary,
                      loaded: loaded,
                      open: _statsOpen && loaded,
                      online: isOnline,
                      fullWidth: full,
                      // Leaves room for the avatar and the bell either side.
                      collapsedWidth: (full - 2 * 62).clamp(96.0, 190.0),
                      onToggle: loaded ? () => setState(() => _statsOpen = !_statsOpen) : null,
                      onTopUp: _fromIsland(widget.onTopUp),
                      onSeeEarnings: _fromIsland(a.onEarnings),
                      actions: IslandActions(
                        onEarnings: _fromIsland(a.onEarnings),
                        onRides: _fromIsland(a.onRides),
                        onWallet: _fromIsland(a.onWallet),
                        onLastRide: (last) {
                          _closeStats();
                          a.onLastRide?.call(last);
                        },
                        onExplain: (id) => a.onExplain?.call(id),
                      ),
                      walletBalance: dp.balanceLoaded ? dp.walletBalance : null,
                      dispatchStats: dp.data?['dispatchStats'],
                      rating: dp.rating,
                    ),
                  ]);
                }),
                if (dp.hold != null) ...[
                  const SizedBox(height: 10),
                  _HoldBanner(
                    message: dp.holdMessage,
                    onTap: () => dp.hold?['kind'] == 'face'
                        ? Navigator.push(context, MaterialPageRoute(builder: (_) => FaceReverifyPage(
                            reason: (dp.data?['faceVerificationReason'] ?? 'mismatch').toString())))
                        : Navigator.pushNamed(context, '/admin-chat'),
                  ),
                ],
                // Fix 2 / C7 / fix 9: why no request can come right now.
                if (isOnline) const GpsOffBanner(),
                const MockLocationBanner(),
                const NoInternetBanner(),
                // Outside every active zone: no ride service here.
                ListenableBuilder(
                  listenable: widget.feed,
                  builder: (context, _) => widget.feed.zoneStatus.isOutside
                      ? Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: OutOfZoneBanner(online: isOnline, onTap: widget.onOpenCheck),
                        )
                      : const SizedBox.shrink(),
                ),
                if (isOnline)
                  ValueListenableBuilder<FeedBlock?>(
                    valueListenable: feedBlock,
                    builder: (context, block, _) => block == null
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: FeedBlockBanner(block: block),
                          ),
                  ),
                if (dp.isLowBalance) ...[
                  const SizedBox(height: 10),
                  TopUpBanner(
                    negative: dp.isWalletNegative,
                    onTap: () => Navigator.pushNamed(context, WalletPage.route),
                    onTopUp: widget.onTopUp,
                  ),
                ],
              ]),
            ),
          ]),
        );
      },
    );
  }
}

/// Just above the status sheet: the peak-areas legend on the left, GO in the
/// middle while offline, SOS (online only) and re-centre on the right — one
/// band, so none of them covers another, the GO button or the island.
class _MapControls extends StatelessWidget {
  final HomeMapFeed feed;
  final MapFollow follow;
  final bool online;
  /// GO / "Go offline" on its way (HomeBloc.toggling).
  final ValueListenable<bool> busy;
  final VoidCallback onGo;
  final VoidCallback onSos;
  const _MapControls({required this.feed, required this.follow, required this.online, required this.busy, required this.onGo, required this.onSos});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Align(
              alignment: Alignment.bottomLeft,
              child: ListenableBuilder(
                listenable: feed,
                builder: (context, _) => feed.peaks.isEmpty
                    ? const SizedBox.shrink()
                    : PeakLegend(window: feed.peaks.window),
              ),
            ),
          ),
          if (!online) ...[
            const SizedBox(width: 8),
            ValueListenableBuilder<bool>(
              valueListenable: busy,
              builder: (context, b, _) => _GoButton(onTap: onGo, busy: b),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Align(
              alignment: Alignment.bottomRight,
              child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (online) ...[HomeSosButton(onTap: onSos), const SizedBox(width: 10)],
                // Share sits above re-centre: a 320 px phone has no room for a
                // third button in the band while GO is showing.
                Column(mainAxisSize: MainAxisSize.min, children: [
                  // Batch D7: send someone where the captain is right now.
                  MapCircleButton(
                    key: const ValueKey('home_share_location'),
                    icon: Icons.share_location_rounded,
                    tooltip: 'Share my location'.tr,
                    foreground: Cap.accent,
                    onTap: () => shareMyLocation(context),
                  ),
                  const SizedBox(height: 10),
                  RecenterButton(follow: follow),
                ]),
              ]),
            ),
          ),
        ]),
      );
}

/// Driver photo (or initial) in a white circle — opens Account.
class _AvatarButton extends StatelessWidget {
  final String name, url;
  final VoidCallback onTap;
  const _AvatarButton({required this.name, required this.url, required this.onTap});
  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Account'.tr,
    child: Material(
      key: const ValueKey('home_avatar'),
      color: Cap.surface,
      elevation: 3,
      shadowColor: Colors.black38,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: CapAvatar(name: name.isNotEmpty ? name : 'D', url: url, radius: 20),
        ),
      ),
    ),
  );
}

/// Big round "GO" button — the one thing to do while offline.
class _GoButton extends StatelessWidget {
  final VoidCallback onTap;
  /// Going online: a spinner in place of "GO", and taps do nothing.
  final bool busy;
  const _GoButton({required this.onTap, this.busy = false});
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: !busy,
    label: busy ? 'Going online…'.tr : 'Go online'.tr,
    excludeSemantics: true,
    child: Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Cap.orange.withValues(alpha: 0.22),
      ),
      // The logo's orange: the one thing to press while offline, as Rapido
      // Captain does with its own brand colour.
      child: Material(
        shape: const CircleBorder(),
        elevation: 6,
        shadowColor: Cap.orange.withValues(alpha: 0.55),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xFFFF8A1F), Color(0xFFEA5E00)],
            ),
          ),
          child: InkWell(
            key: const ValueKey('go_button'),
            customBorder: const CircleBorder(),
            onTap: busy ? null : onTap,
            child: SizedBox(
              width: 82, height: 82,
              child: Center(
                child: busy
                    ? const SizedBox(
                        key: ValueKey('go_busy'),
                        width: 30, height: 30,
                        child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white),
                      )
                    : const Text('GO', style: TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900, letterSpacing: 1)),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// White bottom sheet: online/offline state + ride preferences.
class _StatusSheet extends StatelessWidget {
  final bool online;
  /// GO / "Go offline" on its way (HomeBloc.toggling).
  final ValueListenable<bool> busy;
  final VoidCallback onGoOffline;
  final VoidCallback onPrefs;
  final VoidCallback onCheck;
  const _StatusSheet({required this.online, required this.busy, required this.onGoOffline, required this.onPrefs, required this.onCheck});

  @override
  Widget build(BuildContext context) {
    final dot = online ? Cap.green : Cap.muted;
    return Container(
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 18, offset: const Offset(0, -4))],
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const CapSheetHandle(),
        const SizedBox(height: 12),
        Row(children: [
          Container(
            width: 12, height: 12,
            decoration: BoxDecoration(
              color: dot, shape: BoxShape.circle,
              boxShadow: online ? [BoxShadow(color: Cap.green.withValues(alpha: 0.45), blurRadius: 8, spreadRadius: 2)] : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(online ? "You're online".tr : "You're offline".tr,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.title(size: 19)),
              const SizedBox(height: 2),
              Text(online ? 'Finding rides near you'.tr : 'Tap GO to start receiving ride requests'.tr,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 13)),
            ]),
          ),
          const SizedBox(width: 10),
          if (online)
            ValueListenableBuilder<bool>(
              valueListenable: busy,
              builder: (context, b, _) => Material(
                color: Cap.red.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  key: const ValueKey('go_offline_button'),
                  borderRadius: BorderRadius.circular(22),
                  // Going offline: a spinner, and no second tap.
                  onTap: b ? null : onGoOffline,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (b)
                        const SizedBox(
                          key: ValueKey('go_offline_busy'),
                          width: 17, height: 17,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: Cap.red),
                        )
                      else
                        Icon(Icons.power_settings_new_rounded, size: 17, color: Cap.red),
                      const SizedBox(width: 6),
                      Text('Go offline'.tr, style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.red)),
                    ]),
                  ),
                ),
              ),
            )
          else
            RideCheckChip(onTap: onCheck),
        ]),
        if (online) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(minHeight: 3, color: Cap.orange, backgroundColor: Cap.tile),
          ),
        ],
        const SizedBox(height: 14),
        CapTile(
          onTap: onPrefs,
          child: Row(children: [
            Icon(Icons.tune_rounded, size: 20, color: Cap.ink),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Ride preferences'.tr, style: Cap.body(size: 14, weight: FontWeight.w800)),
                // Every service this driver takes now (several, at least one).
                Builder(builder: (context) {
                  return Text(servicesSummaryOf(context.watch<DriverProvider>().data),
                      key: const ValueKey('home_prefs_subtitle'),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12));
                }),
              ]),
            ),
            Icon(Icons.chevron_right_rounded, color: Cap.muted),
          ]),
        ),
        // Go Home / destination mode: only rides towards the driver's place.
        GoHomeTile(online: online),
      ]),
    );
  }
}

// Checks for the driver's in-progress ride: auto-opens it once on app launch,
// and shows a tappable "resume" banner while one is active.
class _ActiveRideResumer extends StatefulWidget {
  const _ActiveRideResumer();
  @override
  State<_ActiveRideResumer> createState() => _ActiveRideResumerState();
}

class _ActiveRideResumerState extends State<_ActiveRideResumer> with WidgetsBindingObserver {
  static bool _autoResumed = false; // once per app launch
  /// The ride last opened by itself (or already on screen when seen).
  static String? _resumedId;
  Map<String, dynamic>? _ride;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _check();
    // Only while the app is on screen: minimised, this read every 10 s cost
    // data and battery for a banner nobody could see.
    _t = Timer.periodic(const Duration(seconds: 10), (_) {
      if (appInFront) _check();
    });
    RideShell.openNotifier.addListener(_onRideScreens);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in front: up to date at once, not on the next tick.
    if (state == AppLifecycleState.resumed) _check();
  }

  // Back on home after a ride screen closed (cancelled, finished): check now,
  // not up to 10 s later, so no stale "Ride in progress" banner is shown.
  void _onRideScreens() {
    if (!RideShell.openNotifier.value) _check();
  }

  @override
  void dispose() {
    _t?.cancel();
    RideShell.openNotifier.removeListener(_onRideScreens);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _check() async {
    try {
      final res = await DriverApiService.getActiveRide();
      final ride = res['ride'];
      if (!mounted) return;
      setState(() => _ride = ride == null ? null : Map<String, dynamic>.from(ride as Map));
      // An advance booking accepted for later (more than an hour away) is not
      // opened by itself: the driver is free to take other rides until then.
      // A ride accepted from the request page is already on screen above home:
      // counts as resumed, and never gets a second copy pushed on top.
      if (_ride != null && !_upcoming) {
        final id = (_ride!['id'] ?? '').toString();
        if (!_autoResumed) {
          _autoResumed = true;
          _resumedId = id;
          if (!RideShell.tripOpen) _resume();
        } else if (id.isNotEmpty && id != _resumedId) {
          // Batch D11: another ride is the active one now — the next ride
          // queued behind the trip that just ended (or a booking now due).
          // Opened once home is on top, never over the fare / invoice screens.
          if (RideShell.tripOpen) {
            _resumedId = id;
          } else if (ModalRoute.of(context)?.isCurrent ?? false) {
            _resumedId = id;
            _resume();
          }
        }
      }
    } catch (_) {}
  }

  RideRequestModel? get _model => _ride == null ? null : RideRequestModel.fromJson(Map<String, dynamic>.from(_ride!));

  /// Accepted, and not due within the hour.
  bool get _upcoming {
    final ride = _ride;
    if (ride == null || (ride['status'] ?? '') != 'accepted') return false;
    return isUpcomingTrip(_model?.dueAt);
  }

  void _resume() {
    final ride = _ride;
    if (ride == null || !mounted) return;
    final m = RideRequestModel.fromJson(Map<String, dynamic>.from(ride));
    final status = (ride['status'] ?? '').toString();
    if (status == 'ongoing' && m.service == 'rental') {
      Navigator.push(context, MaterialPageRoute(builder: (_) => RentalProgressPage(ride: m)));
    } else if (status == 'ongoing' && m.service == 'hire_driver') {
      Navigator.push(context, MaterialPageRoute(builder: (_) => HireProgressPage(ride: m)));
    } else if (status == 'ongoing' && m.service == 'delivery') {
      Navigator.push(context, MaterialPageRoute(builder: (_) => DeliveryProgressPage(ride: m)));
    } else {
      Navigator.pushNamed(context, OnRidePage.route, arguments: m);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ride == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: Material(
        color: Cap.navy,
        elevation: 4,
        shadowColor: Colors.black38,
        borderRadius: BorderRadius.circular(Cap.radius),
        child: InkWell(
          borderRadius: BorderRadius.circular(Cap.radius),
          onTap: _resume,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(children: [
              Icon(_upcoming ? Icons.event_rounded : Icons.navigation_rounded, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(child: Text(
                  _upcoming
                      ? 'Upcoming ride · {when}'.trf({'when': scheduledWhen(_model!.dueAt!)})
                      : 'Ride in progress — tap to resume'.tr,
                  maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
              const Icon(Icons.chevron_right_rounded, color: Colors.white),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Dialog shown when going online is refused because the account is on hold.
Future<void> showAccountHoldDialog(BuildContext context, String message) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.block_rounded, color: Cap.red, size: 30),
        title: Text('Account on hold'.tr),
        content: Text(message.tr),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, '/admin-chat');
            },
            child: Text('Contact support'.tr),
          ),
          ElevatedButton(onPressed: () => Navigator.pop(ctx), child: Text('OK'.tr)),
        ],
      ),
    );

// Red banner on the home map while the account is on hold (profile `hold`).
// You cannot go online until the admin releases it.
class _HoldBanner extends StatelessWidget {
  final String message;
  final VoidCallback onTap;
  const _HoldBanner({required this.message, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
    color: Cap.red,
    elevation: 4,
    shadowColor: Colors.black26,
    borderRadius: BorderRadius.circular(Cap.radius),
    child: InkWell(
      borderRadius: BorderRadius.circular(Cap.radius),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
        child: Row(children: [
          const Icon(Icons.block_rounded, color: Colors.white, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Account on hold'.tr,
                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
              Text(message, maxLines: 3, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.35)),
            ]),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 22),
        ]),
      ),
    ),
  );
}

/// True while the app is in front (or the platform has not said otherwise).
bool get appInFront {
  final st = WidgetsBinding.instance.lifecycleState;
  return st == null || st == AppLifecycleState.resumed;
}

/// The wait before the next request-feed poll after [failures] failed ones in
/// a row: 4 s normally, doubling on each failure up to 30 s, so a server or
/// network outage is not hammered every 4 s by every online phone.
Duration feedPollDelay(int failures) {
  if (failures <= 0) return const Duration(seconds: 4);
  final s = 4 * (1 << failures.clamp(0, 4));
  return Duration(seconds: s > 30 ? 30 : s);
}

// Polls the backend for pending ride requests + pushes location while online.
class _RidePoller extends StatefulWidget {
  const _RidePoller();
  @override
  State<_RidePoller> createState() => _RidePollerState();
}

class _RidePollerState extends State<_RidePoller> with WidgetsBindingObserver {
  Timer? _pollTimer;
  Timer? _locTimer;
  bool _navigating = false;
  int _failures = 0;
  bool _disposed = false;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    // Opened from the "New ride request" alert: the feed is read at once,
    // not after the usual first wait.
    _schedulePoll(AlertLaunch.take() ? Duration.zero : null);
    _locTimer = Timer.periodic(const Duration(seconds: 15), (_) => _pushLocation());
    AlertLaunch.taps.addListener(_onAlertTap);
    WidgetsBinding.instance.addObserver(this);
    // Online: watch the phone's location switch (fix 2) — off means no rides.
    unawaited(GpsWatch.start());
  }

  void _schedulePoll([Duration? after]) {
    if (_disposed) return;
    _pollTimer?.cancel();
    _pollTimer = Timer(after ?? feedPollDelay(_failures), () async {
      _polling = true;
      try {
        await _poll();
      } finally {
        _polling = false;
      }
      _schedulePoll();
    });
  }

  /// Reads the feed now (a read already on its way will do).
  void _pollNow() {
    if (_disposed || _polling) return;
    _schedulePoll(Duration.zero);
  }

  // The alert was tapped while the app was running. The tap often arrives
  // before the app is back in front, when a poll would be skipped: then it
  // waits for the resume below.
  void _onAlertTap() {
    if (appInFront && AlertLaunch.take()) _pollNow();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && AlertLaunch.take()) _pollNow();
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _locTimer?.cancel();
    AlertLaunch.taps.removeListener(_onAlertTap);
    WidgetsBinding.instance.removeObserver(this);
    feedBlock.value = null;
    // Offline (or signed out): the location switch no longer matters here.
    GpsWatch.stop();
    super.dispose();
  }

  /// In the background the online service sends the position instead.
  static bool get _inBackground {
    final st = WidgetsBinding.instance.lifecycleState;
    return st == AppLifecycleState.paused || st == AppLifecycleState.hidden || st == AppLifecycleState.detached;
  }

  Future<void> _pushLocation() async {
    if (_inBackground) return;
    try {
      // The home map already streams the position: its last fix is reused,
      // and a new GPS fix is only taken when nothing recent is at hand.
      // pushFreshLocation still refuses a stale one.
      await pushFreshLocation(await LocationService.fixForPing());
    } catch (_) {}
  }

  /// "Offline" answers from the feed in a row, while the app says online.
  int _offlineAnswers = 0;
  bool _bringingBack = false;

  /// The feed says the server has this driver offline while the app says
  /// online. Set offline for sending no location (autoOffline): a fresh
  /// position goes first — within the hour it brings them back by itself.
  /// Still offline on the next answer (or offline for another reason): the
  /// app goes offline too and says why; GO puts them back. Never on one
  /// answer alone (one read just before a position landed). Automatic, so it
  /// never opens Settings or a permission dialog.
  void _onServerOffline(Map<String, dynamic> res) {
    // Item 14: back from a while away, home is reading the server's state and
    // says what happened — a fresh position must not quietly undo it first.
    if (_bringingBack || context.read<HomeBloc>().checkingServer) return;
    // Batch D8: the daily cancel limit — offline at once, with the reason.
    if (res['cancelLimit'] == true) {
      _offlineAnswers = 0;
      if (mounted) context.read<HomeBloc>().add(ServerOfflineEvent(cancelLimit: true));
      return;
    }
    final auto = res['autoOffline'] == true;
    if (++_offlineAnswers == 1) {
      if (auto) unawaited(_bringBack());
      return;
    }
    _offlineAnswers = 0;
    if (mounted) context.read<HomeBloc>().add(ServerOfflineEvent(auto: auto));
  }

  Future<void> _bringBack() async {
    _bringingBack = true;
    try {
      final res = await sendLocationNow(await LocationService.fixForPing());
      if (res?['backOnline'] == true) _offlineAnswers = 0;
    } catch (_) {
    } finally {
      _bringingBack = false;
    }
  }

  Future<void> _poll() async {
    // The app is in front: the background service's own poll can rest.
    RideAlertService.foregroundHeartbeat();
    // Online and on screen — on home, a request or a ride (fix 5: "online"
    // is restored on reopen only if recent; this keeps it recent, about once
    // a minute). Minimised, the background service keeps it.
    if (!_inBackground) unawaited(OnlineSeen.touch());
    if (_navigating || !mounted) return;
    // Minimised: the online service's background poll takes over (it only
    // polls while this screen's heartbeats have stopped).
    if (_inBackground) return;
    // Not over a ride in progress. The pending feed does not leave out drivers
    // already on a job, and opt-in services (rental, hire, outstation, parcel)
    // stay listed for 15 minutes — so right after accepting one, the request
    // page kept opening over the ride screen the driver had just reached.
    if (RideShell.tripOpen) return;
    try {
      final res = await DriverApiService.getPendingRequests();
      if (!mounted) return;
      // A refusal or outage backs the next poll off (feedPollDelay).
      _failures = res['error'] == null ? 0 : _failures + 1;
      if (res['error'] == null) {
        // An empty feed with a reason (not approved, wallet blocked …) shows
        // that reason instead of nothing.
        final block = feedBlockFrom(res);
        if (feedBlock.value != block) feedBlock.value = block;
        if (block?.kind == 'offline') {
          _onServerOffline(res);
        } else {
          _offlineAnswers = 0;
        }
      }
      // Every service alike (taxi, rental, outstation, parcel, hire): the same
      // rule as the page's cards. Requests whose countdown just ran out on
      // this phone are skipped, or a lapsed offer still in the feed would
      // reopen the screen in a loop; a row the app cannot read is skipped
      // without hiding the others.
      final rides = pendingRequestsOf(res['rides']);
      if (rides.isEmpty) {
        // Opened over the lock screen by a ride alert whose request is gone:
        // not left showing the app over the keyguard.
        unawaited(DeviceChannel.releaseLockScreen());
        return;
      }
      // Open the multi-request screen (shows up to 5 pending requests at once).
      if (!mounted) return;
      _navigating = true;
      // A request is never covered by (nor left waiting behind) the app-open
      // popup.
      HomePopup.close();
      // Not awaited: polling (and with it the foreground heartbeat that keeps
      // the background service quiet) carries on while the page is open. The
      // rows just read go with it: its cards and ringtone are up at once.
      unawaited(Navigator.pushNamed(context, IncomingRequestsPage.route,
              arguments: [for (final r in rides) r.raw])
          .whenComplete(() => _navigating = false));
    } catch (_) {
      _failures++;
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Two tabs: Home (the map) and Rides (the bookings this driver got).
class _BottomNav extends StatelessWidget {
  final int tab;
  final ValueChanged<int> onTap;
  const _BottomNav({required this.tab, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Cap.surface,
        border: Border(top: BorderSide(color: Cap.divider)),
      ),
      child: BottomNavigationBar(
        key: const ValueKey('home_bottom_nav'),
        currentIndex: tab,
        onTap: onTap,
        selectedItemColor: Cap.ink,
        unselectedItemColor: Cap.muted,
        backgroundColor: Colors.transparent,
        elevation: 0,
        type: BottomNavigationBarType.fixed,
        selectedLabelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
        unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
        items: [
          BottomNavigationBarItem(icon: const Icon(Icons.home_outlined), activeIcon: const Icon(Icons.home_rounded), label: 'Home'.tr),
          BottomNavigationBarItem(icon: const Icon(Icons.receipt_long_outlined), activeIcon: const Icon(Icons.receipt_long_rounded), label: 'Rides'.tr),
        ],
      ),
    );
  }
}

/// Why no requests are coming, shown on the home map while online.
class FeedBlockBanner extends StatelessWidget {
  final FeedBlock block;
  const FeedBlockBanner({super.key, required this.block});
  @override
  Widget build(BuildContext context) => Material(
    color: Cap.surface,
    elevation: 4,
    shadowColor: Colors.black26,
    borderRadius: BorderRadius.circular(Cap.radius),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Row(children: [
        Icon(block.kind == 'busy' ? Icons.directions_car_rounded : Icons.info_outline_rounded,
            color: Cap.orange, size: 22),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(block.title, style: Cap.body(size: 14, weight: FontWeight.w800)),
            Text(block.message, maxLines: 3, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
          ]),
        ),
      ]),
    ),
  );
}
