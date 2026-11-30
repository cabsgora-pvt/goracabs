import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../providers/driver_provider.dart';
import '../../services/driver_api_service.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../../l10n/l10n.dart';

// Shared definitions + UI for the driver's service preferences, used by the
// "Preference" top-sheet (opened from the home bar) and the Preferences page.

class ServiceDef {
  final String key;   // matches the backend accepts* / allow* keys
  final String title;
  final String sub;
  final String image; // asset (service images copied from the user app)
  const ServiceDef(this.key, this.title, this.sub, this.image);
}

// Taxi is always on and shown separately; these are the opt-in services.
const kServiceDefs = <ServiceDef>[
  ServiceDef('rental', 'Rental', 'Hourly rental packages', 'assets/images/services/rental.png'),
  ServiceDef('outstation', 'Outstation', 'City-to-city long rides', 'assets/images/services/outstation.png'),
  ServiceDef('hire_driver', 'Hire a Driver', "Drive customer's own car", 'assets/images/services/hire_driver.png'),
  ServiceDef('delivery', 'Parcel Delivery', 'Pick up & deliver packages', 'assets/images/services/delivery.png'),
];

const kTaxiImage = 'assets/images/services/taxi.png';

// ── One service at a time (driver app 1.5.3) ────────────────────────────────
// Trip preferences is single choice: the driver takes rides of ONE service —
// Taxi or one of the opt-ins — sent as `activeService` (the server then
// offers only that service). The accepts* flags go along so a server from
// before single choice still gets the nearest thing.

const kTaxiDef = ServiceDef('taxi', 'Taxi / Cab', 'Point-to-point city rides', kTaxiImage);

/// Every service a driver can pick, Taxi first.
const kAllServiceDefs = <ServiceDef>[kTaxiDef, ...kServiceDefs];

const _allowField = {
  'taxi': 'allowTaxi', 'rental': 'allowRental', 'outstation': 'allowOutstation',
  'hire_driver': 'allowHireDriver', 'delivery': 'allowDelivery',
};
const _acceptsField = {
  'rental': 'acceptsRental', 'outstation': 'acceptsOutstation',
  'hire_driver': 'acceptsHireDriver', 'delivery': 'acceptsDelivery',
};

/// Whether the admin lets this driver take [key] (profile allow* flags; a
/// missing flag is allowed).
bool serviceAllowedFor(Map d, String key) => d[_allowField[key]] != false;

/// The driver's saved single service (`activeService`), or null when the
/// server has none (older app / server: taxi + every opted-in service).
String? activeServiceOf(Map? d) {
  final v = d?['activeService']?.toString();
  return v != null && _allowField.containsKey(v) ? v : null;
}

/// Tells the shared profile what was just saved, so home's "Ride preferences"
/// card shows the new service without a reload. A screen built without the
/// provider above it (some tests) is simply skipped.
void syncSavedService(BuildContext context, String service) {
  try {
    Provider.of<DriverProvider>(context, listen: false).mergeData({'activeService': service});
  } on ProviderNotFoundException {
    // No shared profile above this screen — nothing to update.
  }
}

/// The service to show selected when the server has no single service yet:
/// Taxi when it can be taken, else the first opted-in one, else the first
/// that can be taken.
String? defaultSingleService(Map d, bool Function(String key) usable) {
  if (usable('taxi')) return 'taxi';
  for (final k in _acceptsField.keys) {
    if (d[_acceptsField[k]] == true && usable(k)) return k;
  }
  for (final s in kAllServiceDefs) {
    if (usable(s.key)) return s.key;
  }
  return null;
}

/// The body that saves [key] as the one service.
Map<String, dynamic> singleServiceBody(String key) => {
      'activeService': key,
      for (final e in _acceptsField.entries) e.value: e.key == key,
    };

