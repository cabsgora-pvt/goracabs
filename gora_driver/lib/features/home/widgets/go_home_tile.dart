import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/map_start.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../history/ride_record.dart' show fmtTime;
import '../../ride/widgets/map_styles.dart' show kMapStyleNight;
import '../go_home.dart';

/// "Go Home" on the home screen's status sheet (lib/features/home/go_home.dart).
///
/// Off: a tile — "Go Home · 2 uses left today" — that opens the place picker.
/// On: where the driver is heading, until when, the uses left, and "Turn off".
/// Nothing at all when the admin has the feature off, or before the server
/// answered; offline only while a use is still running (to turn it off).
class GoHomeTile extends StatefulWidget {
  final bool online;
  const GoHomeTile({super.key, required this.online});

  /// How often the mode is read again while it is on (the server ends it on
  /// arrival / at its time). A test shortens it.
  static Duration refreshEvery = const Duration(seconds: 60);

  @override
  State<GoHomeTile> createState() => _GoHomeTileState();
}

class _GoHomeTileState extends State<GoHomeTile> {
  late final GoHomeController _c = GoHomeController.instance;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    if (widget.online || _c.state?.active == true) unawaited(_c.load());
    _sync();
  }

  @override
  void didUpdateWidget(GoHomeTile old) {
    super.didUpdateWidget(old);
    if (widget.online && !old.online) unawaited(_c.load());
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _tick?.cancel();
    super.dispose();
  }

  void _sync() {
    if (_c.state?.active == true) {
      _tick ??= Timer.periodic(GoHomeTile.refreshEvery, (_) => unawaited(_c.load()));
    } else {
      _tick?.cancel();
      _tick = null;
    }
  }

  void _changed() {
    if (!mounted) return;
    _sync();
    setState(() {});
    final notice = _c.takeEndNotice();
    if (notice != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(notice)));
      });
    }
  }

  Future<void> _off() async {
    final err = await _c.stop();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(err ?? 'Go Home is off.'.tr)));
  }

  @override
  Widget build(BuildContext context) {
    final s = _c.state;
    if (s == null) return const SizedBox.shrink();
    if (s.active) return Padding(padding: const EdgeInsets.only(top: 10), child: _active(s));
    if (!s.enabled || !widget.online) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: CapTile(
        key: const ValueKey('go_home_tile'),
        onTap: () => showGoHomeSheet(context),
        child: Row(children: [
          Icon(Icons.home_rounded, size: 20, color: Cap.ink),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Go Home'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14, weight: FontWeight.w800)),
              Text(goHomeUsesText(s.usesLeft),
                  key: const ValueKey('go_home_uses'),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
            ]),
          ),
          Icon(Icons.chevron_right_rounded, color: Cap.muted),
        ]),
      ),
    );
  }

  Widget _active(GoHomeState s) {
    final until = s.expiresAt != null ? fmtTime(s.expiresAt) : '';
    return Container(
      key: const ValueKey('go_home_active'),
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: Cap.accent.withValues(alpha: AppColors.dark ? 0.16 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Cap.accent.withValues(alpha: 0.45)),
      ),
      child: Row(children: [
        Container(
          width: 34, height: 34,
          decoration: const BoxDecoration(color: Cap.navy, shape: BoxShape.circle),
          child: const Icon(Icons.home_rounded, size: 19, color: Colors.white),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(until.isNotEmpty ? 'Go Home on · till {time}'.trf({'time': until}) : 'Go Home on'.tr,
                key: const ValueKey('go_home_title'),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 13.5, weight: FontWeight.w800)),
            const SizedBox(height: 1),
            Text(s.destination?.label ?? '',
                key: const ValueKey('go_home_destination'),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 12.5, weight: FontWeight.w600)),
            Text('Only rides towards it · {uses}'.trf({'uses': goHomeUsesText(s.usesLeft)}),
                key: const ValueKey('go_home_uses'),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 11.5)),
          ]),
        ),
        const SizedBox(width: 4),
        TextButton(
          key: const ValueKey('go_home_off'),
          onPressed: _c.busy ? null : _off,
          style: TextButton.styleFrom(
            foregroundColor: Cap.red,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: _c.busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Text('Turn off'.tr, style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.red)),
        ),
      ]),
    );
  }
}

/// The place picker: saved Home, a searched place, or a pin on the map — then
/// "Go Home to this place?" and the mode is turned on.
Future<void> showGoHomeSheet(BuildContext context) async {
  final c = GoHomeController.instance;
  final s = c.state ?? const GoHomeState();
  final choice = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Cap.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (ctx) => GoHomeSheet(state: s),
  );
  if (!context.mounted || choice == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  String? err;
  GoHomePlace? place;
  var save = false;
  if (choice == 'home' && s.home != null) {
    place = s.home;
    final ok = await confirmGoHome(context, s.home!, offerSave: false);
    if (ok == null) return;
    err = await c.startHome();
  } else {
    place = choice == 'map'
        ? await Navigator.push<GoHomePlace>(context, MaterialPageRoute(builder: (_) => const GoHomeMapPickPage()))
        : await Navigator.push<GoHomePlace>(context, MaterialPageRoute(builder: (_) => const GoHomeSearchPage()));
    if (place == null || !context.mounted) return;
    final ok = await confirmGoHome(context, place, offerSave: true, saveDefault: choice == 'set_home' || s.home == null);
    if (ok == null) return;
    save = ok;
    err = await c.start(place, saveAsHome: save);
  }
  messenger?.showSnackBar(SnackBar(
    content: Text(err ?? 'Go Home is on. You will get rides towards {place}.'.trf({'place': place?.label ?? ''})),
    backgroundColor: err != null ? Cap.red : null,
  ));
}

