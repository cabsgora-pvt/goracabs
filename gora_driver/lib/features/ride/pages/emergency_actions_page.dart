import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/constants/app_colors.dart';
import '../../account/pages/sos_page.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../services/support_contact.dart';
import '../../../utils/call_util.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../logic/share_location.dart';

// SOS / Emergency Actions for the driver (same as rider side).
class EmergencyActionsPage extends StatefulWidget {
  final String? rideId;
  const EmergencyActionsPage({super.key, this.rideId});
  @override
  State<EmergencyActionsPage> createState() => _EmergencyActionsPageState();
}

class _EmergencyActionsPageState extends State<EmergencyActionsPage> {
  // The admin's support number (App Config → support.phone). It used to be a
  // made-up "18001234567"; with none configured the call goes to 112.
  String? _safetyNumber;
  static const _policeNumber = '112';

  bool _callDefault = false;

  /// The SOS alert raised on opening (C4): null while it is on its way.
  SosOutcome? _sos;

  /// The contact "Place call to default contact" rings: the driver's first
  /// SOS contact on the server (Account → SOS contacts). It used to be a
  /// separate phone number kept only on this phone, which the SOS alert and
  /// the SOS contacts screen knew nothing about.
  SosDefaultContact? _default;
  bool _contactsLoaded = false;

  @override
  void initState() {
    super.initState();
    _load();
    _loadSafetyNumber();
    _loadDefaultContact();
    _raiseAlert();
  }

  Future<void> _loadSafetyNumber() async {
    final c = await SupportContact.load();
    if (c.phone.isNotEmpty && mounted) setState(() => _safetyNumber = c.phone);
  }

  Future<void> _loadDefaultContact() async {
    Object? contacts;
    try {
      final res = await DriverApiService.getSosContacts();
      contacts = res['contacts'];
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _default = defaultSosContact(contacts);
      _contactsLoaded = true;
    });
  }

  // Notify admin + safety team the moment SOS is opened (with ride + location).
  Future<void> _raiseAlert() async {
    final dp = context.read<DriverProvider>();
    double? lat, lng;
    try {
      final pos = await LocationService.getCurrentLocation();
      if (pos != null) { lat = pos.latitude; lng = pos.longitude; }
    } catch (_) {}
    var outcome = SosOutcome.failed;
    try {
      final res = await DriverApiService.sendSosAlert({
        'rideId': widget.rideId,
        'triggeredBy': 'driver',
        'name': dp.name,
        'phone': dp.phone,
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
      });
      outcome = sosOutcomeOf(res);
    } catch (_) {}
    if (mounted) setState(() => _sos = outcome);
  }

  /// What happened to the alert, in the words C4 allows, and 112 — always
  /// the first thing on this screen.
  Widget _sosStatus() {
    final o = _sos;
    final ok = o == SosOutcome.escalated;
    final color = ok ? AppColors.green : AppColors.red;
    return Container(
      key: const ValueKey('sos-status'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          o == null
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(ok ? Icons.check_circle_rounded : Icons.info_rounded, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(o == null ? 'Sending your SOS…'.tr : sosOutcomeText(o),
                key: const ValueKey('sos-status-text'),
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppColors.textDark)),
          ),
        ]),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          key: const ValueKey('sos-call-112'),
          onPressed: () => _dial(_policeNumber),
          icon: const Icon(Icons.local_police_rounded),
          label: Text('Call 112 now'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.red,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(52),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ]),
    );
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    // The old phone-only default (sos_default_contact) is not used any more.
    await prefs.remove(legacySosDefaultKey);
    if (mounted) {
      setState(() => _callDefault = prefs.getBool('sos_call_default') ?? false);
    }
  }

  // Routed through dialPhone: this used to launch only when canLaunchUrl said
  // yes, which on Android 11+ without a DIAL query is always no — so Call Police
  // and Call Safety Team silently did nothing. dialPhone never gates on it, and
  // shows the number if the dialer cannot open.
  Future<void> _dial(String number) => dialPhone(number, context: context);

  /// The SOS contacts screen, where contacts are added and removed; the
  /// default is read again on the way back.
  Future<void> _openSosContacts() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const SosPage()));
    if (mounted) await _loadDefaultContact();
  }

  Future<void> _toggleDefault(bool v) async {
    if (v && _default == null) {
      await _openSosContacts();
      if (_default == null) return;
    }
    setState(() => _callDefault = v);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('sos_call_default', v);
    final d = _default;
    if (v && d != null) _dial(d.phone);
  }

  void _siren() => Navigator.push(context, MaterialPageRoute(builder: (_) => const _SirenPage()));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.white, elevation: 0, scrolledUnderElevation: 0, foregroundColor: AppColors.textDark,
        bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Container(height: 1, color: AppColors.divider)),
        title: Text('Emergency Actions'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        _sosStatus(),
        const SizedBox(height: 16),
        Text('Emergency'.tr, style: TextStyle(color: AppColors.textGrey, fontSize: 14)),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Expanded(child: Text('Place call to default contact'.tr, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.textDark))),
            Switch(
              key: const Key('sos-default-switch'),
              value: _callDefault && _default != null,
              onChanged: _toggleDefault,
              activeTrackColor: Cap.accent,
            ),
          ]),
        ),
        if (_contactsLoaded) _defaultContactLine(),
        const SizedBox(height: 16),
        GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.5,
          children: [
            _actionCard(Icons.notifications_active, 'Call Police'.tr, () => _dial(_policeNumber)),
            _actionCard(Icons.volume_up, 'Siren'.tr, _siren),
            _actionCard(Icons.headset_mic, 'Call Safety Team'.tr, () => _dial(safetyNumberOr112(_safetyNumber))),
            // Batch D7: family / friends see where the captain is.
            KeyedSubtree(
              key: const Key('sos-share-location'),
              child: _actionCard(Icons.share_location_rounded, 'Share live location'.tr,
                  () => shareMyLocation(context, rideId: widget.rideId)),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text('More Emergency Actions'.tr, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: AppColors.textDark)),
        const SizedBox(height: 12),
        _moreCard(Icons.notifications_active, 'Call Police'.tr, () => _dial(_policeNumber)),
        const SizedBox(height: 12),
        _moreCard(Icons.headset_mic, 'Call Safety Team'.tr, () => _dial(safetyNumberOr112(_safetyNumber))),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, elevation: 0, padding: const EdgeInsets.symmetric(vertical: 17), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
            child: Text('Done'.tr, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    );
  }

  /// Who the default call goes to, or the way to add an SOS contact.
  Widget _defaultContactLine() {
    final d = _default;
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: InkWell(
        key: const Key('sos-default-manage'),
        onTap: _openSosContacts,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text.rich(
            TextSpan(children: [
              TextSpan(
                text: '${d == null ? 'No SOS contact yet.'.tr : 'Calls {name} ({phone}), your first SOS contact.'.trf({'name': d.name, 'phone': d.phone})} ',
              ),
              TextSpan(
                text: d == null ? 'Add SOS Contact'.tr : 'Manage SOS contacts'.tr,
                style: TextStyle(color: Cap.accent, fontWeight: FontWeight.w700),
              ),
            ]),
            style: TextStyle(fontSize: 12, color: AppColors.textGrey),
          ),
        ),
      ),
    );
  }

  Widget _actionCard(IconData icon, String label, VoidCallback onTap, {bool active = false}) => GestureDetector(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: active ? Colors.red.withOpacity(0.1) : AppColors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? Colors.red : AppColors.divider),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 26, color: active ? Colors.red : AppColors.textDark),
            const SizedBox(height: 8),
            Text(label, textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppColors.textDark)),
          ]),
        ),
      );

  Widget _moreCard(IconData icon, String title, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(14)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [Icon(icon, size: 20, color: AppColors.textDark), const SizedBox(width: 10),
              Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: AppColors.textDark))]),
            const SizedBox(height: 8),
            Text('Call Police, Siren, Call Safety Team'.tr, style: TextStyle(fontSize: 13, color: AppColors.textGrey)),
          ]),
        ),
      );
}

