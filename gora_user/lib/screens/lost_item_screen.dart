import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'support_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// "Lost an item?" on a completed ride (Trip details).
//
// The rider says what they left in the vehicle (required, at most 300
// characters) and may add one photo; Gora opens a support ticket and asks the
// ride's captain to check (POST /api/rides/:id/lost-item). The captain answers
// in their app — "I found it" / "Not in my vehicle" — and the rider sees the
// answer here and in the ticket. Offered for taxi, rental and outstation rides
// up to 7 days after they ended; the server has the final word. No phone
// number is shared: the rider and captain talk through the ticket and support.
// ─────────────────────────────────────────────────────────────────────────────

/// How long after a ride the report is offered (the server checks too).
const kLostItemWindow = Duration(days: 7);

/// Services the rider travelled in the captain's vehicle.
const kLostItemServices = {'taxi', 'rental', 'outstation'};

/// The most characters the description may have (the server refuses more).
const kLostItemMaxChars = 300;

/// When a history row's ride ended; null when unknown.
DateTime? lostItemRideEnd(Map<String, dynamic> ride) =>
    DateTime.tryParse('${ride['completedAt'] ?? ''}')?.toLocal();

/// Whether a completed ride of a service the rider travelled in (the card
/// asks the server about these).
bool lostItemService(Map<String, dynamic> ride) {
  final st = '${ride['rawStatus'] ?? ride['status'] ?? ''}'.toLowerCase();
  return st == 'completed' &&
      kLostItemServices.contains('${ride['service'] ?? 'taxi'}') &&
      '${ride['id'] ?? ''}'.isNotEmpty;
}

/// The app's own guess at whether a report can be made (used only when the
/// server could not be asked): a completed ride of those services that ended
/// within [kLostItemWindow].
bool lostItemOffered(Map<String, dynamic> ride, {DateTime? now}) {
  if (!lostItemService(ride)) return false;
  final end = lostItemRideEnd(ride);
  return end != null && (now ?? DateTime.now()).difference(end) <= kLostItemWindow;
}

/// The rider's words for a report's status.
String lostItemStatusText(String status) => switch (status) {
      'found' => 'Your captain found it. Our support team will help you get it back.'.tr,
      'not_found' => 'Your captain did not find it in the vehicle. Our support team will follow up.'.tr,
      _ => "We've asked your captain to check the vehicle. You'll get a notification when they answer.".tr,
    };

/// On Trip details: "Lost an item?", or the report already made with the
/// captain's answer. Shows nothing for rides it does not apply to.
class LostItemCard extends StatefulWidget {
  final Map<String, dynamic> ride;
  const LostItemCard({super.key, required this.ride});

  @override
  State<LostItemCard> createState() => _LostItemCardState();
}

class _LostItemCardState extends State<LostItemCard> {
  Map<String, dynamic>? _info;
  bool _failed = false;

  String get _rideId => '${widget.ride['id'] ?? ''}';

  @override
  void initState() {
    super.initState();
    if (lostItemService(widget.ride)) _load();
  }

  Future<void> _load() async {
    final res = await ApiService.orOffline(() => ApiService.getLostItem(_rideId));
    if (!mounted) return;
    setState(() {
      if (res['error'] == null && res.containsKey('canReport')) {
        _info = res;
        _failed = false;
      } else {
        _failed = true;
      }
    });
  }

  Future<void> _report() async {
    final max = (_info?['maxDescription'] as num?)?.toInt() ?? kLostItemMaxChars;
    final done = await Navigator.push<Map<String, dynamic>>(
        context, MaterialPageRoute(builder: (_) => LostItemReportScreen(rideId: _rideId, maxChars: max)));
    if (!mounted || done == null) return;
    setState(() => _info = {...?_info, 'canReport': false, 'lostItem': done});
    _load();
  }

