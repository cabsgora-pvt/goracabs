import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import '../../../l10n/l10n.dart';
import '../../../services/device_channel.dart';
import '../../../services/location_service.dart';
import '../../../services/ride_alert_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../account/pages/face_reverify_page.dart';
import '../logic/ride_check.dart';
import '../pages/background_location_disclosure.dart';

/// What the check's fix buttons do that needs the home screen.
class RideCheckActions {
  final VoidCallback? goOnline;
  final VoidCallback? topUp;
  final VoidCallback? showMap;
  /// The face re-check's reason ('mismatch' | 'no_response').
  final String faceReason;
  const RideCheckActions({this.goOnline, this.topUp, this.showMap, this.faceReason = 'mismatch'});
}

/// Opens the animated "Can I get rides?" check as a bottom sheet.
Future<void> showRideCheck(BuildContext context, {required RideCheckEnv env, RideCheckActions actions = const RideCheckActions(),
    Duration minStep = const Duration(milliseconds: 420)}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => RideCheckSheet(env: env, actions: actions, host: context, minStep: minStep),
  );
}

/// The check itself: a vertical pathway that ticks through each step —
/// Internet, Location, Online, Documents, Face, Wallet, Zone — each answer
/// animating in with ✓ / ! / ✗ and, when something is wrong, the fix.
class RideCheckSheet extends StatefulWidget {
  final RideCheckEnv env;
  final RideCheckActions actions;
  /// The screen the sheet was opened from (fix buttons navigate from it).
  final BuildContext host;
  final Duration minStep;
  const RideCheckSheet({super.key, required this.env, required this.actions, required this.host,
      this.minStep = const Duration(milliseconds: 420)});

  @override
  State<RideCheckSheet> createState() => _RideCheckSheetState();
}

