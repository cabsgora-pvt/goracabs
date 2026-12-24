import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../l10n/l10n.dart';
import '../../providers/driver_provider.dart';
import '../../utils/phone_input.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../account/pages/support_page.dart';
import '../registration/vehicle_categories.dart' show vehicleFamilyOf;
import '../registration/vehicle_selection_page.dart';
import 'vehicle_review.dart';
import 'vehicles_api.dart';

/// Account → My vehicles: every vehicle of the driver, the one in use marked
/// "Active", "Set active" on the others, delete (with a confirm), and "Add
/// vehicle" (the registration category → tier picker and details form).
///
/// Admin approval (1.7.9): an added vehicle is "Approval pending" until Gora
/// has checked its documents, and only an approved one can be set active. A
/// rejected one says "Not approved" with the reason and offers "Upload
/// documents again" (vehicle_review.dart). A 'vehicle_review' push reloads the
/// list ([VehiclesApi.reloads]). The server refuses a switch or deleting the
/// active vehicle during a ride, and deleting the last vehicle. A banner says
/// when someone tried to add one of this driver's plates to another account.
///
/// Shift taxis (one car, two drivers): an own vehicle can be shared with up to
/// three co-drivers by mobile number, and a co-driver taken off again. A
/// vehicle someone shared with this driver says whose it is, and once the
/// owner removes the access it can only be deleted.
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
    VehiclesApi.reloads.addListener(_reload);
    _load();
  }

  @override
  void dispose() {
    VehiclesApi.reloads.removeListener(_reload);
    super.dispose();
  }

  /// A vehicle was approved / not approved (its push): the list again.
  void _reload() {
    if (mounted) _load();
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

  /// The server's message for a refusal, in the app's language when it is
  /// one we know. [v]: the vehicle it is about (a shared car's rejection
  /// reads differently).
  String _refusal(Map<String, dynamic> r, String fallback, {MyVehicle? v}) {
    switch (r['code']) {
      case 'ON_RIDE':
        return 'You are on a ride. You can change vehicles after it ends.'.tr;
      case 'LAST_VEHICLE':
        return 'You need at least one vehicle. Add another vehicle before deleting this one.'.tr;
      case 'TYPE_UNAVAILABLE':
        return 'This vehicle type is not offered right now. Contact support.'.tr;
      case vehicleNotApprovedCode:
        return vehicleNotApprovedText(r['reviewStatus'], owned: v?.owned ?? true);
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
        _toast(_refusal(r, 'Could not switch the vehicle', v: v), error: true);
        // Not approved (after all): the list shows where it stands now.
        if (r['code'] == vehicleNotApprovedCode) _load();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busyId = null);
        _toast('Could not switch the vehicle'.tr, error: true);
      }
    }
  }

  /// Not approved: its documents again (filled in from before), then pending.
  Future<void> _uploadAgain(MyVehicle v) async {
    if (_busyId != null) return;
    final r = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => VehicleDocsResubmitPage(vehicle: v)),
    );
    if (r == null || !mounted) return;
    if (r['code'] == 'VEHICLE_ALREADY_APPROVED') {
      _toast('This vehicle is already approved.'.tr);
      await _load();
      return;
    }
    setState(() => _list = VehicleList.fromJson(r));
    _toast('Documents sent. Gora will check them and let you know.'.tr);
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
        content: Text([
          v.active
              ? '{plate} is the vehicle you drive now. Your next vehicle will become active.'.trf({'plate': formatPlate(v.registrationNumber)})
              : '{plate} will be removed from your vehicles.'.trf({'plate': formatPlate(v.registrationNumber)}),
          if (v.sharedWith.isNotEmpty) 'Your co-drivers will lose access to it.'.tr,
        ].join('\n\n')),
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
    // Only the family already driven (Cab → cabs, Bike → bikes).
    final families = {for (final v in _list.vehicles) vehicleFamilyOf(v.typeForImage)};
    final added = await Navigator.pushNamed(context, VehicleSelectionPage.route,
        arguments: {'mode': VehicleFlowMode.add, 'families': families.toList()});
    if (!mounted) return;
    await _load();
    if (added is Map && mounted) {
      final v = MyVehicle.fromJson(added);
      // Waiting for approval: the server's message, in the app's language
      // (its own `message` is English).
      _toast(!v.approved
          ? 'Sent to Gora for approval. You can use this vehicle once its documents are approved.'.tr
          : v.owned
              ? 'Vehicle added. Tap "Set active" to drive it.'.tr
              : 'Vehicle added — shared by {owner}. Tap "Set active" to drive it.'.trf({'owner': ownerName(v)}));
    }
  }

  /// Share an own vehicle: the co-driver's number in a sheet, which reports
  /// a refusal there so the number can be fixed.
  Future<void> _share(MyVehicle v) async {
    if (_busyId != null) return;
    if (!v.canShareMore) {
      _toast(shareRefusalText(const {'code': 'SHARE_LIMIT'}), error: true);
      return;
    }
    final r = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Cap.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (_) => ShareVehicleSheet(vehicle: v),
    );
    if (r == null || !mounted) return;
    final before = v.sharedWith.map((c) => c.id).toSet();
    final list = VehicleList.fromJson(r);
    setState(() => _list = list);
    CoDriver? added;
    for (final x in list.vehicles) {
      if (x.id != v.id) continue;
      for (final c in x.sharedWith) {
        if (!before.contains(c.id)) added = c;
      }
    }
    final plate = formatPlate(v.registrationNumber);
    _toast(added != null && added.name.isNotEmpty
        ? 'Shared with {name}. They can now add {plate} in their app.'.trf({'name': added.name, 'plate': plate})
        : 'Vehicle shared. Your co-driver can now add {plate} in their app.'.trf({'plate': plate}));
  }

  Future<void> _unshare(MyVehicle v, CoDriver c) async {
    if (_busyId != null) return;
    final name = c.name.isNotEmpty ? c.name : 'this co-driver'.tr;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove {name}?'.trf({'name': name})),
        content: Text('{name} will no longer be able to drive {plate} on Gora.'
            .trf({'name': name, 'plate': formatPlate(v.registrationNumber)})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          TextButton(
            key: const ValueKey('vehicle-unshare-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.red),
            child: Text('Remove'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = v.id);
    try {
      final r = await VehiclesApi.unshare(v.id, c.id);
      if (!mounted) return;
      if (r['success'] == true && r['vehicles'] is List) {
        setState(() { _list = VehicleList.fromJson(r); _busyId = null; });
        _toast('Co-driver removed'.tr);
      } else {
        setState(() => _busyId = null);
        _toast(_refusal(r, 'Could not remove the co-driver'), error: true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busyId = null);
        _toast('Could not remove the co-driver'.tr, error: true);
      }
    }
  }

  Future<void> _dismissAlerts() async {
    setState(() => _list = VehicleList(vehicles: _list.vehicles, onRide: _list.onRide, maxVehicles: _list.maxVehicles));
    try { await VehiclesApi.dismissAlerts(); } catch (_) {}
  }

  /// Hire a Driver (registered without a vehicle): nothing to add here.
  bool get _driverOnly {
    try {
      return context.watch<DriverProvider>().driverOnly;
    } catch (_) {
      return false; // no profile provider above (a test)
    }
  }

  @override
  Widget build(BuildContext context) {
    final driverOnly = _driverOnly;
    return Scaffold(
      backgroundColor: Cap.tile,
      appBar: capAppBar('My vehicles'.tr),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          children: [
            if (driverOnly) const DriverOnlyServiceCard(),
            ..._body(driverOnly: driverOnly),
          ],
        ),
      ),
      bottomNavigationBar: _loading || _error != null || driverOnly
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

  List<Widget> _body({bool driverOnly = false}) {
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
      if (!driverOnly || _list.vehicles.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Text('The active vehicle is the one you get rides for. Switch any time you are not on a ride.'.tr,
              style: Cap.caption(size: 13)),
        ),
      if (_list.vehicles.isEmpty && !driverOnly)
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
          onShare: () => _share(v),
          onUnshare: (c) => _unshare(v, c),
          onUploadAgain: () => _uploadAgain(v),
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
  final VoidCallback onActivate, onDelete, onShare, onUploadAgain;
  final ValueChanged<CoDriver> onUnshare;
  const _VehicleCard({
    super.key,
    required this.v,
    required this.busy,
    required this.disabled,
    required this.canSwitch,
    required this.canDelete,
    required this.onActivate,
    required this.onDelete,
    required this.onShare,
    required this.onUnshare,
    required this.onUploadAgain,
  });

  @override
  Widget build(BuildContext context) {
    // Pending / not approved, or a borrowed car taken back: cannot be set active.
    final canSet = canSwitch && v.canActivate;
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
        if (!v.owned) ...[
          const SizedBox(height: 10),
          _SharedBy(v: v),
        ],
        VehicleReviewBox(v: v, enabled: !busy && !disabled, onUploadAgain: onUploadAgain),
        const SizedBox(height: 10),
        Row(children: [
          if (!v.active)
            Expanded(
              child: SizedBox(
                height: 42,
                child: OutlinedButton.icon(
                  key: ValueKey('vehicle-activate-${v.id}'),
                  // Only an approved vehicle; a borrowed one the owner took
                  // back cannot be driven.
                  onPressed: busy || disabled || !canSet ? null : onActivate,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Cap.accent,
                    side: BorderSide(color: canSet ? Cap.accent : Cap.divider),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: busy
                      ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent))
                      : const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: Text('Set active'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            )
          else if (v.accessRemoved || !v.approved)
            Expanded(
              child: Text('Set another vehicle active to go online'.tr,
                  style: Cap.body(size: 12.5, weight: FontWeight.w700, color: AppColors.red)),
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
        if (v.owned) _CoDrivers(v: v, enabled: !busy && !disabled, onShare: onShare, onRemove: onUnshare),
      ]),
    );
  }
}

/// "Shared by Ramesh", and once the owner took it back, why it cannot be driven.
class _SharedBy extends StatelessWidget {
  final MyVehicle v;
  const _SharedBy({required this.v});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(key: ValueKey('vehicle-shared-by-${v.id}'), children: [
          Icon(Icons.people_alt_outlined, size: 17, color: Cap.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text('Shared by {owner}'.trf({'owner': ownerName(v)}),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Cap.body(size: 13, weight: FontWeight.w700, color: Cap.accent)),
          ),
        ]),
        if (v.accessRemoved) ...[
          const SizedBox(height: 8),
          Container(
            key: ValueKey('vehicle-access-removed-${v.id}'),
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            decoration: BoxDecoration(
              color: AppColors.red.withValues(alpha: AppColors.dark ? 0.16 : 0.07),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.red.withValues(alpha: 0.35)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.block_rounded, size: 18, color: AppColors.red),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Access removed by the owner'.tr,
                      style: Cap.body(size: 13.5, weight: FontWeight.w800, color: AppColors.red)),
                  const SizedBox(height: 2),
                  Text('You can no longer drive this vehicle. You can delete it.'.tr,
                      style: Cap.body(size: 12.5, weight: FontWeight.w600).copyWith(height: 1.3)),
                ]),
              ),
            ]),
          ),
        ],
      ]);
}

