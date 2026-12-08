import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/app_update.dart';
import '../../../services/driver_api_service.dart';
import '../../account/logic/city_switch.dart';
import '../../account/widgets/city_change_alert.dart';
import '../../ride/pages/incoming_requests_page.dart';
import '../../ride/widgets/ride_shell.dart';
import '../bloc/home_bloc.dart';
import 'home_popup.dart';

// ─────────────────────────────────────────────────────────────────────────────
// "You are now in X Zone. Switch?" — the server asks once the driver has
// stayed in another city's zone for the admin's wait (default 30 min); it
// sends the question with GET /auth/driver/zone (`ask`). Yes changes the city
// (after the City Change Alert when a Captain Pass would end), No keeps it and
// the server does not ask again for that zone until the driver leaves it.
//
// Like the admin's home popup, a ride always comes first: asked only while
// home is the top screen, and a ride or request page opening closes it
// unanswered (asked again on a later check).
// ─────────────────────────────────────────────────────────────────────────────

class ZoneAskHost extends StatefulWidget {
  const ZoneAskHost({super.key});

  /// How often home looks for the question. Tests replace it.
  static Duration pollEvery = const Duration(minutes: 2);
  static const fetchTimeout = Duration(seconds: 10);

  /// Questions already put to the driver this app run (zoneId|askedAt).
  static final Set<String> _asked = {};

  @visibleForTesting
  static void resetForTest() {
    _asked.clear();
    pollEvery = const Duration(minutes: 2);
    CitySwitch.done.value = null;
  }

  @override
  State<ZoneAskHost> createState() => _ZoneAskHostState();
}

class _ZoneAskHostState extends State<ZoneAskHost> with WidgetsBindingObserver {
  Timer? _timer;
  bool _busy = false;
  DialogRoute<bool>? _route;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    CitySwitch.done.addListener(_onSwitched);
    _timer = Timer.periodic(ZoneAskHost.pollEvery, (_) => _check());
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    CitySwitch.done.removeListener(_onSwitched);
    _timer?.cancel();
    _unlisten();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  /// The city changed (here or on the zone page): home follows — offline
  /// when the server took the driver offline, and a fresh profile.
  void _onSwitched() {
    final r = CitySwitch.done.value;
    if (r == null || !mounted) return;
    final bloc = Provider.of<HomeBloc?>(context, listen: false);
    if (r.wentOffline && bloc != null && bloc.isOnline) bloc.add(ToggleOnlineEvent(false));
    unawaited(Provider.of<DriverProvider?>(context, listen: false)?.refreshProfile());
  }

  /// Home is the top screen of an approved driver in the foreground, with no
  /// ride, request, update wall, popup, dialog or sheet up.
  bool _canAsk() {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;
    if (RideShell.tripOpen || IncomingRequestsPage.isOpen || HomePopup.showing) return false;
    if (AppUpdate.notice.value.level == UpdateLevel.required) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life == AppLifecycleState.paused || life == AppLifecycleState.hidden || life == AppLifecycleState.detached) {
      return false;
    }
    final status = Provider.of<DriverProvider?>(context, listen: false)?.data?['status'];
    if (status != null && status != 'approved') return false;
    return true;
  }

  Future<void> _check() async {
    if (_busy || !_canAsk()) return;
    _busy = true;
    try {
      if (await DriverApiService.getToken() == null) return;
      final info = await DriverApiService.getMyZone().timeout(ZoneAskHost.fetchTimeout);
      final ask = info['ask'];
      if (info['error'] != null || ask is! Map) return;
      final zoneId = (ask['zoneId'] ?? '').toString();
      final zoneName = (ask['zoneName'] ?? '').toString();
      final key = '$zoneId|${ask['at'] ?? ''}';
      if (zoneId.isEmpty || zoneName.isEmpty || ZoneAskHost._asked.contains(key)) return;
      if (!_canAsk()) return;
      ZoneAskHost._asked.add(key);
      final yes = await _ask(zoneName);
      if (!mounted) return;
      if (yes == null) {
        // Closed by a ride or request: not an answer — asked again later.
        ZoneAskHost._asked.remove(key);
        return;
      }
      if (!yes) return _decline(zoneId);
      final pass = CityPass.fromJson(info['pass']);
      if (pass != null) {
        final go = await showCityChangeAlert(
          context,
          from: (info['zoneName'] ?? '').toString(),
          to: zoneName,
          toZoneId: zoneId,
          pass: pass,
          passOnly: info['passOnly'] == true,
        );
        if (!mounted) return;
        if (!go) return _decline(zoneId);
      }
      final r = await CitySwitch.run(zoneId, via: 'popup', toName: zoneName);
      if (!mounted) return;
      final done = r.result;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        key: const ValueKey('zone_ask_result'),
        duration: Duration(seconds: done?.wentOffline == true ? 8 : 4),
        backgroundColor: done != null ? AppColors.green : AppColors.red,
        content: Text(done == null
            ? r.error!
            : [
                done.doneText,
                if (done.wentOffline) 'You are offline now. Get a Captain Pass for {city} to go online.'.trf({'city': done.zoneName}),
              ].join('\n')),
      ));
    } catch (_) {
      // No answer from the server: nothing shown; the next check tries again.
    } finally {
      _busy = false;
    }
  }

  Future<void> _decline(String zoneId) async {
    try {
      await DriverApiService.declineZoneAsk(zoneId).timeout(ZoneAskHost.fetchTimeout);
    } catch (_) {}
  }

  /// Yes / No; null when a ride or the request page closed it first.
  Future<bool?> _ask(String zoneName) async {
    final nav = Navigator.of(context);
    final route = DialogRoute<bool>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: nav.context),
      barrierDismissible: false,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      settings: const RouteSettings(name: '/zone-ask'),
      builder: (_) => ZoneAskDialog(zoneName: zoneName),
    );
    _route = route;
    RideShell.openNotifier.addListener(_onCovered);
    IncomingRequestsPage.openNotifier.addListener(_onCovered);
    try {
      return await nav.push(route);
    } finally {
      _route = null;
      _unlisten();
    }
  }

  void _unlisten() {
    RideShell.openNotifier.removeListener(_onCovered);
    IncomingRequestsPage.openNotifier.removeListener(_onCovered);
  }

  /// A ride screen or the request page opened: the question goes, unanswered.
  void _onCovered() {
    if (!(RideShell.tripOpen || IncomingRequestsPage.isOpen)) return;
    scheduleMicrotask(() {
      final route = _route;
      _route = null;
      if (route == null || !route.isActive) return;
      final nav = route.navigator;
      if (nav == null) return;
      if (route.isCurrent) {
        nav.pop();
      } else {
        nav.removeRoute(route);
      }
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
