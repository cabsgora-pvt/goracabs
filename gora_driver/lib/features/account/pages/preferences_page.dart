import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../service_prefs.dart';

/// Ride preferences, full page: a two-per-row grid of the services the
/// driver's OWN vehicle type offers (VehicleType.services — a Bike shows Taxi
/// and Parcel only). The driver turns on as many as they want, but never
/// none: tapping the last one on keeps it, with "Keep at least one service
/// on". A service the admin has not allowed is greyed out and locked. Below:
/// the admin-defined ride preferences, for a higher tier (Prime SUV) a switch
/// to also take its category's lower-tier rides (Cab, Prime Sedan), and a
/// sticky Save. Saved with POST /auth/driver/preferences — see servicesBody
/// in service_prefs.dart for exactly what is sent. A driver-only captain
/// (Hire a Driver account, no vehicle) sees just Hire a Driver, fixed and on,
/// with one line saying why — no other service, no lower-tier switch.
class PreferencesPage extends StatefulWidget {
  static const route = '/preferences';
  const PreferencesPage({super.key});
  @override
  State<PreferencesPage> createState() => _PreferencesPageState();
}

class _PreferencesPageState extends State<PreferencesPage> {
  /// The profile as loaded (allow* flags, accepts*, activeService(s)).
  Map<String, dynamic> _d = const {};
  /// The services on, on screen (Taxi first). Empty only when none can be taken.
  Set<String> _on = {};
  /// What the server has, in order (may hold one the driver can no longer take).
  List<String> _saved = const [];
  /// The services the driver's vehicle type offers; null = not known (all shown).
  Set<String>? _vehicleServices;
  bool _loading = true, _saving = false;
  // Admin-defined ride preferences and the ones this driver offers
  List<RidePrefDef> _prefDefs = const [];
  Set<String> _ridePrefs = {};
  // A higher tier (Prime SUV) may also take rides booked for the lower tiers
  // of its category (profile lowerTiers: ["Cab", "Prime Sedan"]). The switch
  // shows only when there are some.
  List<String> _lowerTiers = const [];
  /// Batch D13: the lower tiers taken, one by one (Prime SUV: Cab and/or
  /// Prime Sedan). Empty = lower-tier rides off.
  Set<String> _lowerOn = {};
  // What the server last confirmed, to tell "saved" from "unsaved changes".
  String _savedSig = '';

  String get _sig => [
        orderedServices(_on).join(','), (_ridePrefs.toList()..sort()).join(','),
        _lowerTiers.isNotEmpty ? _lowerTiers.where(_lowerOn.contains).join(',') : '',
      ].join('|');
  String get _serverSig => [
        _saved.join(','), _savedPrefs, _lowerTiers.isNotEmpty ? _lowerTiers.where(_savedLower.contains).join(',') : '',
      ].join('|');
  String _savedPrefs = '';
  Set<String> _savedLower = {};
  bool get _dirty => !_loading && _sig != _savedSig;

  /// Hire a Driver account: that one service only ([isDriverOnly]).
  bool get _driverOnly => isDriverOnly(_d);
  bool _offered(String key) =>
      _driverOnly ? key == 'hire_driver' : _vehicleServices == null || _vehicleServices!.contains(key);
  bool _allowed(String key) => serviceAllowedFor(_d, key);
  bool _usable(String key) => _offered(key) && _allowed(key);

  @override
  void initState() {
    super.initState();
    _loadCurrent();
  }

  Future<void> _loadCurrent() async {
    final defs = loadRidePrefDefs();
    try {
      final res = await DriverApiService.getProfile();
      // Accept both shapes: { driver: {...} } or the driver object directly.
      final d = (res['driver'] ?? res) as Map?;
      if (d != null) {
        _d = Map<String, dynamic>.from(d);
        _vehicleServices = await loadVehicleServices(vehicleTypeNameOf(_d));
        _ridePrefs = ridePrefKeysOf(d['ridePreferences']);
        // No vehicle, so no lower tiers to take.
        _lowerTiers = isDriverOnly(_d) ? const [] : lowerTierNames(d['lowerTiers']);
        _lowerOn = acceptedLowerTiersOf(d, _lowerTiers);
        _saved = savedServicesOf(_d, usable: _usable) ?? const [];
        _on = _saved.where(_usable).toSet();
        // Driver-only: Hire a Driver is their one service, always on.
        if (_driverOnly && _usable('hire_driver')) _on = {'hire_driver'};
        // None of the saved ones can be taken: start from the likeliest one
        // (the driver still has to Save it).
        if (_on.isEmpty) {
          final first = defaultSingleService(_d, _usable);
          if (first != null) _on = {first};
        }
      }
    } catch (_) {}
    final loadedDefs = await defs;
    // Always clear the loader — never leave the page stuck on the spinner.
    if (mounted) {
      setState(() {
        _prefDefs = loadedDefs;
        _loading = false;
        _savedPrefs = (_ridePrefs.toList()..sort()).join(',');
        _savedLower = {..._lowerOn};
        _savedSig = _serverSig;
      });
    }
  }