/// The services the driver's own vehicle type offers (GET /vehicles/types →
/// `services` of the type named [typeName]; 'parcel' is the parcel service).
/// Null when not known — no types, no such type, or no list — and then every
/// service is shown, as before.
Set<String>? servicesForVehicle(List<Map<String, dynamic>> types, String typeName) {
  final name = typeName.trim().toLowerCase();
  if (name.isEmpty) return null;
  for (final t in types) {
    if ((t['name'] ?? '').toString().trim().toLowerCase() != name) continue;
    final list = t['services'];
    if (list is! List || list.isEmpty) return null;
    final out = <String>{};
    for (final x in list) {
      final k = x.toString() == 'parcel' ? 'delivery' : x.toString();
      if (_allowField.containsKey(k)) out.add(k);
    }
    return out.isEmpty ? null : out;
  }
  return null;
}

/// [servicesForVehicle] from the server; null on any failure.
Future<Set<String>?> loadVehicleServices(String typeName) async {
  if (typeName.trim().isEmpty) return null;
  try {
    return servicesForVehicle(await DriverApiService.getVehicleTypes(), typeName);
  } catch (_) {
    return null;
  }
}

/// The driver's vehicle type name from a profile.
String vehicleTypeNameOf(Map d) =>
    (d['selectedVehicleTypeName'] ?? d['vehicleType'] ?? '').toString();

// A premium service row: service image + title/subtitle + a switch
// (or an "Always On" chip when [alwaysOn]).
class ServiceToggleTile extends StatelessWidget {
  final String title, sub, image;
  final bool value;
  final bool alwaysOn;
  /// One of a single-choice group: a radio mark instead of a switch, and the
  /// whole tile picks it.
  final bool single;
  final ValueChanged<bool>? onChanged;
  const ServiceToggleTile({
    super.key,
    required this.title,
    required this.sub,
    required this.image,
    this.value = false,
    this.alwaysOn = false,
    this.single = false,
    this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final on = alwaysOn || value;
    final tile = Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: on ? Cap.accent.withValues(alpha: 0.05) : Cap.tile,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: on ? Cap.accent.withValues(alpha: 0.5) : Colors.transparent, width: 1.4),
      ),
      child: Row(children: [
        // Service image tile
        Container(
          width: 50, height: 50,
          decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(12)),
          clipBehavior: Clip.antiAlias,
          child: Image.asset(
            image, fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Icon(Icons.directions_car_rounded, color: Cap.accent),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14.5, weight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
        ])),
        const SizedBox(width: 6),
        alwaysOn
            ? CapChip('Always on'.tr, color: AppColors.green)
            : single
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(value ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                        color: value ? Cap.accent : Cap.muted),
                  )
                : Switch(value: value, onChanged: onChanged, activeTrackColor: Cap.accent),
      ]),
    );
    if (!single) return tile;
    return Semantics(
      selected: value,
      button: true,
      label: title,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onChanged == null ? null : () => onChanged!(true), child: tile),
    );
  }
}

// ── Ride preferences (admin-defined: pet friendly, extra luggage …) ─────────

class RidePrefDef {
  final String key, name, description, icon;
  const RidePrefDef({required this.key, required this.name, this.description = '', this.icon = 'star'});

  static RidePrefDef? fromJson(Map<String, dynamic> m) {
    final key = (m['key'] ?? '').toString().trim();
    final name = (m['name'] ?? '').toString().trim();
    if (key.isEmpty || name.isEmpty) return null;
    return RidePrefDef(
      key: key,
      name: name,
      description: (m['description'] ?? '').toString(),
      icon: (m['icon'] ?? 'star').toString(),
    );
  }
}

/// Admin icon name → Material icon.
IconData ridePrefIcon(String name) => switch (name) {
      'pets' => Icons.pets_rounded,
      'luggage' => Icons.luggage_rounded,
      'accessible' => Icons.accessible_rounded,
      'ac_unit' => Icons.ac_unit_rounded,
      'smoke_free' => Icons.smoke_free_rounded,
      'child_care' => Icons.child_care_rounded,
      'music_note' => Icons.music_note_rounded,
      _ => Icons.star_rounded,
    };