/// "Go Home to this place?" — null: cancelled; else whether to save it as Home.
Future<bool?> confirmGoHome(BuildContext context, GoHomePlace place, {required bool offerSave, bool saveDefault = false}) {
  var save = saveDefault;
  return showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        backgroundColor: Cap.surface,
        title: Text('Go Home to this place?'.tr, style: Cap.title(size: 18)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(place.label, key: const ValueKey('go_home_confirm_place'), maxLines: 3, overflow: TextOverflow.ellipsis,
              style: Cap.body(size: 14, weight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text('You will get only rides that take you closer to it.'.tr, style: Cap.caption(size: 12.5)),
          if (offerSave) ...[
            const SizedBox(height: 6),
            CheckboxListTile(
              key: const ValueKey('go_home_save'),
              value: save,
              onChanged: (v) => set(() => save = v == true),
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: Cap.accent,
              title: Text('Save as my home'.tr, style: Cap.body(size: 13.5)),
            ),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Cancel'.tr)),
          FilledButton(
            key: const ValueKey('go_home_start'),
            style: FilledButton.styleFrom(backgroundColor: Cap.navy, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, save),
            child: Text('Start'.tr),
          ),
        ],
      ),
    ),
  );
}

/// The sheet's body: what Go Home does, the uses left, and where to go.
/// Pops 'home' (saved Home), 'set_home' (no Home yet: search for it),
/// 'search' or 'map'.
class GoHomeSheet extends StatelessWidget {
  final GoHomeState state;
  const GoHomeSheet({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final none = state.usesLeft <= 0;
    final home = state.home;
    Widget row(String key, IconData icon, String title, String? sub, String result) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: CapTile(
            key: ValueKey(key),
            onTap: none ? null : () => Navigator.pop(context, result),
            child: Row(children: [
              Icon(icon, size: 21, color: none ? Cap.muted : Cap.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: Cap.body(size: 14.5, weight: FontWeight.w800, color: none ? Cap.muted : null)),
                  if (sub != null && sub.isNotEmpty)
                    Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
                ]),
              ),
              Icon(Icons.chevron_right_rounded, color: Cap.muted),
            ]),
          ),
        );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const CapSheetHandle(),
          const SizedBox(height: 12),
          Row(children: [
            Icon(Icons.home_rounded, color: Cap.accent),
            const SizedBox(width: 8),
            Expanded(child: Text('Go Home'.tr, style: Cap.title(size: 19))),
          ]),
          const SizedBox(height: 6),
          Text('Get only Taxi and Parcel rides that take you closer to your place. It turns off when you get there.'.tr,
              style: Cap.caption(size: 13)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: [
            CapChip(goHomeUsesText(state.usesLeft), key: const ValueKey('go_home_sheet_uses'), color: none ? Cap.red : Cap.green),
            CapChip(goHomeHoursText(state.maxHours), color: Cap.accent),
          ]),
          if (none) ...[
            const SizedBox(height: 10),
            Text('Try again tomorrow.'.tr, key: const ValueKey('go_home_none_left'), style: Cap.body(size: 13.5, color: Cap.red)),
          ],
          const SizedBox(height: 6),
          if (home != null)
            row('go_home_pick_home', Icons.home_rounded, 'Home'.tr, home.label, 'home')
          else
            row('go_home_pick_home', Icons.add_home_rounded, 'Set your home'.tr, 'Search for it once; next time it is one tap.'.tr, 'set_home'),
          row('go_home_pick_search', Icons.search_rounded, 'Search a place'.tr, null, 'search'),
          row('go_home_pick_map', Icons.pin_drop_rounded, 'Pick on the map'.tr, null, 'map'),
        ]),
      ),
    );
  }
}

/// A random Places billing-session token (letters and digits).
String _sessionToken() {
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final r = Random();
  return List.generate(24, (_) => chars[r.nextInt(chars.length)]).join();
}

/// Search a place for Go Home; pops the picked [GoHomePlace].
class GoHomeSearchPage extends StatefulWidget {
  const GoHomeSearchPage({super.key});
  /// How long typing must pause before a search. A test shortens it.
  static Duration debounce = const Duration(milliseconds: 350);
  @override
  State<GoHomeSearchPage> createState() => _GoHomeSearchPageState();
}