/// An own vehicle's co-drivers (each with a remove button) and "Share with a co-driver".
class _CoDrivers extends StatelessWidget {
  final MyVehicle v;
  final bool enabled;
  final VoidCallback onShare;
  final ValueChanged<CoDriver> onRemove;
  const _CoDrivers({required this.v, required this.enabled, required this.onShare, required this.onRemove});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 4),
        Divider(height: 1, color: Cap.divider.withValues(alpha: 0.7)),
        if (v.sharedWith.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text('CO-DRIVERS'.tr, style: Cap.overline()),
          for (final c in v.sharedWith)
            Padding(
              key: ValueKey('vehicle-codriver-${v.id}-${c.id}'),
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                CapAvatar(name: c.name, radius: 16),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c.name.isNotEmpty ? c.name : 'Co-driver'.tr,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 13.5, weight: FontWeight.w800)),
                    if (c.phoneMasked.isNotEmpty)
                      Text(c.phoneMasked, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
                  ]),
                ),
                IconButton(
                  key: ValueKey('vehicle-unshare-${v.id}-${c.id}'),
                  tooltip: 'Remove'.tr,
                  onPressed: enabled ? () => onRemove(c) : null,
                  icon: Icon(Icons.person_remove_outlined, size: 20, color: enabled ? AppColors.red : Cap.muted),
                ),
              ]),
            ),
        ],
        const SizedBox(height: 4),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: ValueKey('vehicle-share-${v.id}'),
            onPressed: enabled ? onShare : null,
            style: TextButton.styleFrom(foregroundColor: Cap.accent, padding: const EdgeInsets.symmetric(horizontal: 6)),
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 19),
            label: Text(
              v.canShareMore ? 'Share with a co-driver'.tr : 'Up to {n} co-drivers'.trf({'n': VehiclesApi.maxCoDrivers}),
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ]);
}