  /// Switches [key]; the last service on stays on, with a message.
  void _toggle(String key) {
    final next = toggleService(_on, key);
    if (next == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          key: const ValueKey('prefs_keep_one'),
          content: Text(kKeepOneServiceText.tr),
          backgroundColor: AppColors.orange,
        ));
      return;
    }
    setState(() => _on = next);
  }

  Future<void> _savePrefs() async {
    final sent = orderedServices(_on);
    if (sent.isEmpty) return;
    setState(() => _saving = true);
    try {
      final res = await DriverApiService.updatePreferences({
        ...servicesBody(sent),
        // Only sent once the list loaded, so a failed load never clears them.
        if (_prefDefs.isNotEmpty) 'ridePreferences': _ridePrefs.toList(),
        // Only when the card is on screen. The list is per tier (batch D13);
        // a server from before it reads only the switch.
        if (_lowerTiers.isNotEmpty) ...{
          'acceptLowerTiers': _lowerOn.isNotEmpty,
          'lowerTiersAccepted': _lowerTiers.where(_lowerOn.contains).toList(),
        },
      });
      if (!mounted) return;
      if (res['error'] != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            key: const ValueKey('prefs_save_failed'),
            content: Text('Save failed: {e}'.trf({'e': prefsSaveError(res)})), backgroundColor: AppColors.red));
        return;
      }
      final prefs = res['preferences'] as Map<String, dynamic>?;
      // What the server kept: its own list, its one service, or (several
      // services on a server that knows only one) Taxi + the opted-in. A
      // server from before single choice says nothing: what was sent stands.
      final kept = savedServicesFromReply(prefs, _d, usable: _usable);
      final saved = kept == null || kept.isEmpty ? sent : kept;
      setState(() {
        _saved = saved;
        _on = saved.where(_usable).toSet();
        if (prefs?['ridePreferences'] is List) _ridePrefs = ridePrefKeysOf(prefs?['ridePreferences']);
        if (prefs?['lowerTiers'] is List && !_driverOnly) _lowerTiers = lowerTierNames(prefs?['lowerTiers']);
        if (prefs != null && (prefs['lowerTiersAccepted'] is List || prefs['acceptLowerTiers'] is bool)) {
          _lowerOn = acceptedLowerTiersOf(prefs, _lowerTiers);
        }
        _savedPrefs = (_ridePrefs.toList()..sort()).join(',');
        _savedLower = {..._lowerOn};
        _savedSig = _serverSig;
      });
      syncSavedServices(context, saved);
      final same = saved.join(',') == sent.join(',');
      ScaffoldMessenger.of(context).showSnackBar(same
          ? SnackBar(content: Text('Preferences saved'.tr), backgroundColor: AppColors.green)
          : SnackBar(
              key: const ValueKey('prefs_saved_as'),
              content: Text('Saved. You get requests for: {services}'.trf({'services': serviceNames(saved)})),
              backgroundColor: AppColors.orange));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not reach the server. Check your internet and try again.'.tr), backgroundColor: AppColors.red));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = serviceDefsFor(vehicleTypeNameOf(_d), kAllServiceDefs.where((s) => _offered(s.key)));
    final usable = [for (final s in shown) if (_allowed(s.key)) s.key];
    final onCount = usable.where(_on.contains).length;
    // A saved service is no longer offered (vehicle changed / admin turned it off).
    // (A driver-only captain sees why below instead.)
    final lost = !_driverOnly && _saved.any((k) => !_usable(k));
    final (String stateText, Color stateColor, IconData stateIcon) = _on.isEmpty
        ? ('Turn on a service to get ride requests'.tr, AppColors.orange, Icons.touch_app_rounded)
        : _saved.isEmpty
            ? ('Choose your services and tap Save'.tr, AppColors.orange, Icons.edit_note_rounded)
            : _dirty
                ? ('You have unsaved changes'.tr, AppColors.orange, Icons.edit_note_rounded)
                : ('All changes saved'.tr, AppColors.green, Icons.cloud_done_rounded);
    return Scaffold(
      appBar: blueAppBar('Ride preferences'.tr),
      backgroundColor: Cap.bg,
      body: _loading
          ? const AppLoader()
          : CustomScrollView(slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                sliver: SliverToBoxAdapter(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    // "You're opted in to all rides" — or how many services are on.
                    if (!_driverOnly && usable.isNotEmpty) OptInBanner(on: onCount, total: usable.length),
                    CapSectionTitle('Services'.tr, padding: const EdgeInsets.fromLTRB(2, 16, 2, 2)),
                    Text(
                        _on.isEmpty
                            ? 'Pick one or more — you get ride requests only for these'.tr
                            : 'On: {names}'.trf({'names': serviceNames(_on)}),
                        key: const ValueKey('prefs_selected_count'),
                        style: Cap.caption(size: 13)),
                    if (_driverOnly) ...[
                      const SizedBox(height: 10),
                      CapBanner(
                        key: const ValueKey('prefs_driver_only'),
                        icon: Icons.info_outline_rounded,
                        tone: CapTone.info,
                        text: kDriverOnlyText.tr,
                      ),
                    ],
                    if (lost) ...[
                      const SizedBox(height: 10),
                      CapBanner(
                        key: const ValueKey('prefs_lost'),
                        icon: Icons.warning_amber_rounded,
                        tone: CapTone.warning,
                        text: 'A saved service is not available for your vehicle or account any more. Check your choice and tap Save.'.tr,
                      ),
                    ],
                    const SizedBox(height: 14),
                  ]),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, mainAxisExtent: 146),
                  delegate: SliverChildListDelegate([
                    for (final s in shown)
                      ServiceGridCard(
                        key: ValueKey('svc_card_${s.key}'),
                        title: s.title.tr,
                        sub: s.sub.tr,
                        image: s.image,
                        icon: serviceIconFor(s.key, vehicleTypeNameOf(_d)),
                        selected: _on.contains(s.key),
                        allowed: _allowed(s.key),
                        // Driver-only: their one service, fixed.
                        alwaysOn: _driverOnly,
                        onTap: _saving || !_allowed(s.key) || _driverOnly ? null : () => _toggle(s.key),
                      ),
                  ]),
                ),
              ),
              if (_lowerTiers.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: LowerTiersCard(
                      tiers: _lowerTiers,
                      selected: _lowerOn,
                      onChanged: _saving ? null : (v) => setState(() => _lowerOn = v),
                    ),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
                sliver: SliverToBoxAdapter(
                  child: RidePrefsSection(
                    defs: _prefDefs,
                    selected: _ridePrefs,
                    onChanged: (key, on) => setState(() => on ? _ridePrefs.add(key) : _ridePrefs.remove(key)),
                  ),
                ),
              ),
            ]),
      // Sticky: always reachable however long the list gets.
      bottomNavigationBar: _loading
          ? null
          : SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: Cap.surface,
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 14, offset: const Offset(0, -4))],
                ),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(stateIcon, size: 16, color: stateColor),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(stateText,
                          key: const ValueKey('prefs_save_state'),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: Cap.caption(size: 12.5, color: stateColor).copyWith(fontWeight: FontWeight.w700)),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  PrimaryButton(
                    label: _saving ? 'Saving...'.tr : 'Save Preferences'.tr,
                    onTap: _saving || _on.isEmpty ? null : _savePrefs,
                  ),
                ]),
              ),
            ),
    );
  }
}

