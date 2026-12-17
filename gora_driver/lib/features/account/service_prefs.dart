import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../providers/driver_provider.dart';
import '../../services/driver_api_service.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../../l10n/l10n.dart';
import '../registration/widgets/vehicle_visuals.dart' show vehicleAssetFor, vehicleIconFor;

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

// ── Several services, never none (driver app 1.6.5) ─────────────────────────
// The driver picks any services they want — Taxi and / or the opt-ins — but
// at least one: the last one on cannot be turned off ([kKeepOneServiceText]).
// Saved with POST /auth/driver/preferences ([servicesBody]):
//   activeServices: [...]   the whole choice (a server that knows the field
//                           offers exactly these);
//   activeService: key      also, when exactly one is on — the field the
//                           current server reads (single choice);
//   accepts*: bool          every opt-in, on or off — what the current server
//                           falls back to when activeService is not sent:
//                           Taxi (unless the admin barred it) + the opted-in.
// So on the current server one service, or several WITH Taxi, are saved
// exactly; several WITHOUT Taxi come back with Taxi on as well, and the page
// shows what the server answered ([savedServicesOf]).

// "Taxi", not "Taxi / Cab": a Bike or Auto captain takes taxi rides too
// (client ask, Dec 2026). The cards show the driver's own vehicle
// ([taxiDefFor]).
const kTaxiDef = ServiceDef('taxi', 'Taxi', 'Point-to-point city rides', kTaxiImage);

/// The Taxi card for the driver's own vehicle type ("Taxi · Bike", the bike
/// photo), from the admin's type name; the plain one when none is known.
/// The title is already in the app's language.
ServiceDef taxiDefFor(String vehicleTypeName) {
  final name = vehicleTypeName.trim();
  if (name.isEmpty) return kTaxiDef;
  return ServiceDef('taxi', 'Taxi · {vehicle}'.trf({'vehicle': name}), kTaxiDef.sub, vehicleAssetFor(name));
}

/// [taxiDefFor] in place of the plain Taxi card, the other services as they are.
List<ServiceDef> serviceDefsFor(String vehicleTypeName, Iterable<ServiceDef> defs) =>
    [for (final s in defs) s.key == 'taxi' ? taxiDefFor(vehicleTypeName) : s];

/// The Taxi card's icon follows the vehicle (a two-wheeler for a Bike).
IconData serviceIconFor(String key, String vehicleTypeName) =>
    key == 'taxi' && vehicleTypeName.trim().isNotEmpty ? vehicleIconFor(vehicleTypeName) : serviceIconOf(key);

/// Plain icon for each service.
IconData serviceIconOf(String key) => switch (key) {
      'taxi' => Icons.local_taxi_rounded,
      'rental' => Icons.timer_outlined,
      'outstation' => Icons.alt_route_rounded,
      'hire_driver' => Icons.person_rounded,
      'delivery' => Icons.inventory_2_outlined,
      _ => Icons.directions_car_rounded,
    };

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

/// "Keep at least one service on": shown when the driver taps the last one.
const kKeepOneServiceText = 'Keep at least one service on';

/// A Hire-a-Driver-only captain (`driverOnly: true` on the profile): no
/// vehicle of their own — they drive the customer's car — so the server lets
/// them take Hire a Driver rides only (any other activeService → 400
/// DRIVER_ONLY). Their preferences show that one service, fixed and on.
bool isDriverOnly(Map? d) => d?['driverOnly'] == true;

/// The one line a driver-only captain sees instead of the service choice.
const kDriverOnlyText = 'Your account is for Hire a Driver rides';

/// A failed preferences save in words: the server's DRIVER_ONLY refusal in
/// the app's language, else the server's own text.
String prefsSaveError(Map res) =>
    res['code'] == 'DRIVER_ONLY' ? 'Your account is for Hire a Driver rides only'.tr : '${res['error']}';

/// The driver's saved single service (`activeService`), or null when the
/// server has none (several services, or an older app / server).
String? activeServiceOf(Map? d) {
  final v = d?['activeService']?.toString();
  return v != null && _allowField.containsKey(v) ? v : null;
}

/// [keys] in the app's order (Taxi first), unknown keys dropped.
List<String> orderedServices(Iterable<String> keys) {
  final set = keys.toSet();
  return [for (final s in kAllServiceDefs) if (set.contains(s.key)) s.key];
}

/// The services the driver takes, as [d] (a profile, or a save reply merged
/// over one) says, Taxi first:
///  * `activeServices` — the whole choice, from a server that keeps it;
///  * else the one `activeService`;
///  * else the older rule: Taxi (unless the admin barred it — and, with
///    [usable], only when it can be taken) plus every opted-in service.
/// With [reply] (a save reply): null when it says nothing about services —
/// no activeServices and no activeService key at all — then what was sent
/// stands.
List<String>? savedServicesOf(Map? d, {bool Function(String key)? usable, bool reply = false}) {
  if (d == null) return reply ? null : const [];
  final list = d['activeServices'];
  if (list is List) {
    final keys = orderedServices(list.map((e) => '$e'));
    if (keys.isNotEmpty) return keys;
  }
  final one = activeServiceOf(d);
  if (one != null) return [one];
  // A reply without activeService at all: a server from before single choice.
  if (reply && !d.containsKey('activeService') && list is! List) return null;
  return orderedServices([
    if (d[_allowField['taxi']] != false && (usable == null || usable('taxi'))) 'taxi',
    for (final e in _acceptsField.entries)
      if (d[e.value] == true && d[_allowField[e.key]] != false) e.key,
  ]);
}