/// The owner's name for "Shared by …" ('the owner' when the server sent none).
String ownerName(MyVehicle v) => v.sharedFromName.isNotEmpty ? v.sharedFromName : 'the owner'.tr;

/// A refused share, in the app's language when it is one we know.
String shareRefusalText(Map<String, dynamic> r) {
  switch (r['code']) {
    case 'DRIVER_NOT_FOUND':
      return 'No Gora Captain has this number. Ask them to sign up first.'.tr;
    case 'SELF':
      return "That is your own number. Enter your co-driver's number.".tr;
    case 'NOT_OWNER':
      return 'Only the owner can share this vehicle.'.tr;
    case 'SHARE_LIMIT':
      return 'A vehicle can be shared with up to {n} co-drivers. Remove one to add another.'.trf({'n': VehiclesApi.maxCoDrivers});
    case 'ALREADY_SHARED':
      return 'This vehicle is already shared with this driver.'.tr;
    case 'BAD_PHONE':
      return 'Enter a valid 10-digit phone number'.tr;
    case 'RATE_LIMITED':
      return 'Too many tries. Please try again later.'.tr;
  }
  final e = (r['error'] ?? '').toString().trim();
  return e.isNotEmpty ? e : 'Could not share the vehicle'.tr;
}

/// An Indian mobile number to share with: 10 digits starting 6–9 (a +91 / 0
/// prefix is dropped), or null.
String? shareablePhone(String input) {
  var d = input.replaceAll(RegExp(r'\D'), '');
  if (d.length == 12 && d.startsWith('91')) d = d.substring(2);
  if (d.length == 11 && d.startsWith('0')) d = d.substring(1);
  return RegExp(r'^[6-9]\d{9}$').hasMatch(d) ? d : null;
}

