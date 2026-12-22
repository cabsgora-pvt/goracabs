import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../l10n/l10n.dart';
import '../providers/user_provider.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../utils/call_util.dart';
import '../utils/emergency_contacts_store.dart';
import '../utils/share_origin.dart';
import '../utils/siren.dart';
import '../widgets/ride_ui/chat_ui.dart' show ChatRecorder;
import 'active_ride_screen.dart' show trackingLinkFor;
import 'settings_screen.dart' show EmergencyContactsScreen;

/// How long the rider has to cancel an SOS opened by mistake before the
/// safety team is alerted.
const kSosCountdown = Duration(seconds: 5);

// SOS / Emergency Actions screen (Ola-style). Call Police, Siren, Record Audio,
// Call Safety Team + the same emergency contacts Settings manages, with an
// optional auto-call to the first one.
class EmergencyActionsScreen extends StatefulWidget {
  final String? rideId; // optional — which ride this SOS is for
  const EmergencyActionsScreen({super.key, this.rideId});

  /// SOS screens open right now. A ride screen that has to close (its ride
  /// ended or was cancelled) never takes an SOS screen with it, and waits for
  /// this to drop to 0 before it puts a dialog or the rating screen up.
  static final ValueNotifier<int> openCount = ValueNotifier<int>(0);
  static bool get isOpen => openCount.value > 0;

  /// The microphone behind "Record Audio". Tests replace it.
  static ChatRecorder Function() recorder = _SosRecorder.new;

  /// Where a new recording is saved (the app's documents, on the phone only).
  /// Tests replace it.
  static Future<String> Function() newRecordingPath = () async =>
      '${(await getApplicationDocumentsDirectory()).path}/sos_${DateTime.now().millisecondsSinceEpoch}.m4a';

  @override
  State<EmergencyActionsScreen> createState() => _EmergencyActionsScreenState();
}

/// The record plugin with its default settings (AAC in an .m4a).
class _SosRecorder implements ChatRecorder {
  final _r = AudioRecorder();
  @override
  Future<bool> hasPermission() => _r.hasPermission();
  @override
  Future<void> start(String path) => _r.start(const RecordConfig(), path: path);
  @override
  Future<String?> stop() => _r.stop();
  @override
  Future<void> cancel() => _r.cancel();
  @override
  Future<void> dispose() => _r.dispose();
}

class _EmergencyActionsScreenState extends State<EmergencyActionsScreen> {
  static const _policeNumber = '112'; // India single emergency number
  // The safety team is the admin's support number (App Config → support, or
  // the rider's zone). It used to be a made-up "18001234567"; with no number
  // configured the call goes to 112 rather than to nowhere.
  String? _safetyNumber;

  List<Map<String, String>> _contacts = [];
  bool _autoCall = false;
  final ChatRecorder _recorder = EmergencyActionsScreen.recorder();
  bool _recording = false;
  // A start or stop of the recorder is on its way. A second tap meanwhile
  // started the recorder twice, with a second 1 s ticker (the time counted
  // double).
  bool _recordBusy = false;
  Duration _recordElapsed = Duration.zero;
  Timer? _recordTimer;
  String? _lastRecordingPath;
  // What happened to the alert to the safety team: null while it is being
  // sent, then the line shown at the top of the screen.
  SosAlertStatus? _alert;
  // Seconds left before the alert goes out; null once it is sent / sending.
  int? _countdown = kSosCountdown.inSeconds;
  bool _cancelled = false;
  Timer? _countdownTimer;
  // Looked up while the countdown runs, so the alert carries it at once.
  late final Future<({double? lat, double? lng, String address})> _where;
  // The live ride to share: this screen's ride, or the rider's active one.
  String? _shareRideId;

  @override
  void initState() {
    super.initState();
    EmergencyActionsScreen.openCount.value++;
    _shareRideId = widget.rideId;
    _loadSafetyNumber();
    _where = _locate();
    _load();
    _startCountdown();
    if (_shareRideId == null) _findActiveRide();
  }