/// What a save reply ([reply] = its `preferences`) says the driver now takes,
/// read with the admin's allow* flags from [profile] (the reply has none).
/// Null when it says nothing about services.
List<String>? savedServicesFromReply(Map? reply, Map profile, {bool Function(String key)? usable}) {
  if (reply == null) return null;
  return savedServicesOf({
    for (final k in _allowField.values)
      if (profile.containsKey(k)) k: profile[k],
    ...reply,
  }, usable: usable, reply: true);
}

/// "Taxi, Rental" in the app's language.
String serviceNames(Iterable<String> keys) => [
      for (final k in orderedServices(keys)) kAllServiceDefs.firstWhere((s) => s.key == k).title.tr,
    ].join(', ');

/// What home's "Ride preferences" card can show under its title: "Now: Taxi
/// / Cab, Rental", or "Choose your services" when none is known. Reads the
/// shared profile, which [syncSavedServices] keeps up to date.
String servicesSummaryOf(Map? d) {
  final keys = savedServicesOf(d) ?? const [];
  if (keys.isEmpty) return 'Choose your services'.tr;
  return 'Now: {service}'.trf({'service': serviceNames(keys)});
}

/// Tells the shared profile what was just saved, so home's "Ride preferences"
/// card shows the new services without a reload. A screen built without the
/// provider above it (some tests) is simply skipped.
void syncSavedServices(BuildContext context, List<String> services) {
  try {
    Provider.of<DriverProvider>(context, listen: false).mergeData({
      'activeServices': orderedServices(services),
      'activeService': services.length == 1 ? services.single : null,
      for (final e in _acceptsField.entries) e.value: services.contains(e.key),
    });
  } on ProviderNotFoundException {
    // No shared profile above this screen — nothing to update.
  }
}

/// The service to show on when the server has none the driver can take:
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

/// The body that saves [services] (one or more) — see the note at the top.
Map<String, dynamic> servicesBody(Iterable<String> services) {
  final keys = orderedServices(services);
  return {
    'activeServices': keys,
    if (keys.length == 1) 'activeService': keys.single,
    for (final e in _acceptsField.entries) e.value: keys.contains(e.key),
  };
}

/// The body that saves [key] as the only service.
Map<String, dynamic> singleServiceBody(String key) => servicesBody([key]);

/// [on] with [key] switched; null — nothing changes — when that would leave
/// no service on.
Set<String>? toggleService(Set<String> on, String key) {
  if (on.contains(key)) {
    if (on.length <= 1) return null;
    return {...on}..remove(key);
  }
  return {...on, key};
}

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
            // A vehicle photo (the Taxi card, [taxiDefFor]) is shown whole.
            image, fit: image.contains('/vehicles/') ? BoxFit.contain : BoxFit.cover,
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
  /// The services on (shown and saved); never empty once loaded.
  Set<String> _on = {};
  /// "Keep at least one service on" under the title, after tapping the last.
  bool _keepOne = false;
  bool _saving = false, _loaded = false;
  Set<String>? _vehicleServices;
  List<RidePrefDef> _prefDefs = const [];
  Set<String> _ridePrefs = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _driverOnly => isDriverOnly(_d);

  bool _usable(String key) =>
      serviceAllowedFor(_d, key) &&
      (_driverOnly ? key == 'hire_driver' : _vehicleServices == null || _vehicleServices!.contains(key));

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
            _on = (savedServicesOf(_d, usable: _usable) ?? const []).where(_usable).toSet();
            // Driver-only: Hire a Driver is their one service, always on.
            if (_driverOnly && _usable('hire_driver')) _on = {'hire_driver'};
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

  /// Switches [key] on or off and saves at once — except the last one on,
  /// which stays on with "Keep at least one service on".
  Future<void> _toggle(String key) async {
    final next = toggleService(_on, key);
    if (next == null) {
      setState(() => _keepOne = true);
      return;
    }
    final before = _on;
    setState(() { _on = next; _keepOne = false; _saving = true; });
    Map<String, dynamic> res = {};
    try {
      res = await DriverApiService.updatePreferences(servicesBody(next));
    } catch (_) {
      res = {'error': 'Could not reach the server'.tr};
    }
    if (!mounted) return;
    final p = res['preferences'] as Map?;
    setState(() {
      if (res['error'] != null) {
        _on = before;
      } else {
        // What the server kept (it may add Taxi — see the note at the top).
        final saved = savedServicesFromReply(p, _d, usable: _usable);
        if (saved != null && saved.isNotEmpty) _on = saved.where(_usable).toSet();
      }
      _saving = false;
    });
    if (res['error'] == null) syncSavedServices(context, orderedServices(_on));
    if (res['error'] != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Not saved: {e}'.trf({'e': prefsSaveError(res)})), backgroundColor: AppColors.red));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final shown = serviceDefsFor(vehicleTypeNameOf(_d), kAllServiceDefs.where((s) => _usable(s.key)));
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
              Text(_driverOnly ? kDriverOnlyText.tr : 'Turn on the services you want — at least one'.tr,
                  key: const ValueKey('sheet_services_hint'), style: Cap.caption(size: 12.5)),
            ])),
            if (_saving)
              Padding(padding: const EdgeInsets.only(right: 4),
                  child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent)))
            else
              CapRoundAction(icon: Icons.close_rounded, size: 36, tooltip: 'Close'.tr, onTap: () => Navigator.pop(context)),
          ]),
          if (_keepOne) ...[
            const SizedBox(height: 10),
            CapBanner(
              key: const ValueKey('sheet_keep_one'),
              icon: Icons.info_outline_rounded,
              tone: CapTone.warning,
              text: kKeepOneServiceText.tr,
            ),
          ],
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
                        value: _on.contains(s.key),
                        // Driver-only: their one service, fixed.
                        alwaysOn: _driverOnly,
                        onChanged: _saving || _driverOnly ? null : (_) => _toggle(s.key),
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