  @override
  Widget build(BuildContext context) {
    if (!lostItemService(widget.ride)) return const SizedBox.shrink();
    final info = _info;
    final item = info?['lostItem'] is Map ? Map<String, dynamic>.from(info!['lostItem'] as Map) : null;
    final canReport = info != null ? info['canReport'] == true : (_failed && lostItemOffered(widget.ride));
    if (item == null && !canReport) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('lost-item-card'),
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: RideUi.divider(context)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (item != null) _reportView(context, item),
        if (item != null && canReport) const SizedBox(height: 12),
        if (canReport) _offer(context, again: item != null),
      ]),
    );
  }

  Widget _offer(BuildContext context, {required bool again}) => Row(children: [
        Icon(Icons.luggage_outlined, color: RideUi.accent(context), size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(again ? 'Lost something else?'.tr : 'Lost an item?'.tr,
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
            const SizedBox(height: 2),
            Text("Tell us what you left behind and we'll ask your captain.".tr,
                style: TextStyle(fontSize: 12.5, color: RideUi.muted(context))),
          ]),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          key: const ValueKey('lost-item-report'),
          onPressed: _report,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 40),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            foregroundColor: RideUi.ink(context),
          ),
          child: Text('Report'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ]);

  Widget _reportView(BuildContext context, Map<String, dynamic> item) {
    final status = '${item['status'] ?? 'reported'}';
    final open = item['open'] != false;
    final note = '${item['note'] ?? ''}'.trim();
    final ticketId = '${item['ticketId'] ?? ''}';
    final tone = switch (status) {
      'found' => const Color(0xFF15803D),
      'not_found' => Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C),
      _ => RideUi.accent(context),
    };
    return Column(key: const ValueKey('lost-item-status'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(Icons.luggage_outlined, color: tone, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Text('Lost item report'.tr,
              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
        ),
        if (!open)
          Text('Closed'.tr, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: RideUi.muted(context))),
      ]),
      const SizedBox(height: 8),
      Text('"${item['description'] ?? ''}"',
          maxLines: 3, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, fontStyle: FontStyle.italic, color: RideUi.ink(context))),
      const SizedBox(height: 8),
      Text(lostItemStatusText(status),
          key: ValueKey('lost-item-status-$status'),
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tone)),
      if (note.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text("Captain's note: {note}".trf({'note': note}),
            style: TextStyle(fontSize: 12.5, color: RideUi.muted(context))),
      ],
      if (ticketId.isNotEmpty) ...[
        const SizedBox(height: 6),
        TextButton.icon(
          key: const ValueKey('lost-item-ticket'),
          style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 40)),
          onPressed: () async {
            await Navigator.push(context, MaterialPageRoute(builder: (_) => TicketDetailScreen(ticketId: ticketId)));
            if (mounted) _load();
          },
          icon: const Icon(Icons.confirmation_number_outlined, size: 18),
          label: Text('View ticket'.tr),
        ),
      ],
    ]);
  }
}

/// The report form: what was lost, an optional photo, Send.
class LostItemReportScreen extends StatefulWidget {
  final String rideId;
  final int maxChars;
  const LostItemReportScreen({super.key, required this.rideId, this.maxChars = kLostItemMaxChars});

  @override
  State<LostItemReportScreen> createState() => _LostItemReportScreenState();
}