class _RideCheckSheetState extends State<RideCheckSheet> {
  late final List<String> _steps = rideCheckStepsFor(widget.env);
  final _state = <String, CheckState>{};
  final _result = <String, CheckResult>{};
  bool _running = false;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _run++;
    super.dispose();
  }

  Future<void> _start() async {
    final run = ++_run;
    setState(() {
      _running = true;
      _state
        ..clear()
        ..addEntries(_steps.map((id) => MapEntry(id, CheckState.pending)));
      _result.clear();
    });
    await runRideCheck(
      widget.env,
      minStep: widget.minStep,
      cancelled: () => !mounted || run != _run,
      onStep: (id, st, r) {
        if (!mounted || run != _run) return;
        setState(() {
          _state[id] = st;
          if (r != null) _result[id] = r;
        });
      },
    );
    if (mounted && run == _run) setState(() => _running = false);
  }

  List<String> get _failed => [for (final id in _steps) if (_result[id]?.state == CheckState.fail) id];

  Future<void> _fix(CheckFix fix) async {
    final host = widget.host;
    final a = widget.actions;
    void close() {
      if (mounted) Navigator.of(context).pop();
    }
    switch (fix) {
      case CheckFix.retry:
        unawaited(_start());
      case CheckFix.locationSettings:
        try { await Geolocator.openLocationSettings(); } catch (_) {}
      case CheckFix.allowLocation:
        try {
          final p = await Geolocator.requestPermission();
          if (p == LocationPermission.deniedForever) await Geolocator.openAppSettings();
        } catch (_) {}
        if (mounted) unawaited(_start());
      case CheckFix.appSettings:
        try { await Geolocator.openAppSettings(); } catch (_) {}
      case CheckFix.goOnline:
        close();
        a.goOnline?.call();
      case CheckFix.topUp:
        close();
        a.topUp?.call();
      case CheckFix.showMap:
        close();
        a.showMap?.call();
      case CheckFix.documents:
        close();
        if (host.mounted) unawaited(Navigator.pushNamed(host, '/documents'));
      case CheckFix.support:
        close();
        if (host.mounted) unawaited(Navigator.pushNamed(host, '/admin-chat'));
      case CheckFix.myZone:
        close();
        if (host.mounted) unawaited(Navigator.pushNamed(host, '/zone'));
      case CheckFix.face:
        close();
        if (host.mounted) {
          unawaited(Navigator.push(host, MaterialPageRoute(builder: (_) => FaceReverifyPage(reason: a.faceReason))));
        }
      case CheckFix.notificationSettings:
        // Android 13+ asks first; refused for good (or switched off in
        // Settings), the app's notification settings open.
        if (!await RideAlertService.notificationsAllowed()) await DeviceChannel.openNotificationSettings();
        if (mounted) unawaited(_start());
      case CheckFix.fullScreenSettings:
        await DeviceChannel.openFullScreenAlertSettings();
      case CheckFix.batterySettings:
        try { await BatteryOptimisation.askSystem(); } catch (_) {}
        if (mounted) unawaited(_start());
      case CheckFix.backgroundLocation:
        // The in-app disclosure first (Play policy), then Android's prompt.
        final go = await Navigator.of(context).push<bool>(MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => const BackgroundLocationDisclosurePage(),
        ));
        if (go == true) await LocationService.ensureBackgroundPermission();
        if (mounted) unawaited(_start());
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * 0.9;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxH),
      child: Container(
        key: const ValueKey('ride_check_sheet'),
        decoration: BoxDecoration(
          color: Cap.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Padding(padding: EdgeInsets.only(top: 10), child: CapSheetHandle()),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(colors: [Color(0xFFFF8A1F), Color(0xFFEA5E00)]),
                  ),
                  child: const Icon(Icons.verified_user_rounded, color: Colors.white, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Can I get rides?'.tr, style: Cap.title(size: 20)),
                    const SizedBox(height: 2),
                    Text(
                      _running ? 'Checking everything a ride request needs…'.tr : 'Checked just now'.tr,
                      style: Cap.caption(size: 12.5),
                    ),
                  ]),
                ),
              ]),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
                children: [
                  for (var i = 0; i < _steps.length; i++)
                    _StepRow(
                      key: ValueKey('check_step_${_steps[i]}'),
                      index: i,
                      title: checkStepTitle(_steps[i]),
                      state: _state[_steps[i]] ?? CheckState.pending,
                      result: _result[_steps[i]],
                      last: i == _steps.length - 1,
                      onFix: _fix,
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 350),
                child: _running ? const SizedBox(key: ValueKey('verdict_wait'), height: 4) : _verdict(),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _verdict() {
    final failed = _failed;
    final good = failed.isEmpty;
    final color = good ? Cap.green : Cap.red;
    return Column(
      key: ValueKey('verdict_${good ? 'ok' : 'fix'}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('ride_check_verdict'),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(Cap.radius),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Row(children: [
            Icon(good ? Icons.celebration_rounded : Icons.build_circle_rounded, color: color, size: 26),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  good ? "All good — you'll get rides".tr : 'Fix {n} to get rides'.trf({'n': failed.length == 1
                      ? '1 thing'.tr
                      : '{n} things'.trf({'n': failed.length})}),
                  style: Cap.body(size: 15, weight: FontWeight.w900, color: color),
                ),
                if (!good)
                  Text(failed.map(checkStepTitle).join(' · '),
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const ValueKey('ride_check_again'),
          onPressed: _start,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text('Check again'.tr),
          style: OutlinedButton.styleFrom(
            foregroundColor: Cap.ink,
            side: BorderSide(color: Cap.divider),
            minimumSize: const Size.fromHeight(46),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  final int index;
  final String title;
  final CheckState state;
  final CheckResult? result;
  final bool last;
  final ValueChanged<CheckFix> onFix;
  const _StepRow({super.key, required this.index, required this.title, required this.state, required this.result,
      required this.last, required this.onFix});

  Color get _color => switch (state) {
        CheckState.pass => Cap.green,
        CheckState.warn => Cap.amber,
        CheckState.fail => Cap.red,
        CheckState.running => Cap.orange,
        CheckState.pending => Cap.muted,
      };

  @override
  Widget build(BuildContext context) {
    final done = state == CheckState.pass || state == CheckState.warn || state == CheckState.fail;
    final fix = result?.fix;
    final showFix = fix != null && (state == CheckState.fail || state == CheckState.warn);
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 250),
      opacity: state == CheckState.pending ? 0.45 : 1,
      // The pathway: a line from each badge down to the next, green once
      // the step is through.
      child: Stack(children: [
        if (!last)
          Positioned(
            left: 15.5,
            top: 33,
            bottom: 3,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 400),
              width: 3,
              decoration: BoxDecoration(
                color: state == CheckState.pass || state == CheckState.warn ? Cap.green.withValues(alpha: 0.7) : Cap.divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 34, child: Align(alignment: Alignment.topCenter, child: _badge())),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: 4, bottom: last ? 4 : 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: Cap.body(size: 15, weight: FontWeight.w800)),
                AnimatedSize(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topLeft,
                  child: !done && state != CheckState.running
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            state == CheckState.running ? 'Checking…'.tr : (result?.detail ?? ''),
                            style: Cap.caption(size: 12.5, color: state == CheckState.fail ? Cap.red : null),
                          ),
                        ),
                ),
                if (showFix)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Material(
                      color: _color.withValues(alpha: 0.12),
                      shape: const StadiumBorder(),
                      child: InkWell(
                        key: ValueKey('check_fix_${fix.name}'),
                        customBorder: const StadiumBorder(),
                        onTap: () => onFix(fix),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            // Long labels (Hindi, large text) wrap instead of running off the pill.
                            Flexible(
                              child: Text(checkFixLabel(fix), style: Cap.body(size: 13, weight: FontWeight.w800, color: _color)),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.arrow_forward_rounded, size: 16, color: _color),
                          ]),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _badge() {
    final c = _color;
    Widget inner;
    switch (state) {
      case CheckState.pending:
        inner = Text('${index + 1}', style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.muted));
      case CheckState.running:
        inner = SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2.4, color: c));
      case CheckState.pass:
        inner = const Icon(Icons.check_rounded, size: 19, color: Colors.white, key: ValueKey('tick'));
      case CheckState.warn:
        inner = const Icon(Icons.priority_high_rounded, size: 18, color: Colors.white, key: ValueKey('warn'));
      case CheckState.fail:
        inner = const Icon(Icons.close_rounded, size: 19, color: Colors.white, key: ValueKey('cross'));
    }
    final filled = state == CheckState.pass || state == CheckState.warn || state == CheckState.fail;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: filled ? c : Cap.surface,
        border: Border.all(color: filled ? c : c.withValues(alpha: 0.6), width: 2),
        boxShadow: filled ? [BoxShadow(color: c.withValues(alpha: 0.35), blurRadius: 8, offset: const Offset(0, 2))] : null,
      ),
      alignment: Alignment.center,
      // Each answer pops in.
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 380),
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: CurvedAnimation(parent: anim, curve: Curves.elasticOut, reverseCurve: Curves.easeIn),
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: KeyedSubtree(key: ValueKey(state), child: inner),
      ),
    );
  }
}