/// The lower tiers from the profile / preferences reply (["Cab", "Prime
/// Sedan"]), blanks dropped.
List<String> lowerTierNames(Object? raw) => raw is List
    ? raw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList()
    : const [];

/// "Also take Cab, Prime Sedan rides".
String lowerTiersTitle(List<String> tiers) => 'Also take {tiers} rides'.trf({'tiers': tiers.join(', ')});

String get lowerTiersSubtitle => "More rides when it's busy. You earn the fare of the ride the rider booked.".tr;

/// The lower tiers a driver takes, from a profile / preferences reply: the
/// per-tier list when there is one (batch D13), else all of them when the old
/// switch is on, else none. Only names in [tiers].
Set<String> acceptedLowerTiersOf(Map d, List<String> tiers) {
  final list = d['lowerTiersAccepted'];
  if (list is List) {
    final names = list.map((e) => '$e'.trim()).toSet();
    return tiers.where(names.contains).toSet();
  }
  return d['acceptLowerTiers'] == true ? tiers.toSet() : <String>{};
}

/// A higher-tier driver's opt-in to rides booked for the lower tiers of the
/// same category: a card with a blue switch (all on / all off) and, with more
/// than one lower tier, one chip per tier (batch D13: "Mini cab, Prime cab").
class LowerTiersCard extends StatelessWidget {
  final List<String> tiers;
  final Set<String> selected;
  final ValueChanged<Set<String>>? onChanged;
  const LowerTiersCard({super.key, required this.tiers, required this.selected, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final value = tiers.any(selected.contains);
    final change = onChanged;
    return Container(
      key: const ValueKey('prefs_lower_tiers'),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: value ? Cap.accent : Cap.divider, width: value ? 2 : 1),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.10), shape: BoxShape.circle),
            child: Icon(Icons.layers_rounded, color: Cap.accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(lowerTiersTitle(tiers), style: Cap.body(size: 15, weight: FontWeight.w900)),
              const SizedBox(height: 3),
              Text(lowerTiersSubtitle, style: Cap.caption(size: 12.5)),
            ]),
          ),
          const SizedBox(width: 6),
          Switch(
            key: const ValueKey('prefs_lower_tiers_switch'),
            value: value,
            onChanged: change == null ? null : (on) => change(on ? tiers.toSet() : <String>{}),
            activeTrackColor: Cap.accent,
          ),
        ]),
        if (tiers.length > 1) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Text('Choose which ones:'.tr, style: Cap.caption(size: 12)),
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final t in tiers)
              FilterChip(
                key: ValueKey('prefs_lower_tier_$t'),
                label: Text(t),
                selected: selected.contains(t),
                showCheckmark: true,
                selectedColor: Cap.accent.withValues(alpha: 0.16),
                checkmarkColor: Cap.accent,
                onSelected: change == null
                    ? null
                    : (on) => change(on ? {...selected, t} : ({...selected}..remove(t))),
              ),
          ]),
        ],
      ]),
    );
  }
}