  @override
  void dispose() {
    EmergencyActionsScreen.openCount.value--;
    _countdownTimer?.cancel();
    _recordTimer?.cancel();
    // A start / stop still on its way disposes it when it is done
    // (_toggleRecording): disposed under it, the start could leave it running.
    if (!_recordBusy) _recorder.dispose();
    super.dispose();
  }

  void _startCountdown() {
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final left = (_countdown ?? 0) - 1;
      if (left <= 0) {
        t.cancel();
        _sendNow();
      } else {
        setState(() => _countdown = left);
      }
    });
  }

  /// The countdown ended or the rider tapped "Send now".
  void _sendNow() {
    _countdownTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _countdown = null;
      _cancelled = false;
      _alert = null;
    });
    _raiseAlert();
    // Auto-call waits for the countdown too, so a mistaken tap rings no one.
    if (_autoCall && _contacts.isNotEmpty) dialPhone(_contacts.first['phone'] ?? '');
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    setState(() {
      _countdown = null;
      _cancelled = true;
    });
  }

  Future<void> _findActiveRide() async {
    try {
      final res = await ApiService.getActiveRide();
      final ride = res['ride'];
      // A trip booked for later (upcoming) is not the ride the rider is in.
      if (ride is Map && ride['upcoming'] != true && mounted) {
        final id = (ride['_id'] ?? ride['id'] ?? '').toString();
        if (id.isNotEmpty) setState(() => _shareRideId = id);
      }
    } catch (_) {}
  }

  Future<({double? lat, double? lng, String address})> _locate() async {
    try {
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 8));
      final address = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
      return (lat: pos.latitude, lng: pos.longitude, address: address);
    } catch (_) {
      return (lat: null, lng: null, address: '');
    }
  }

  // Notify admin + safety team (with ride + location) once the countdown ends.
  Future<void> _raiseAlert() async {
    final user = context.read<UserProvider>();
    final w = await _where;
    Map<String, dynamic> res;
    try {
      res = await ApiService.sendSosAlert({
        'rideId': widget.rideId,
        'triggeredBy': 'user',
        'name': user.name,
        'phone': user.phone,
        if (w.lat != null) 'lat': w.lat,
        if (w.lng != null) 'lng': w.lng,
        'address': w.address,
      });
    } catch (_) {
      res = const {'error': 'no connection'};
    }
    if (mounted) setState(() => _alert = sosAlertStatusOf(res));
  }

  // Loads the same contacts list Settings manages: the cached copy at once
  // (it works offline), then the server's.
  Future<void> _load() async {
    final contacts = await EmergencyContactsStore.load();
    bool autoCall = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      autoCall = prefs.getBool('sos_auto_call') ?? false;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _contacts = contacts;
      _autoCall = autoCall;
    });
    final synced = await EmergencyContactsStore.sync();
    if (mounted) setState(() => _contacts = synced);
  }

  Future<void> _manageContacts() async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const EmergencyContactsScreen()));
    final c = await EmergencyContactsStore.load(); // pick up any add/remove made there
    if (mounted) setState(() => _contacts = c);
  }

  Future<void> _toggleAutoCall(bool v) async {
    if (v && _contacts.isEmpty) {
      await _manageContacts();
      if (_contacts.isEmpty) return; // still none — nothing to auto-call
    }
    setState(() => _autoCall = v);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('sos_auto_call', v);
  }

  void _callPolice() => dialPhone(_policeNumber);
  void _callSafety() => dialPhone(safetyNumberOr112(_safetyNumber));

  Future<void> _loadSafetyNumber() async {
    try {
      final cfg = await ApiService.getAppConfig();
      final p = ((cfg['support'] as Map?)?['phone'] ?? '').toString().trim();
      if (p.isNotEmpty && mounted) setState(() => _safetyNumber = p);
      final pos = await Geolocator.getLastKnownPosition();
      if (pos == null) return;
      final r = await ApiService.get('/zones/support?lat=${pos.latitude}&lng=${pos.longitude}');
      final z = (r['supportPhone'] ?? '').toString().trim();
      if (z.isNotEmpty && mounted) setState(() => _safetyNumber = z);
    } catch (_) {/* 112 stays */}
  }

  void _siren() => Navigator.push(context, MaterialPageRoute(builder: (_) => const SirenScreen()));

  /// "Share live trip with contacts": the public tracking page (share-token
  /// link) by SMS to the saved contacts, WhatsApp, or the system share sheet.
  /// Without the token there is no link to send (never one by ride id).
  Future<void> _shareTrip() async {
    final id = _shareRideId;
    if (id == null) return;
    final link = await trackingLinkFor(id);
    if (!mounted) return;
    if (link == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Link not ready, try again'.tr)));
      return;
    }
    final text = sosShareMessage(link);
    final phones = _contacts.map((c) => c['phone'] ?? '').where((p) => p.isNotEmpty).toList();
    final how = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text('Share live trip'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          ListTile(
            leading: Icon(Icons.sms_outlined, color: Theme.of(ctx).colorScheme.primary),
            title: Text(phones.isEmpty ? 'Text message'.tr : 'Text my emergency contacts ({n})'.trf({'n': phones.length})),
            onTap: () => Navigator.pop(ctx, 'sms'),
          ),
          ListTile(
            leading: const Icon(Icons.chat_outlined, color: Color(0xFF25D366)),
            title: const Text('WhatsApp'),
            onTap: () => Navigator.pop(ctx, 'wa'),
          ),
          ListTile(
            leading: Icon(Icons.share_outlined, color: Theme.of(ctx).colorScheme.primary),
            title: Text('More options'.tr),
            onTap: () => Navigator.pop(ctx, 'share'),
          ),
        ]),
      ),
    );
    if (how == null || !mounted) return;
    var opened = false;
    try {
      if (how == 'sms') {
        opened = await launchUrl(sosSmsUri(phones, text));
      } else if (how == 'wa') {
        opened = await launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'),
            mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      opened = false;
    }
    if (how == 'share' || !opened) {
      if (!mounted) return;
      await Share.share(text, subject: 'My live Gora trip'.tr, sharePositionOrigin: shareOriginOf(context));
    }
  }

  // Starts/stops a local audio recording — evidence the rider can keep or
  // share afterwards. Saved on the phone only; there is no upload yet.
  // One start / stop at a time: a tap while one is on its way does nothing.
  Future<void> _toggleRecording() async {
    if (_recordBusy) return;
    _recordBusy = true;
    try {
      await (_recording ? _stopRecording() : _startRecording());
    } finally {
      _recordBusy = false;
      // The screen closed meanwhile (dispose left the recorder to this).
      if (!mounted) unawaited(_recorder.dispose().catchError((_) {}));
    }
  }

  Future<void> _stopRecording() async {
    final path = await _recorder.stop();
    _recordTimer?.cancel();
    _lastRecordingPath = path;
    if (mounted) {
      setState(() => _recording = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(path != null
            ? 'Recording saved ({t}) on your phone.'.trf({'t': _fmtDuration(_recordElapsed)})
            : 'Recording could not be saved.'.tr),
        duration: const Duration(seconds: 4),
      ));
    }
  }

  Future<void> _startRecording() async {
    if (!await _recorder.hasPermission()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Microphone permission is needed to record audio.'.tr)),
        );
      }
      return;
    }
    if (!mounted) return;
    final path = await EmergencyActionsScreen.newRecordingPath();
    if (!mounted) return;
    await _recorder.start(path);
    if (!mounted) {
      // The rider left SOS while the recorder was starting: nothing on screen
      // could ever stop it (setState here used to throw, too).
      try {
        await _recorder.stop();
      } catch (_) {}
      return;
    }
    _recordTimer?.cancel();
    setState(() { _recording = true; _recordElapsed = Duration.zero; });
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recordElapsed += const Duration(seconds: 1));
    });
  }

  String _fmtDuration(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  // A text action with a full 48 dp tap target (it used to be a bare 12 pt
  // line about 16 dp tall).
  Widget _linkButton(String label, VoidCallback onTap, {Key? key, IconData? icon}) => Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: key,
          onPressed: onTap,
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            foregroundColor: Theme.of(context).colorScheme.primary,
          ),
          icon: Icon(icon ?? Icons.chevron_right_rounded, size: 18),
          label: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = theme.cardColor;
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: card, elevation: 0.5,
        foregroundColor: theme.colorScheme.onSurface,
        title: Text('Emergency Actions'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Emergency'.tr, style: TextStyle(color: muted, fontSize: 14)),
        const SizedBox(height: 12),
        _alertBanner(),
        const SizedBox(height: 12),
        // 112 first, always: an SOS recorded by Gora is not help arriving.
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            key: const ValueKey('sos-call-112'),
            onPressed: _callPolice,
            icon: const Icon(Icons.call_rounded, size: 24),
            label: Text('Call 112 now'.tr, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD32F2F),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(56),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
        ),
        if (_shareRideId != null) ...[
          const SizedBox(height: 12),
          Material(
            color: card,
            borderRadius: BorderRadius.circular(12),
            child: ListTile(
              key: const ValueKey('sos-share-trip'),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              leading: Icon(Icons.share_location_rounded, color: theme.colorScheme.primary),
              title: Text('Share live trip with contacts'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('SMS or WhatsApp a link that tracks this ride live'.tr),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _shareTrip,
            ),
          ),
        ],
        const SizedBox(height: 12),
        // Emergency contacts — same list Settings manages.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Expanded(child: Text('Auto-call my first contact'.tr, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
            Switch(value: _autoCall, onChanged: _toggleAutoCall, activeColor: theme.colorScheme.primary),
          ]),
        ),
        const SizedBox(height: 8),
        ..._contacts.map((c) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  Expanded(child: Text(
                      (c['relation'] ?? '').isNotEmpty ? '${c['name']} (${c['relation']})' : '${c['name']}',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14))),
                  IconButton(tooltip: 'Call {name}'.trf({'name': c['name']}), icon: const Icon(Icons.call, color: Colors.green),
                      onPressed: () => dialPhone(c['phone'] ?? '')),
                ]),
              ),
            )),
        _linkButton(_contacts.isEmpty ? 'Add an emergency contact'.tr : 'Manage emergency contacts'.tr, _manageContacts,
            key: const ValueKey('sos-manage-contacts'), icon: Icons.person_add_alt_1_outlined),
        const SizedBox(height: 8),
        // Action grid
        GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.5,
          children: [
            _actionCard(Icons.notifications_active, 'Call Police'.tr, _callPolice),
            _actionCard(Icons.volume_up, 'Siren'.tr, _siren),
            _actionCard(Icons.headset_mic, 'Call Safety Team'.tr, _callSafety),
            _actionCard(_recording ? Icons.stop_circle : Icons.mic, _recording ? 'Stop ({t})'.trf({'t': _fmtDuration(_recordElapsed)}) : 'Record Audio'.tr, _toggleRecording, active: _recording),
          ],
        ),
        const SizedBox(height: 20),
        Text('More Emergency Actions'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        const SizedBox(height: 12),
        _moreCard(Icons.notifications_active, 'Call Police'.tr, _callPolice),
        const SizedBox(height: 12),
        _moreCard(Icons.volume_up, 'Siren'.tr, _siren),
        const SizedBox(height: 12),
        _moreCard(Icons.headset_mic, 'Call Safety Team'.tr, _callSafety),
        const SizedBox(height: 12),
        _moreCard(Icons.mic, 'Record Audio'.tr, _toggleRecording),
        if (_lastRecordingPath != null) ...[
          const SizedBox(height: 4),
          _linkButton('Share last recording'.tr,
              () => Share.shareXFiles([XFile(_lastRecordingPath!)],
                  text: 'SOS audio recording'.tr, sharePositionOrigin: shareOriginOf(context)),
              icon: Icons.ios_share_rounded),
        ],
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue, padding: const EdgeInsets.symmetric(vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
            child: Text('Done'.tr, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    );
  }

  /// The countdown (with Cancel / Send now), then whether the safety team has
  /// the alert. A repeat SOS within a minute is the same alert (deduped) — it
  /// was sent; 429 means one already went.
  Widget _alertBanner() {
    final left = _countdown;
    if (left != null) {
      return Container(
        key: const ValueKey('sos-countdown'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.red.withValues(alpha: 0.45)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Sending your SOS alert in {s} s…'.trf({'s': left}),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.red)),
          const SizedBox(height: 4),
          Text('Opened SOS by mistake? Cancel now.'.tr, style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: OutlinedButton(
              key: const ValueKey('sos-cancel'),
              onPressed: _cancelCountdown,
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              child: Text('Cancel'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
            )),
            const SizedBox(width: 10),
            Expanded(child: ElevatedButton(
              key: const ValueKey('sos-send-now'),
              onPressed: _sendNow,
              style: ElevatedButton.styleFrom(backgroundColor: Colors.red, minimumSize: const Size(0, 48)),
              child: Text('Send now'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
            )),
          ]),
        ]),
      );
    }
    if (_cancelled) {
      final grey = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7);
      return Container(
        key: const ValueKey('sos-alert-status'),
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        decoration: BoxDecoration(
          color: grey.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: grey.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(Icons.cancel_outlined, color: grey, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text('SOS alert cancelled — nothing was sent.'.tr,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: grey))),
          TextButton(
            key: const ValueKey('sos-send-anyway'),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: _sendNow,
            child: Text('Send alert'.tr),
          ),
        ]),
      );
    }
    final a = _alert;
    final sent = a?.sent;
    // Green only when Gora's safety team really has it (escalated); an alert
    // only recorded is amber, with "call 112" in its words.
    final color = sent == false
        ? Colors.red
        : sent == true
            ? (a!.escalated ? Colors.green[700]! : const Color(0xFFB45309))
            : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.7);
    // The status keeps its English message; it is translated for display.
    final text = a == null ? 'Sending your SOS alert…'.tr : a.message.tr;
    return Container(
      key: const ValueKey('sos-alert-status'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(
            sent == false
                ? Icons.error_outline
                : sent == true
                    ? (a!.escalated ? Icons.check_circle : Icons.info_outline_rounded)
                    : Icons.sos,
            color: color,
            size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color))),
        if (sent == false)
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () { setState(() => _alert = null); _raiseAlert(); },
            child: Text('Retry'.tr),
          ),
      ]),
    );
  }

  Widget _actionCard(IconData icon, String label, VoidCallback onTap, {bool active = false}) {
    final theme = Theme.of(context);
    final ink = theme.colorScheme.onSurface;
    return Material(
      color: active ? Colors.red.withValues(alpha: 0.1) : theme.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: active ? Colors.red : theme.dividerColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 26, color: active ? Colors.red : ink),
          const SizedBox(height: 8),
          Text(label, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        ]),
      ),
    );
  }

  Widget _moreCard(IconData icon, String title, VoidCallback onTap) {
    final theme = Theme.of(context);
    return Material(
      color: theme.cardColor,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [Icon(icon, size: 20, color: theme.colorScheme.onSurface), const SizedBox(width: 10),
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)))]),
            const SizedBox(height: 8),
            Text('Call Police, Record Audio, Siren, Call Safety Team'.tr,
                style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
          ]),
        ),
      ),
    );
  }
}

