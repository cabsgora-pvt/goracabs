import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../l10n/l10n.dart';
import '../../providers/driver_provider.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../account/pages/support_page.dart';
import '../registration/vehicle_selection_page.dart';
import 'vehicles_api.dart';

/// Account → My vehicles: every vehicle of the driver, the one in use marked
/// "Active", "Set active" on the others, delete (with a confirm), and "Add
/// vehicle" (the registration category → tier picker and details form).
///
/// No admin approval: an added vehicle can be made active at once. The server
/// refuses a switch or deleting the active vehicle during a ride, and deleting
/// the last vehicle. A banner says when someone tried to add one of this
/// driver's plates to another account.
class MyVehiclesPage extends StatefulWidget {
  static const route = '/vehicles';
  const MyVehiclesPage({super.key});

  @override
  State<MyVehiclesPage> createState() => _MyVehiclesPageState();
}

class _MyVehiclesPageState extends State<MyVehiclesPage> {
  VehicleList _list = const VehicleList();
  bool _loading = true;
  String? _error;
  /// The vehicle an action is running for ('' = the page itself).
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await VehiclesApi.list();
      if (!mounted) return;
      if (r['vehicles'] is! List) {
        setState(() { _loading = false; _error = (r['error'] ?? 'Could not load your vehicles').toString(); });
        return;
      }
      setState(() { _list = VehicleList.fromJson(r); _loading = false; _error = null; });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = 'Could not load your vehicles'; });
    }
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? AppColors.red : null,
    ));
  }

  /// The server's message for a refusal, in the app's language when it is one we know.
  String _refusal(Map<String, dynamic> r, String fallback) {
    switch (r['code']) {
      case 'ON_RIDE':
        return 'You are on a ride. You can change vehicles after it ends.'.tr;
      case 'LAST_VEHICLE':
        return 'You need at least one vehicle. Add another vehicle before deleting this one.'.tr;
      case 'TYPE_UNAVAILABLE':
        return 'This vehicle type is not offered right now. Contact support.'.tr;
    }
    final e = (r['error'] ?? '').toString();
    return e.isNotEmpty ? e : fallback.tr;
  }

  Future<void> _activate(MyVehicle v) async {
    if (_busyId != null) return;
    setState(() => _busyId = v.id);
    try {
      final r = await VehiclesApi.activate(v.id);
      if (!mounted) return;
      if (r['success'] == true) {
        // The home screen, ID card … read the vehicle from the profile.
        final dp = context.read<DriverProvider>();
        final fields = r['driver'];
        if (fields is Map) dp.setData({...?dp.data, ...Map<String, dynamic>.from(fields)});
        setState(() { _list = VehicleList.fromJson(r); _busyId = null; });
        _toast('Now driving {plate}'.trf({'plate': formatPlate(v.registrationNumber)}));
      } else {
        setState(() => _busyId = null);
        _toast(_refusal(r, 'Could not switch the vehicle'), error: true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busyId = null);
        _toast('Could not switch the vehicle'.tr, error: true);
      }
    }
  }

  Future<void> _delete(MyVehicle v) async {
    if (_busyId != null) return;
    if (_list.vehicles.length <= 1) {
      _toast('You need at least one vehicle. Add another vehicle before deleting this one.'.tr, error: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete this vehicle?'.tr),
        content: Text(v.active
            ? '{plate} is the vehicle you drive now. Your next vehicle will become active.'.trf({'plate': formatPlate(v.registrationNumber)})
            : '{plate} will be removed from your vehicles.'.trf({'plate': formatPlate(v.registrationNumber)})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          TextButton(
            key: const ValueKey('vehicle-delete-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.red),
            child: Text('Delete'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = v.id);
    try {
      final r = await VehiclesApi.remove(v.id);
      if (!mounted) return;
      if (r['success'] == true) {
        setState(() { _list = VehicleList.fromJson(r); _busyId = null; });
        // Deleting the active one made another active: the profile follows.
        if (v.active) context.read<DriverProvider>().loadProfile();
        _toast('Vehicle deleted'.tr);
      } else {
        setState(() => _busyId = null);
        _toast(_refusal(r, 'Could not delete the vehicle'), error: true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busyId = null);
        _toast('Could not delete the vehicle'.tr, error: true);
      }
    }
  }

  Future<void> _add() async {
    if (_list.vehicles.length >= _list.maxVehicles) {
      _toast('You can have up to {n} vehicles. Delete one to add another.'.trf({'n': _list.maxVehicles}), error: true);
      return;
    }
    final added = await Navigator.pushNamed(context, VehicleSelectionPage.route, arguments: {'mode': VehicleFlowMode.add});
    if (!mounted) return;
    await _load();
    if (added is Map && mounted) {
      _toast('Vehicle added. Tap "Set active" to drive it.'.tr);
    }
  }

  Future<void> _dismissAlerts() async {
    setState(() => _list = VehicleList(vehicles: _list.vehicles, onRide: _list.onRide, maxVehicles: _list.maxVehicles));
    try { await VehiclesApi.dismissAlerts(); } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Cap.tile,
      appBar: capAppBar('My vehicles'.tr),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          children: _body(),
        ),
      ),
      bottomNavigationBar: _loading || _error != null
          ? null
          : CapBottomBar(
              child: CapButton(
                key: const ValueKey('vehicle-add'),
                label: 'Add vehicle'.tr,
                icon: Icons.add_rounded,
                tone: _list.vehicles.length >= _list.maxVehicles ? CapButtonTone.secondary : CapButtonTone.primary,
                onPressed: _busyId != null ? null : _add,
              ),
            ),
    );
  }

  List<Widget> _body() {
    if (_loading) {
      return [
        for (var i = 0; i < 2; i++)
          Container(
            height: 128,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(Cap.radius + 2)),
          ),
      ];
    }
    if (_error != null) {
      return [
        const SizedBox(height: 40),
        CapEmpty(
          icon: Icons.cloud_off_rounded,
          title: 'Could not load your vehicles'.tr,
          message: 'Check your internet connection and try again.'.tr,
          action: CapButton(label: 'Retry'.tr, tone: CapButtonTone.secondary, onPressed: () {
            setState(() { _loading = true; _error = null; });
            _load();
          }),
        ),
      ];
    }
    return [
      for (final a in _list.alerts.where((a) => a.type == 'claim_attempt'))
        _AlertBanner(
          key: ValueKey('vehicle-alert-${a.registrationNumber}'),
          text: 'Someone tried to add your vehicle {plate} to another account. If this was not you, please contact support.'
              .trf({'plate': formatPlate(a.registrationNumber)}),
          onDismiss: _dismissAlerts,
          onSupport: () => Navigator.pushNamed(context, SupportPage.route),
        ),
      if (_list.onRide)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: CapBanner(
            key: const ValueKey('vehicle-on-ride'),
            icon: Icons.info_outline_rounded,
            text: 'You are on a ride. You can change vehicles after it ends.'.tr,
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Text('The active vehicle is the one you get rides for. Switch any time you are not on a ride.'.tr,
            style: Cap.caption(size: 13)),
      ),
      if (_list.vehicles.isEmpty)
        CapEmpty(icon: Icons.directions_car_rounded, title: 'No vehicles yet'.tr, message: 'Add the vehicle you drive.'.tr),
      for (final v in _list.vehicles)
        _VehicleCard(
          key: ValueKey('vehicle-${v.id}'),
          v: v,
          busy: _busyId == v.id,
          disabled: _busyId != null && _busyId != v.id,
          canSwitch: !_list.onRide,
          canDelete: _list.vehicles.length > 1,
          onActivate: () => _activate(v),
          onDelete: () => _delete(v),
        ),
    ];
  }
}