class _LostItemReportScreenState extends State<LostItemReportScreen> {
  final _text = TextEditingController();
  TicketShot? _photo;
  bool _sending = false;
  bool _picking = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  // One notice at a time: a new one replaces the last instead of queueing.
  void _snack(String text, {SnackBarAction? action}) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text), action: action, persist: action == null ? null : false));

  Future<void> _pick() async {
    if (_picking || _photo != null) return;
    _picking = true;
    List<XFile> picked;
    try {
      picked = await TicketScreenshots.pick(1);
    } catch (_) {
      picked = const [];
      if (mounted) _snack('Could not open your gallery'.tr);
    } finally {
      _picking = false;
    }
    if (!mounted || picked.isEmpty) return;
    final x = picked.first;
    Uint8List bytes;
    try {
      bytes = await x.readAsBytes();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final shot = TicketShot(bytes, x.name.isNotEmpty ? x.name : 'photo.jpg');
    setState(() => _photo = shot);
    _upload(shot);
  }

  Future<void> _upload(TicketShot s) async {
    setState(() {
      s.uploading = true;
      s.error = null;
    });
    final res = await ApiService.orOffline(() => ApiService.uploadSupportScreenshot(s.bytes, filename: s.name));
    if (!mounted || _photo != s) return;
    setState(() {
      s.uploading = false;
      final url = res['url'];
      if (url is String && url.isNotEmpty) {
        s.url = url;
      } else if (res['offline'] == true) {
        s.error = 'Could not reach Gora. Check your connection.'.tr;
      } else {
        final why = '${res['error'] ?? ''}'.trim();
        s.error = why.isNotEmpty ? why : 'Could not upload the photo'.tr;
      }
    });
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty) {
      _snack('Please say what you lost'.tr);
      return;
    }
    final p = _photo;
    if (p != null && p.uploading) {
      _snack('Please wait for the photo to upload'.tr);
      return;
    }
    if (p != null && p.url == null) {
      _snack('The photo did not upload. Retry it or remove it.'.tr);
      return;
    }
    if (_sending) return;
    setState(() => _sending = true);
    final res = await ApiService.orOffline(() => ApiService.reportLostItem(widget.rideId, text, photo: p?.url));
    if (!mounted) return;
    setState(() => _sending = false);
    final item = res['lostItem'];
    if (res['success'] == true && item is Map) {
      final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
      Navigator.pop(context, Map<String, dynamic>.from(item));
      messenger.showSnackBar(SnackBar(
        key: const ValueKey('lost-item-sent'),
        content: Text(res['created'] == false
            ? 'You already reported an item for this ride. Your captain has been asked.'.tr
            : "Report sent. We've asked your captain to check.".tr),
      ));
    } else {
      _snack(
        res['offline'] == true ? ApiService.offlineMessage.tr : '${res['error'] ?? 'Could not send the report. Please try again.'.tr}',
        action: SnackBarAction(label: 'Retry'.tr, onPressed: _send),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _photo;
    return Scaffold(
      appBar: AppBar(title: Text('Report a lost item'.tr), elevation: 0),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Text('What did you leave in the vehicle?'.tr,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('lost-item-text'),
            controller: _text,
            minLines: 3,
            maxLines: 6,
            maxLength: widget.maxChars,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              hintText: 'e.g. Black backpack on the back seat'.tr,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 6),
          if (p == null)
            OutlinedButton.icon(
              key: const ValueKey('lost-item-photo'),
              onPressed: _sending ? null : _pick,
              icon: const Icon(Icons.add_a_photo_outlined, size: 18),
              label: Text('Add a photo (optional)'.tr, maxLines: 2, overflow: TextOverflow.ellipsis),
            )
          else
            _photoRow(context, p),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(12)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.lock_outline_rounded, size: 18, color: RideUi.muted(context)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                    'Your phone number is not shared. Your captain answers in the app, and our support team helps you get it back.'.tr,
                    style: TextStyle(fontSize: 12.5, color: RideUi.muted(context))),
              ),
            ]),
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: ElevatedButton(
              key: const ValueKey('lost-item-submit'),
              onPressed: _sending ? null : _send,
              child: _sending
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))
                  : Text('Send report'.tr),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _photoRow(BuildContext context, TicketShot p) => Row(key: const ValueKey('lost-item-photo-row'), children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.memory(p.bytes, width: 64, height: 64, fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(width: 64, height: 64, color: RideUi.tile(context))),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: p.uploading
              ? Row(children: [
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                  Flexible(child: Text('Uploading…'.tr, style: TextStyle(fontSize: 12.5, color: RideUi.muted(context)))),
                ])
              : p.error != null
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(p.error!, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, color: Color(0xFFB91C1C))),
                      TextButton(
                        key: const ValueKey('lost-item-photo-retry'),
                        style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 36)),
                        onPressed: () => _upload(p),
                        child: Text('Retry'.tr),
                      ),
                    ])
                  : Text('Photo added'.tr, style: TextStyle(fontSize: 12.5, color: RideUi.muted(context))),
        ),
        IconButton(
          key: const ValueKey('lost-item-photo-remove'),
          tooltip: 'Remove'.tr,
          onPressed: _sending ? null : () => setState(() => _photo = null),
          icon: const Icon(Icons.close_rounded),
        ),
      ]);
}