/// Plain icon for each service on the preferences tiles.
IconData serviceIcon(String key) => serviceIconOf(key);

/// Top of Ride preferences: "You're opted in to all rides" (green) when every
/// service the driver can take is on, else "{on} of {total} services on".
class OptInBanner extends StatelessWidget {
  final int on, total;
  const OptInBanner({super.key, required this.on, required this.total});

  @override
  Widget build(BuildContext context) {
    final all = on >= total;
    return Container(
      key: const ValueKey('prefs_optin_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: (all ? AppColors.green : Cap.muted).withValues(alpha: all ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        all ? "You're opted in to all rides".tr : "You're opted in to {on} of {total} services".trf({'on': '$on', 'total': '$total'}),
        key: const ValueKey('prefs_optin_title'),
        style: Cap.body(size: 15, weight: FontWeight.w700),
      ),
    );
  }
}

/// One service in the preferences grid, Rapido / Uber style: a white tile
/// with a dark border, the service icon and name, and a checkbox in the
/// corner (filled when the driver takes these rides). Always on (a driver-only
/// captain's one service): a plain check. Not enabled by the admin: greyed
/// out, a lock, and cannot be picked.
class ServiceGridCard extends StatelessWidget {
  final String title, sub, image;
  final IconData? icon;
  final bool selected, allowed, alwaysOn;
  final VoidCallback? onTap;
  const ServiceGridCard({
    super.key,
    required this.title,
    required this.sub,
    required this.image,
    this.icon,
    required this.selected,
    required this.allowed,
    this.alwaysOn = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final on = allowed && (selected || alwaysOn);
    final ink = Cap.ink;
    final card = Container(
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ink, width: 2.2),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Align(
                alignment: Alignment.topRight,
                child: Icon(
                  !allowed
                      ? Icons.lock_rounded
                      : alwaysOn
                          ? Icons.check_rounded
                          : on
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded,
                  size: 28,
                  color: ink,
                ),
              ),
              const Spacer(),
              Icon(icon ?? Icons.directions_car_rounded, size: 34, color: ink),
              const SizedBox(height: 6),
              // "Taxi · Prime Sedan" shrinks to fit rather than cut off.
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(title, maxLines: 1, style: Cap.body(size: 16, weight: FontWeight.w600, color: ink)),
              ),
              if (!allowed)
                Text('Not enabled by admin'.tr,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 11.5, color: AppColors.red)),
            ]),
          ),
        ),
      ),
    );
    return Semantics(
      button: onTap != null,
      selected: on,
      enabled: allowed,
      label: '$title${alwaysOn ? ', ${'always on'.tr}' : ''}${allowed ? '' : ', ${'not enabled by admin'.tr}'}',
      child: Opacity(opacity: allowed ? 1 : 0.45, child: card),
    );
  }
}