class _GoHomeSearchPageState extends State<GoHomeSearchPage> {
  final _q = TextEditingController();
  final _session = _sessionToken();
  Timer? _wait;
  List<PlaceSuggestion> _results = const [];
  bool _loading = false;
  bool _failed = false;
  int _seq = 0;

  @override
  void dispose() {
    _wait?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _typed(String v) {
    _wait?.cancel();
    _wait = Timer(GoHomeSearchPage.debounce, () => _search(v));
  }

  Future<void> _search(String v) async {
    final mine = ++_seq;
    if (v.trim().length < 2) {
      setState(() { _results = const []; _loading = false; _failed = false; });
      return;
    }
    setState(() { _loading = true; _failed = false; });
    final here = LastFix.current;
    List<PlaceSuggestion> out = const [];
    var failed = false;
    try {
      out = await GoHomePlaces.search(v, lat: here?.latitude, lng: here?.longitude, session: _session);
    } catch (_) {
      failed = true;
    }
    if (!mounted || mine != _seq) return;
    setState(() { _results = out; _loading = false; _failed = failed; });
  }

  Future<void> _pick(PlaceSuggestion s) async {
    setState(() => _loading = true);
    GoHomePlace? p;
    try {
      p = await GoHomePlaces.details(s, session: _session);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _loading = false);
    if (p == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open this place. Try another.'.tr)));
      return;
    }
    Navigator.pop(context, p);
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim();
    return Scaffold(
      backgroundColor: Cap.bg,
      appBar: blueAppBar('Search a place'.tr),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            key: const ValueKey('go_home_search_field'),
            controller: _q,
            autofocus: true,
            textInputAction: TextInputAction.search,
            onChanged: _typed,
            onSubmitted: _search,
            style: Cap.body(size: 15),
            decoration: Cap.input(hint: 'Area, street or landmark'.tr, prefix: Icon(Icons.search_rounded, color: Cap.muted)),
          ),
        ),
        if (_loading) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
        Expanded(
          child: _results.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _failed
                        ? 'Could not search. Check your internet and try again.'.tr
                        : (q.length >= 2 && !_loading ? 'No places found'.tr : 'Type at least 2 letters'.tr),
                    key: const ValueKey('go_home_search_hint'),
                    textAlign: TextAlign.center,
                    style: Cap.caption(size: 13.5),
                  ),
                )
              : ListView.separated(
                  itemCount: _results.length,
                  separatorBuilder: (_, __) => Divider(height: 1, color: Cap.divider),
                  itemBuilder: (_, i) {
                    final r = _results[i];
                    return ListTile(
                      key: ValueKey('go_home_result_$i'),
                      tileColor: Cap.surface,
                      leading: Icon(Icons.place_outlined, color: Cap.accent),
                      title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14.5, weight: FontWeight.w700)),
                      subtitle: r.subtitle.isEmpty ? null : Text(r.subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12.5)),
                      onTap: _loading ? null : () => _pick(r),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

/// Drop a pin for Go Home: the map opens where the driver is; the place under
/// the pin is picked. Pops the [GoHomePlace].
class GoHomeMapPickPage extends StatefulWidget {
  const GoHomeMapPickPage({super.key});
  @override
  State<GoHomeMapPickPage> createState() => _GoHomeMapPickPageState();
}

class _GoHomeMapPickPageState extends State<GoHomeMapPickPage> {
  late final CameraPosition _start = MapStart.initial();
  late LatLng _centre = _start.target;
  String _address = '';
  bool _looking = false;
  int _seq = 0;

  Future<void> _lookup() async {
    final mine = ++_seq;
    setState(() => _looking = true);
    final a = await GoHomePlaces.addressAt(_centre.latitude, _centre.longitude);
    if (!mounted || mine != _seq) return;
    setState(() { _address = a; _looking = false; });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Pick on the map'.tr),
      body: Stack(children: [
        Positioned.fill(
          child: GoogleMap(
            initialCameraPosition: _start,
            style: AppColors.dark ? kMapStyleNight : null,
            onCameraMove: (p) => _centre = p.target,
            onCameraIdle: _lookup,
            zoomControlsEnabled: false,
            myLocationButtonEnabled: false,
            mapToolbarEnabled: false,
            compassEnabled: false,
          ),
        ),
        // The pin's tip sits on the map's centre.
        const IgnorePointer(
          child: Center(
            child: Padding(
              padding: EdgeInsets.only(bottom: 40),
              child: Icon(Icons.location_on, size: 44, color: AppColors.red),
            ),
          ),
        ),
        Positioned(
          left: 16, right: 16, bottom: 16,
          child: SafeArea(
            child: CapCard(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(_looking ? 'Finding the address…'.tr : (_address.isNotEmpty ? _address : 'Move the map to put the pin on your place'.tr),
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14, weight: FontWeight.w700)),
                const SizedBox(height: 12),
                CapButton(
                  key: const ValueKey('go_home_map_set'),
                  label: 'Set this place'.tr,
                  icon: Icons.check_rounded,
                  height: 50,
                  onPressed: () => Navigator.pop(context,
                      GoHomePlace(lat: _centre.latitude, lng: _centre.longitude, address: _address)),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}
