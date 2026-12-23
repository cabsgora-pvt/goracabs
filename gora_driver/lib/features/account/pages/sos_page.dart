import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' show Position;
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../utils/phone_input.dart';
import '../../../l10n/l10n.dart';
import '../../../utils/call_util.dart';

/// What an SOS alert reply means (C4). The server says `escalated: true` only
/// when a real channel took it (an SMS, an email, a call to the ops team);
/// just recording it — or an older server that does not say — is not that.
enum SosOutcome { escalated, recorded, failed }

SosOutcome sosOutcomeOf(Map<String, dynamic> res) {
  if (res['error'] != null || res['success'] != true) return SosOutcome.failed;
  return res['escalated'] == true ? SosOutcome.escalated : SosOutcome.recorded;
}

String sosOutcomeText(SosOutcome o) => switch (o) {
      SosOutcome.escalated => 'Gora safety team has been alerted'.tr,
      SosOutcome.recorded => 'Your SOS has been recorded. Call 112 now for immediate help.'.tr,
      SosOutcome.failed => 'Could not send the alert — call 112 directly'.tr,
    };

/// Before an SOS: what it does — no promise of a call back.
const sosConfirmText = 'Your live location will be sent to Gora with this alert. For immediate help, call 112.';

/// The longest an SOS waits for the phone's position before it is sent
/// without one (an3-1223 item 4).
const sosLocationWait = Duration(seconds: 12);

/// The phone's position for an SOS: null when there is none within
/// [sosLocationWait], or the lookup failed. Never throws.
Future<Position?> sosPosition({Duration wait = sosLocationWait}) async {
  try {
    return await LocationService.getCurrentLocation().timeout(wait, onTimeout: () => null);
  } catch (_) {
    return null;
  }
}

// Emergency contacts.
//
// This screen used to render mockSOSContacts — invented names and numbers on a
// safety screen — and its "SEND SOS ALERT" button only showed a snackbar. Both
// are now real: contacts come from /auth/driver/sos-contacts (admin-provided
// control-room numbers plus the driver's own), and the alert posts to
// /support/sos-alert with the driver's live position, the same endpoint the
// in-ride emergency screen uses.
class SosPage extends StatefulWidget {
  static const route = '/sos';
  const SosPage({super.key});
  @override
  State<SosPage> createState() => _SosPageState();
}

class _Contact {
  final String id, name, phone, relation;
  final bool editable;
  const _Contact({
    required this.id,
    required this.name,
    required this.phone,
    required this.relation,
    required this.editable,
  });
}

class _SosPageState extends State<SosPage> {
  List<_Contact> _contacts = [];
  bool _loading = true;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final res = await DriverApiService.getSosContacts();
      final raw = (res['contacts'] as List?) ?? const [];
      if (!mounted) return;
      setState(() {
        _contacts = raw.map((e) {
          final m = Map<String, dynamic>.from(e as Map);
          return _Contact(
            id: (m['id'] ?? '').toString(),
            name: (m['name'] ?? '').toString(),
            phone: (m['phone'] ?? '').toString(),
            relation: (m['relation'] ?? '').toString(),
            editable: m['editable'] == true,
          );
        }).toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      // Never invent contacts here — an empty list with an error is safer than
      // showing numbers that will not be called.
      setState(() { _loading = false; _error = 'Could not load your emergency contacts'.tr; });
    }
  }