class _SirenPage extends StatefulWidget {
  const _SirenPage();
  @override
  State<_SirenPage> createState() => _SirenPageState();
}

class _SirenPageState extends State<_SirenPage> {
  Timer? _t;
  bool _on = true;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(milliseconds: 600), (_) {
      setState(() => _on = !_on);
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.heavyImpact();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _on ? Colors.red : Colors.white,
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.volume_up, size: 96, color: _on ? Colors.white : Colors.red),
          const SizedBox(height: 16),
          Text('SIREN ON'.tr, style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: _on ? Colors.white : Colors.red)),
          const SizedBox(height: 40),
          ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.black, padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16)),
            child: Text('STOP'.tr, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
          ),
        ]),
      ),
    );
  }
}

/// The SharedPreferences key of the old phone-only default contact; removed
/// when the emergency screen opens (and on logout).
const legacySosDefaultKey = 'sos_default_contact';

/// The contact "Place call to default contact" rings.
class SosDefaultContact {
  final String name, phone;
  const SosDefaultContact(this.name, this.phone);
}

/// The default from GET /auth/driver/sos-contacts `contacts`: the driver's
/// own first contact (`editable`), else the first one listed (a Gora
/// control-room number) — null when there is none with a phone.
SosDefaultContact? defaultSosContact(Object? contacts) {
  if (contacts is! List) return null;
  final rows = [
    for (final c in contacts)
      if (c is Map && (c['phone'] ?? '').toString().trim().isNotEmpty) c,
  ];
  if (rows.isEmpty) return null;
  final c = rows.firstWhere((c) => c['editable'] == true, orElse: () => rows.first);
  final phone = (c['phone'] ?? '').toString().trim();
  final name = (c['name'] ?? '').toString().trim();
  return SosDefaultContact(name.isEmpty ? phone : name, phone);
}

/// The number "Call Safety Team" dials: the configured support number, or
/// 112 (India's emergency number) when none is set — never a placeholder.
String safetyNumberOr112(String? configured) {
  final c = (configured ?? '').trim();
  return c.replaceAll(RegExp(r'[^0-9+]'), '').length >= 3 ? c : '112';
}
