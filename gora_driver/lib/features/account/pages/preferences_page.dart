import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../service_prefs.dart';

/// Ride preferences, full page: a two-per-row grid of the services the
/// driver's OWN vehicle type offers (VehicleType.services — a Bike shows Taxi
/// and Parcel only), of which the driver picks ONE (radio style: tapping
/// another switches to it) — the server then offers only that service. A
/// service the admin has not allowed is greyed out and locked. Below: the
/// admin-defined ride preferences, for a higher tier (Prime SUV) a switch to
/// also take its category's lower-tier rides (Cab, Prime Sedan), and a sticky
/// Save. Saved with POST /auth/driver/preferences {activeService, …}.
class PreferencesPage extends StatefulWidget {
  static const route = '/preferences';
  const PreferencesPage({super.key});
  @override
  State<PreferencesPage> createState() => _PreferencesPageState();
}

class _PreferencesPageState extends State<PreferencesPage> {
  /// The profile as loaded (allow* flags, accepts*, activeService).
  Map<String, dynamic> _d = const {};
  /// The one service picked on screen; null = none can be shown selected.
  String? _active;
  /// What the server has (null = no single service yet: an older app saved).
  String? _savedActive;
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
  bool _acceptLowerTiers = false;
  // What the server last confirmed, to tell "saved" from "unsaved changes".
  String _savedSig = '';

  String get _sig => [
        _active, (_ridePrefs.toList()..sort()).join(','),
        _lowerTiers.isNotEmpty && _acceptLowerTiers,
      ].join('|');
  String get _serverSig => [
        _savedActive, _savedPrefs, _lowerTiers.isNotEmpty && _savedLower,
      ].join('|');
  String _savedPrefs = '';
  bool _savedLower = false;
  bool get _dirty => !_loading && _sig != _savedSig;