/// "Share with a co-driver": the co-driver's mobile number → POST share. Pops
/// with the new vehicle list; a refusal stays on the sheet to fix the number.
class ShareVehicleSheet extends StatefulWidget {
  final MyVehicle vehicle;
  const ShareVehicleSheet({super.key, required this.vehicle});

  @override
  State<ShareVehicleSheet> createState() => _ShareVehicleSheetState();
}

class _ShareVehicleSheetState extends State<ShareVehicleSheet> {
  final _phone = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final phone = shareablePhone(_phone.text);
    if (phone == null) {
      setState(() => _error = 'Enter a valid 10-digit phone number'.tr);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await VehiclesApi.share(widget.vehicle.id, phone);
      if (!mounted) return;
      if (r['success'] == true && r['vehicles'] is List) {
        Navigator.pop(context, r);
        return;
      }
      setState(() {
        _busy = false;
        _error = shareRefusalText(r);
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not share the vehicle. Check your internet and try again.'.tr;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.vehicle;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const CapSheetHandle(),
            const SizedBox(height: 14),
            Text('Share with a co-driver'.tr, style: Cap.title(size: 19)),
            const SizedBox(height: 8),
            Align(alignment: AlignmentDirectional.centerStart, child: _Plate(text: formatPlate(v.registrationNumber))),
            const SizedBox(height: 10),
            Text(
                'Your co-driver adds this vehicle in their Gora Captain app and drives it in their shift. Only one of you can be online with it at a time.'
                    .tr,
                style: Cap.caption(size: 13).copyWith(height: 1.35)),
            const SizedBox(height: 16),
            Text("Co-driver's mobile number".tr, style: Cap.body(size: 13.5, weight: FontWeight.w700)),
            const SizedBox(height: 8),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                height: 52,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: Cap.tile,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Cap.divider),
                ),
                alignment: Alignment.center,
                child: Text('+91', style: Cap.body(size: 16, weight: FontWeight.w800)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  key: const ValueKey('vehicle-share-phone'),
                  controller: _phone,
                  autofocus: true,
                  keyboardType: TextInputType.phone,
                  style: Cap.body(size: 17, weight: FontWeight.w700).copyWith(letterSpacing: 1.2),
                  // A pasted "+91 98765 43210" keeps the number, not the code.
                  inputFormatters: const [IndianPhoneInputFormatter()],
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  onSubmitted: (_) => _submit(),
                  decoration: Cap.input(hint: 'Mobile number'.tr),
                ),
              ),
            ]),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Row(key: const ValueKey('vehicle-share-error'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.error_outline_rounded, size: 18, color: AppColors.red),
                const SizedBox(width: 6),
                Expanded(child: Text(_error!, style: Cap.body(size: 13, weight: FontWeight.w700, color: AppColors.red))),
              ]),
            ],
            const SizedBox(height: 18),
            CapButton(
              key: const ValueKey('vehicle-share-submit'),
              label: 'Share'.tr,
              icon: Icons.person_add_alt_1_rounded,
              loading: _busy,
              onPressed: _submit,
            ),
          ]),
        ),
      ),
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

/// Hire a Driver (registered without a vehicle): what they drive instead —
/// customers' own cars — in place of the vehicle list's "Add vehicle".
class DriverOnlyServiceCard extends StatelessWidget {
  const DriverOnlyServiceCard({super.key});

  static const _pink = Color(0xFFDB2777);

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('vehicle-driver-only'),
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Cap.surface,
          borderRadius: BorderRadius.circular(Cap.radius + 2),
          border: Border.all(color: _pink.withValues(alpha: 0.35)),
          boxShadow: Cap.softShadow,
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: _pink.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.person_pin_rounded, color: _pink),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Hire a Driver'.tr, style: Cap.body(size: 15.5, weight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text("You drive customers' own cars, so you do not need a vehicle of your own.".tr,
                  style: Cap.caption(size: 13).copyWith(height: 1.35)),
            ]),
          ),
        ]),
      );
}