/// The text sent to contacts with the live-tracking link.
String sosShareMessage(String link) =>
    'I need help. Follow my Gora ride live here: {link}'.trf({'link': link});

/// An `sms:` link to [phones] (comma-separated; none opens the composer
/// without a recipient) with [body]. The body is percent-encoded by hand:
/// Uri.queryParameters writes spaces as "+", which SMS apps show literally.
Uri sosSmsUri(List<String> phones, String body) {
  final to = phones.map((p) => p.replaceAll(RegExp(r'[^0-9+]'), '')).where((p) => p.isNotEmpty).join(',');
  return Uri.parse('sms:$to?body=${Uri.encodeComponent(body)}');
}

/// Full-screen siren: a loud looping siren sound (SirenKit, at full volume),
/// a flashing screen and strong haptics, until STOP or the rider leaves.
class SirenScreen extends StatefulWidget {
  const SirenScreen({super.key});
  @override
  State<SirenScreen> createState() => _SirenScreenState();
}

class _SirenScreenState extends State<SirenScreen> {
  Timer? _t;
  bool _on = true;
  SirenSound? _sound;
  // The sound could not be played (no audio output): the screen still flashes.
  bool _soundFailed = false;
  bool _stopped = false;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(milliseconds: 600), (_) {
      if (!mounted) return;
      setState(() => _on = !_on);
      HapticFeedback.heavyImpact();
    });
    _startSound();
  }

  Future<void> _startSound() async {
    try {
      final sound = _sound = SirenKit.create();
      await sound.start();
      // STOP pressed (or the screen left) while it was starting.
      if (_stopped) await sound.stop();
    } catch (_) {
      if (mounted) setState(() => _soundFailed = true);
    }
  }

  /// Silences the siren; safe to call twice.
  Future<void> _silence() async {
    if (_stopped) return;
    _stopped = true;
    _t?.cancel();
    try {
      await _sound?.stop();
    } catch (_) {}
  }

  Future<void> _stop() async {
    await _silence();
    if (mounted) Navigator.pop(context);
  }

  @override
  void dispose() {
    // Leaving any way (back, a route change) silences it.
    final sound = _sound;
    _silence().whenComplete(() async {
      try {
        await sound?.dispose();
      } catch (_) {}
    });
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
          if (_soundFailed) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text('The siren sound could not play. Call 112 if you need help.'.tr,
                  key: const ValueKey('siren-sound-failed'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: _on ? Colors.white : Colors.red)),
            ),
          ],
          const SizedBox(height: 40),
          ElevatedButton(
            key: const ValueKey('siren-stop'),
            onPressed: _stop,
            style: ElevatedButton.styleFrom(backgroundColor: Colors.black, padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16)),
            child: Text('STOP'.tr, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
          ),
        ]),
      ),
    );
  }
}