  bool _offered(String key) => _vehicleServices == null || _vehicleServices!.contains(key);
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
        _lowerTiers = lowerTierNames(d['lowerTiers']);
        _acceptLowerTiers = d['acceptLowerTiers'] == true;
        _savedActive = activeServiceOf(_d);
        _active = _savedActive != null
            ? (_usable(_savedActive!) ? _savedActive : null)
            : defaultSingleService(_d, _usable);
      }
    } catch (_) {}
    final loadedDefs = await defs;
    // Always clear the loader — never leave the page stuck on the spinner.
    if (mounted) {
      setState(() {
        _prefDefs = loadedDefs;
        _loading = false;
        _savedPrefs = (_ridePrefs.toList()..sort()).join(',');
        _savedLower = _acceptLowerTiers;
        _savedSig = _serverSig;
      });
    }
  }

  Future<void> _savePrefs() async {
    final active = _active;
    if (active == null) return;
    setState(() => _saving = true);
    try {
      final res = await DriverApiService.updatePreferences({
        ...singleServiceBody(active),
        // Only sent once the list loaded, so a failed load never clears them.
        if (_prefDefs.isNotEmpty) 'ridePreferences': _ridePrefs.toList(),
        // Only when the switch is on screen.
        if (_lowerTiers.isNotEmpty) 'acceptLowerTiers': _acceptLowerTiers,
      });
      if (!mounted) return;
      if (res['error'] != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Save failed: {e}'.trf({'e': res['error']})), backgroundColor: AppColors.red));
        return;
      }
      final prefs = res['preferences'] as Map<String, dynamic>?;
      setState(() {
        // A server from before single choice sends no activeService back.
        _savedActive = activeServiceOf(prefs) ?? active;
        _active = _savedActive;
        if (prefs?['ridePreferences'] is List) _ridePrefs = ridePrefKeysOf(prefs?['ridePreferences']);
        if (prefs?['lowerTiers'] is List) _lowerTiers = lowerTierNames(prefs?['lowerTiers']);
        _acceptLowerTiers = (prefs?['acceptLowerTiers'] as bool?) ?? _acceptLowerTiers;
        _savedPrefs = (_ridePrefs.toList()..sort()).join(',');
        _savedLower = _acceptLowerTiers;
        _savedSig = _serverSig;
      });
      syncSavedService(context, _savedActive!);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Preferences saved'.tr), backgroundColor: AppColors.green));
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
    final shown = kAllServiceDefs.where((s) => _offered(s.key)).toList();
    final current = _active == null ? null : kAllServiceDefs.where((s) => s.key == _active).firstOrNull;
    // The saved service is no longer offered (vehicle changed / admin turned it off).
    final lost = _savedActive != null && !_usable(_savedActive!);
    final (String stateText, Color stateColor, IconData stateIcon) = _active == null
        ? ('Pick one service to get ride requests'.tr, AppColors.orange, Icons.touch_app_rounded)
        : _savedActive == null
            ? ('Choose one service and tap Save'.tr, AppColors.orange, Icons.edit_note_rounded)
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
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('SERVICE'.tr, style: Cap.caption(size: 11).copyWith(fontWeight: FontWeight.w800, letterSpacing: 1.6)),
                    const SizedBox(height: 4),
                    Text('Choose the rides you want'.tr, style: Cap.title(size: 24)),
                    const SizedBox(height: 4),
                    Text(
                        current == null
                            ? 'Pick one — you get ride requests only for that service'.tr
                            : 'Pick one — now: {name}'.trf({'name': current.title.tr}),
                        key: const ValueKey('prefs_selected_count'),
                        style: Cap.caption(size: 13)),
                    if (lost) ...[
                      const SizedBox(height: 10),
                      CapBanner(
                        key: const ValueKey('prefs_lost'),
                        icon: Icons.warning_amber_rounded,
                        tone: CapTone.warning,
                        text: 'Your saved service is not available for your vehicle or account any more. Pick another one.'.tr,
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
                      crossAxisCount: 2, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 0.82),
                  delegate: SliverChildListDelegate([
                    for (final s in shown)
                      ServiceGridCard(
                        key: ValueKey('svc_card_${s.key}'),
                        title: s.title.tr,
                        sub: s.sub.tr,
                        image: s.image,
                        selected: _active == s.key,
                        allowed: _allowed(s.key),
                        onTap: _saving || !_allowed(s.key) ? null : () => setState(() => _active = s.key),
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
                      value: _acceptLowerTiers,
                      onChanged: _saving ? null : (v) => setState(() => _acceptLowerTiers = v),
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
                    onTap: _saving || _active == null ? null : _savePrefs,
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

/// A higher-tier driver's opt-in to rides booked for the lower tiers of the
/// same category: a card with a blue switch.
class LowerTiersCard extends StatelessWidget {
  final List<String> tiers;
  final bool value;
  final ValueChanged<bool>? onChanged;
  const LowerTiersCard({super.key, required this.tiers, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('prefs_lower_tiers'),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: value ? Cap.accent : Cap.divider, width: value ? 2 : 1),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10, offset: const Offset(0, 4))],
      ),
      child: Row(children: [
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
          onChanged: onChanged,
          activeTrackColor: Cap.accent,
        ),
      ]),
    );
  }
}

/// One service in the preferences grid: a big image, the name, and a blue
/// check when the driver takes these trips. A service the admin has not
/// enabled for this driver is greyed out and cannot be picked.
class ServiceGridCard extends StatelessWidget {
  final String title, sub, image;
  final bool selected, allowed, alwaysOn;
  final VoidCallback? onTap;
  const ServiceGridCard({
    super.key,
    required this.title,
    required this.sub,
    required this.image,
    required this.selected,
    required this.allowed,
    this.alwaysOn = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final on = allowed && selected;
    final card = AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: on ? Cap.accent : Cap.divider, width: on ? 2 : 1),
        boxShadow: [
          BoxShadow(
              color: (on ? AppColors.primary : Colors.black).withValues(alpha: on ? 0.16 : 0.05),
              blurRadius: on ? 16 : 10,
              offset: const Offset(0, 4)),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Stack(children: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: (on ? Cap.accent : Cap.muted).withValues(alpha: on ? 0.08 : 0.06),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    padding: const EdgeInsets.all(8),
                    child: Image.asset(image,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Center(
                              child: Container(
                                width: 64,
                                height: 64,
                                decoration: BoxDecoration(
                                    color: Cap.accent.withValues(alpha: 0.12), shape: BoxShape.circle),
                                child: Icon(Icons.local_taxi_rounded, size: 34, color: Cap.accent),
                              ),
                            )),
                  ),
                ),
                const SizedBox(height: 10),
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 15, weight: FontWeight.w900)),
                const SizedBox(height: 2),
                Text(allowed ? sub : 'Not enabled by admin'.tr,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Cap.caption(size: 11.5, color: allowed ? null : AppColors.red)),
              ]),
            ),
            Positioned(
              top: 16,
              right: 16,
              child: Container(
                decoration: BoxDecoration(color: Cap.surface, shape: BoxShape.circle),
                child: Icon(
                  !allowed
                      ? Icons.lock_rounded
                      : on
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                  size: 26,
                  color: !allowed
                      ? Cap.muted
                      : on
                          ? Cap.accent
                          : Cap.muted.withValues(alpha: 0.7),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
    return Semantics(
      button: onTap != null,
      selected: on,
      enabled: allowed,
      label: '$title${alwaysOn ? ', ${'always on'.tr}' : ''}${allowed ? '' : ', ${'not enabled by admin'.tr}'}',
      child: Opacity(opacity: allowed ? 1 : 0.5, child: card),
    );
  }
}