  Future<void> _addContact() async {
    final name = TextEditingController(), phone = TextEditingController(), rel = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
      title: Text('Add SOS Contact'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: InputDecoration(labelText: 'Name'.tr)),
        const SizedBox(height: 8),
        // A pasted "+91 98765 43210" keeps the number, not the country code.
        TextField(controller: phone, decoration: InputDecoration(labelText: 'Phone number'.tr), keyboardType: TextInputType.phone,
            inputFormatters: const [IndianPhoneInputFormatter()]),
        const SizedBox(height: 8),
        TextField(controller: rel, decoration: InputDecoration(labelText: 'Relation'.tr)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Cancel'.tr)),
        ElevatedButton(onPressed: () => Navigator.pop(dctx, true), child: Text('Add'.tr)),
      ],
    ));
    if (ok != true) return;
    if (name.text.trim().isEmpty || phone.text.trim().isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Name and phone are required'.tr)));
      }
      return;
    }
    final res = await DriverApiService.addSosContact({
      'name': name.text.trim(), 'phone': phone.text.trim(), 'relation': rel.text.trim(),
    });
    if (!mounted) return;
    if (res['error'] != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res['error'].toString()), backgroundColor: AppColors.red));
      return;
    }
    _load();
  }

  Future<void> _delete(_Contact c) async {
    final res = await DriverApiService.deleteSosContact(c.id);
    if (!mounted) return;
    if (res['error'] != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res['error'].toString()), backgroundColor: AppColors.red));
      return;
    }
    setState(() => _contacts = _contacts.where((x) => x.id != c.id).toList());
  }

  Future<void> _sendAlert() async {
    if (_sending) return;
    final confirmed = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
      title: Text('Send SOS alert?'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
      content: Text(sosConfirmText.tr),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Cancel'.tr)),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.red, foregroundColor: Colors.white),
          onPressed: () => Navigator.pop(dctx, true),
          child: Text('Send SOS'.tr),
        ),
      ],
    ));
    if (confirmed != true) return;

    setState(() => _sending = true);
    // an3-1223 item 4: a slow location fix or a dropped / timed-out request
    // used to leave the button on "SENDING…" for good, with no 112 offered.
    // Any throw now counts as not sent (as on EmergencyActionsPage), and the
    // position is waited for at most [sosLocationWait].
    final pos = await sosPosition();
    var outcome = SosOutcome.failed;
    try {
      final res = await DriverApiService.sendSosAlert({
        'triggeredBy': 'driver',
        'lat': pos?.latitude,
        'lng': pos?.longitude,
      });
      outcome = sosOutcomeOf(res);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _sending = false);
    // C4: "alerted" only when the server handed it to a person; else it is
    // only recorded, and 112 is the way to get help now.
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('sos_result'),
      content: Text(sosOutcomeText(outcome)),
      backgroundColor: outcome == SosOutcome.escalated ? AppColors.green : AppColors.red,
      duration: const Duration(seconds: 8),
      action: outcome == SosOutcome.escalated
          ? null
          : SnackBarAction(label: 'Call 112'.tr, textColor: Colors.white, onPressed: () => dialPhone('112', context: context)),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('SOS contacts'.tr, actions: [
        IconButton(icon: const Icon(Icons.add_rounded), tooltip: 'Add contact'.tr, onPressed: _addContact),
      ]),
      backgroundColor: AppColors.cardBg,
      body: Column(children: [
        Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.red.withOpacity(0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.red.withOpacity(0.3)),
          ),
          child: Row(children: [
            const Icon(Icons.sos, color: AppColors.red, size: 28),
            const SizedBox(width: 12),
            Expanded(child: Text('In an emergency, call 112 first. Press SOS to send Gora your live location.'.tr,
                style: TextStyle(fontSize: 13, color: AppColors.textDark))),
          ]),
        ),
        Expanded(child: _body()),
        // 112 always in reach (C4), above the alert.
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: OutlinedButton.icon(
            key: const ValueKey('sos_call_112'),
            icon: const Icon(Icons.local_police_rounded, size: 22),
            label: Text('Call 112 now'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.red,
              side: const BorderSide(color: AppColors.red, width: 2),
              minimumSize: const Size(double.infinity, 54),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: () => dialPhone('112', context: context),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(20),
          child: ElevatedButton.icon(
            icon: _sending
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.sos, size: 22),
            label: Text(_sending ? 'SENDING…'.tr : 'SEND SOS ALERT'.tr,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.red, foregroundColor: Colors.white,
              minimumSize: const Size(double.infinity, 54),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _sending ? null : _sendAlert,
          ),
        ),
      ]),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error!, style: TextStyle(color: AppColors.textGrey)),
        const SizedBox(height: 10),
        OutlinedButton(onPressed: _load, child: Text('Retry'.tr)),
      ]));
    }
    if (_contacts.isEmpty) {
      return Center(child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text('No emergency contacts yet. Tap + to add someone who should be called if you need help.'.tr,
            textAlign: TextAlign.center, style: TextStyle(color: AppColors.textGrey)),
      ));
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: _contacts.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final c = _contacts[i];
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 6)],
          ),
          child: Row(children: [
            CircleAvatar(
              backgroundColor: AppColors.red.withOpacity(0.12), radius: 22,
              child: Text(c.name.isNotEmpty ? c.name[0].toUpperCase() : '?',
                  style: const TextStyle(color: AppColors.red, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.name, style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.textDark)),
              Text([c.phone, if (c.relation.isNotEmpty) c.relation].join('  •  '),
                  style: TextStyle(fontSize: 12, color: AppColors.textGrey)),
            ])),
            if (c.editable)
              IconButton(icon: const Icon(Icons.delete_outline, color: AppColors.red), onPressed: () => _delete(c))
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text('Gora', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textGrey)),
              ),
          ]),
        );
      },
    );
  }
}