/// What the SOS alert call came back with, in the rider's words.
class SosAlertStatus {
  /// True: Gora has the alert. False: it did not go (retry).
  final bool sent;

  /// True only when the server handed it to a person (an SMS, an email or a
  /// call to Gora's safety team): `escalated: true`. An alert only recorded
  /// says so, and says to call 112.
  final bool escalated;
  final String message;
  const SosAlertStatus(this.sent, this.message, {this.escalated = false});
}

/// POST /support/sos-alert → {success, id, deduped?, escalated?} or 429
/// RATE_LIMITED.
///
/// "Gora safety team has been alerted" only when the server says it reached
/// someone (`escalated: true`). Otherwise — an alert only stored, or an older
/// server that does not say — the rider is told it was recorded and to call
/// 112: recording it is not help on the way. A 429 means one was just sent.
SosAlertStatus sosAlertStatusOf(Map<String, dynamic> res) {
  if (res['success'] == true) {
    if (res['escalated'] == true) {
      return const SosAlertStatus(true, 'Gora safety team has been alerted', escalated: true);
    }
    return const SosAlertStatus(true, 'Your SOS has been recorded. Call 112 now for immediate help.');
  }
  if (res['code'] == 'RATE_LIMITED' || res['httpStatus'] == 429) {
    return const SosAlertStatus(true, 'Your SOS was already sent. Call 112 now for immediate help.');
  }
  return const SosAlertStatus(false, 'Could not send your SOS. Call 112 now.');
}

/// The number "Call safety team" dials: the configured support number, or
/// 112 (India's emergency number) when none is set — never a placeholder.
String safetyNumberOr112(String? configured) {
  final c = (configured ?? '').trim();
  return c.replaceAll(RegExp(r'[^0-9+]'), '').length >= 3 ? c : '112';
}