class _AlertBanner extends StatelessWidget {
  final String text;
  final VoidCallback onDismiss;
  final VoidCallback onSupport;
  const _AlertBanner({super.key, required this.text, required this.onDismiss, required this.onSupport});

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
        decoration: BoxDecoration(
          color: AppColors.red.withValues(alpha: AppColors.dark ? 0.16 : 0.07),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(Icons.gpp_maybe_outlined, color: AppColors.red, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: Cap.body(size: 13.5, weight: FontWeight.w600).copyWith(height: 1.35))),
          ]),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(spacing: 4, children: [
              TextButton(onPressed: onSupport, child: Text('Contact support'.tr, style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.accent))),
              TextButton(
                key: const ValueKey('vehicle-alert-dismiss'),
                onPressed: onDismiss,
                child: Text('OK'.tr, style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.muted)),
              ),
            ]),
          ),
        ]),
      );
}

class _VehicleCard extends StatelessWidget {
  final MyVehicle v;
  final bool busy, disabled, canSwitch, canDelete;
  final VoidCallback onActivate, onDelete;
  const _VehicleCard({
    super.key,
    required this.v,
    required this.busy,
    required this.disabled,
    required this.canSwitch,
    required this.canDelete,
    required this.onActivate,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final details = [
      if (v.model.isNotEmpty) v.model,
      if (v.year != null) '${v.year}',
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(Cap.radius + 2),
        border: Border.all(color: v.active ? Cap.green : Cap.divider.withValues(alpha: 0.7), width: v.active ? 1.6 : 1),
        boxShadow: Cap.softShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(
            width: 92,
            height: 64,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(14)),
            child: VehicleTypeImage(vt: v.typeForImage, width: 84, height: 56),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(v.vehicleTypeName.isEmpty ? 'Vehicle'.tr : v.vehicleTypeName,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 15.5, weight: FontWeight.w800)),
                ),
                if (v.active) ...[
                  const SizedBox(width: 8),
                  CapChip('Active'.tr, key: const ValueKey('vehicle-active-chip'), color: Cap.green, icon: Icons.check_circle_rounded),
                ],
              ]),
              if (details.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(details, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12.5)),
              ],
              const SizedBox(height: 6),
              _Plate(text: formatPlate(v.registrationNumber)),
            ]),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          if (!v.active)
            Expanded(
              child: SizedBox(
                height: 42,
                child: OutlinedButton.icon(
                  key: ValueKey('vehicle-activate-${v.id}'),
                  onPressed: busy || disabled || !canSwitch ? null : onActivate,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Cap.accent,
                    side: BorderSide(color: canSwitch ? Cap.accent : Cap.divider),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: busy
                      ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent))
                      : const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: Text('Set active'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            )
          else
            Expanded(
              child: Text('You get rides for this vehicle'.tr,
                  style: Cap.body(size: 12.5, weight: FontWeight.w700, color: Cap.green)),
            ),
          const SizedBox(width: 8),
          IconButton(
            key: ValueKey('vehicle-delete-${v.id}'),
            tooltip: 'Delete'.tr,
            onPressed: busy || disabled ? null : onDelete,
            icon: Icon(Icons.delete_outline_rounded, color: canDelete ? AppColors.red : Cap.muted),
          ),
        ]),
      ]),
    );
  }
}

/// The registration number as a small Indian number plate (always light, like the real one).
class _Plate extends StatelessWidget {
  final String text;
  const _Plate({required this.text});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0xFF111111), width: 1.6),
        ),
        child: Text(text.isEmpty ? '—' : text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, letterSpacing: 1.1, color: Color(0xFF111111))),
      );
}