/// Active ride preferences from GET /ride-preferences; empty on any failure.
Future<List<RidePrefDef>> loadRidePrefDefs() async {
  try {
    final res = await DriverApiService.getRidePreferences();
    final rows = res['preferences'];
    if (rows is! List) return const [];
    return rows
        .whereType<Map>()
        .map((r) => RidePrefDef.fromJson(Map<String, dynamic>.from(r)))
        .whereType<RidePrefDef>()
        .toList();
  } catch (_) {
    return const [];
  }
}

/// The driver's chosen preference keys (profile / save reply `ridePreferences`).
Set<String> ridePrefKeysOf(Object? raw) =>
    raw is List ? raw.map((k) => k.toString()).toSet() : <String>{};

/// "Ride preferences you offer" — one switch per admin-defined preference.
/// Renders nothing when the admin has none.
class RidePrefsSection extends StatelessWidget {
  final List<RidePrefDef> defs;
  final Set<String> selected;
  final void Function(String key, bool on)? onChanged;
  const RidePrefsSection({super.key, required this.defs, required this.selected, this.onChanged});

  @override
  Widget build(BuildContext context) {
    if (defs.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CapSectionTitle('Ride preferences you offer'.tr, padding: const EdgeInsets.fromLTRB(2, 8, 2, 4)),
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
        child: Text('Riders who need these are matched with you first'.tr, style: Cap.caption(size: 12)),
      ),
      for (final d in defs) _RidePrefTile(
        def: d,
        value: selected.contains(d.key),
        onChanged: onChanged == null ? null : (v) => onChanged!(d.key, v),
      ),
    ]);
  }
}

class _RidePrefTile extends StatelessWidget {
  final RidePrefDef def;
  final bool value;
  final ValueChanged<bool>? onChanged;
  const _RidePrefTile({required this.def, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: value ? Cap.accent.withValues(alpha: 0.05) : Cap.tile,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: value ? Cap.accent.withValues(alpha: 0.5) : Colors.transparent, width: 1.4),
        ),
        child: Row(children: [
          Container(
            width: 44, height: 44,
            decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(12)),
            child: Icon(ridePrefIcon(def.icon), color: Cap.accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(def.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14.5, weight: FontWeight.w800)),
            if (def.description.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(def.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
            ],
          ])),
          const SizedBox(width: 6),
          Switch(value: value, onChanged: onChanged, activeTrackColor: Cap.accent),
        ]),
      );
}

// ── "Preference" top sheet ───────────────────────────────────────────────────
// A unique panel that slides down from the top with just the service toggles.
// Opened by the single Preference icon in the home app bar.
Future<void> showServicePrefsTopSheet(BuildContext context) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Preferences'.tr,
    barrierColor: Colors.black45,
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (_, __, ___) => const Align(alignment: Alignment.topCenter, child: _ServicePrefsSheet()),
    transitionBuilder: (_, anim, __, child) => SlideTransition(
      position: Tween(begin: const Offset(0, -1), end: Offset.zero)
          .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
      child: child,
    ),
  );
}

class _ServicePrefsSheet extends StatefulWidget {
  const _ServicePrefsSheet();
  @override
  State<_ServicePrefsSheet> createState() => _ServicePrefsSheetState();
}

class _ServicePrefsSheetState extends State<_ServicePrefsSheet> {
  Map<String, dynamic> _d = const {};
  String? _active;
  bool _saving = false, _loaded = false;
  Set<String>? _vehicleServices;
  List<RidePrefDef> _prefDefs = const [];
  Set<String> _ridePrefs = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _usable(String key) =>
      serviceAllowedFor(_d, key) && (_vehicleServices == null || _vehicleServices!.contains(key));

  Future<void> _load() async {
    final defs = loadRidePrefDefs();
    try {
      final res = await DriverApiService.getProfile();
      final d = (res['driver'] ?? res) as Map?;
      if (d != null) {
        _d = Map<String, dynamic>.from(d);
        _vehicleServices = await loadVehicleServices(vehicleTypeNameOf(_d));
        if (mounted) {
          setState(() {
            _ridePrefs = ridePrefKeysOf(d['ridePreferences']);
            final saved = activeServiceOf(_d);
            _active = saved != null && _usable(saved) ? saved : null;
          });
        }
      }
    } catch (_) {}
    final loadedDefs = await defs;
    if (mounted) setState(() { _prefDefs = loadedDefs; _loaded = true; });
  }

  // Saved straight away, like the service choice above.
  Future<void> _toggleRidePref(String key, bool on) async {
    final before = Set<String>.from(_ridePrefs);
    setState(() {
      on ? _ridePrefs.add(key) : _ridePrefs.remove(key);
      _saving = true;
    });
    Map<String, dynamic> res = {};
    try {
      res = await DriverApiService.updatePreferences({'ridePreferences': _ridePrefs.toList()});
    } catch (_) {
      res = {'error': 'Could not reach the server'.tr};
    }
    if (!mounted) return;
    final p = res['preferences'] as Map?;
    setState(() {
      if (p != null && p['ridePreferences'] is List) {
        _ridePrefs = ridePrefKeysOf(p['ridePreferences']);
      } else if (res['error'] != null) {
        _ridePrefs = before;
      }
      _saving = false;
    });
    if (res['error'] != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Not saved: {e}'.trf({'e': res['error']})), backgroundColor: AppColors.red));
    }
  }

  /// Picks [key] as the one service and saves it at once.
  Future<void> _pick(String key) async {
    if (key == _active) return;
    final before = _active;
    setState(() { _active = key; _saving = true; });
    Map<String, dynamic> res = {};
    try {
      res = await DriverApiService.updatePreferences(singleServiceBody(key));
    } catch (_) {
      res = {'error': 'Could not reach the server'.tr};
    }
    if (!mounted) return;
    final p = res['preferences'] as Map?;
    setState(() {
      if (res['error'] != null) {
        _active = before;
      } else if (p != null && activeServiceOf(p) != null) {
        _active = activeServiceOf(p);
      }
      _saving = false;
    });
    if (res['error'] == null && _active != null) syncSavedService(context, _active!);
    if (res['error'] != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Not saved: {e}'.trf({'e': res['error']})), backgroundColor: AppColors.red));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final shown = kAllServiceDefs.where((s) => _usable(s.key)).toList();
    return Material(
      color: Colors.transparent,
      child: Container(
        margin: EdgeInsets.only(top: mq.padding.top + 6, left: 10, right: 10),
        // Admin-defined ride preferences can make this taller than the screen.
        constraints: BoxConstraints(maxHeight: mq.size.height - mq.padding.top - 24),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
        decoration: BoxDecoration(
          color: Cap.surface,
          borderRadius: BorderRadius.circular(22),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 20, offset: const Offset(0, 6))],
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Ride preferences'.tr, style: Cap.title(size: 19)),
              const SizedBox(height: 2),
              Text('Pick one service — you get requests only for it'.tr, style: Cap.caption(size: 12.5)),
            ])),
            if (_saving)
              Padding(padding: const EdgeInsets.only(right: 4),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent)))
            else
              CapRoundAction(icon: Icons.close_rounded, size: 36, tooltip: 'Close'.tr, onTap: () => Navigator.pop(context)),
          ]),
          const SizedBox(height: 16),
          if (!_loaded)
            Padding(padding: const EdgeInsets.all(24), child: CircularProgressIndicator(color: Cap.accent, strokeWidth: 2.6))
          else
            Flexible(
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ...shown.map((s) => ServiceToggleTile(
                        key: ValueKey('sheet_svc_${s.key}'),
                        title: s.title.tr, sub: s.sub.tr, image: s.image,
                        value: _active == s.key,
                        single: true,
                        onChanged: _saving ? null : (_) => _pick(s.key),
                      )),
                  RidePrefsSection(
                    defs: _prefDefs,
                    selected: _ridePrefs,
                    onChanged: _saving ? null : _toggleRidePref,
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}
