import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../core/widgets/app_widgets.dart' show blueAppBar;
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart';
import '../../utils/server_text.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'ride_record.dart' show fmtDateTime;

// ─────────────────────────────────────────────────────────────────────────────
// Lost item: a rider says they left something in the vehicle after a ride
// (goraadmin lib/lost-item.ts). The server opens a support ticket and pushes
// this driver, who answers here "I found it" / "Not in my vehicle" with an
// optional note; the rider is told at once. Gora support arranges the return:
// no phone number is shown either way.
// ─────────────────────────────────────────────────────────────────────────────

/// The longest note the server takes.
const lostItemMaxNote = 300;

/// Services a rider travels in (a parcel's sender and a hired driver's owner
/// were never in this driver's vehicle).
const lostItemServices = {'taxi', 'rental', 'outstation'};

/// How long after a ride its details still ask the server for a report: the
/// rider has 7 days to report, the driver may answer a little later.
const lostItemLookBack = Duration(days: 30);

const lostItemFoundLabel = 'I found it';
const lostItemNotFoundLabel = 'Not in my vehicle';
const lostItemPrivacyText = 'Gora support will help return the item. Phone numbers are not shared.';

/// The server's refusals of an answer, in the driver's words.
const lostItemErrorText = <String, String>{
  'LOST_NOT_FOUND': 'There is no lost item report for this ride.',
  'LOST_REPORT_CLOSED': 'This report is closed. Contact support if you need help.',
  'LOST_NOTE_TOO_LONG': 'Please keep the note under 300 characters.',
  'LOST_BAD_ANSWER': 'Please choose an answer.',
  'RATE_LIMITED': 'Too many answers. Please wait a few minutes.',
};

/// The line to show for a refused / failed answer.
String lostItemError(Map<String, dynamic> res) {
  final known = lostItemErrorText[(res['code'] ?? '').toString()];
  if (known != null) return known.tr;
  final e = (res['error'] ?? '').toString();
  return e.isEmpty ? 'Could not send your answer. Please try again.'.tr : serverText(e);
}

/// Whether a past ride's details look for a lost item report: completed, a
/// service the rider travelled in, ended within [lostItemLookBack] (an
/// unknown end is left to the server).
bool lostItemLookup({required bool completed, required String service, DateTime? completedAt, DateTime? now}) {
  if (!completed || !lostItemServices.contains(service)) return false;
  if (completedAt == null) return true;
  return (now ?? DateTime.now()).difference(completedAt) <= lostItemLookBack;
}

/// The report on one ride, and the driver's answer to it. Shows nothing when
/// the ride has none, unless [standalone] (its own page, opened from a push
/// or a notification), where it says so.
class LostItemCard extends StatefulWidget {
  final String rideId;
  final bool standalone;
  const LostItemCard({super.key, required this.rideId, this.standalone = false});

  @override
  State<LostItemCard> createState() => _LostItemCardState();
}

class _LostItemCardState extends State<LostItemCard> {
  Map<String, dynamic>? _item;
  bool _loading = true;
  bool _failed = false;
  bool _busy = false;
  bool _changing = false;
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.getLostItem(widget.rideId);
    } catch (_) {
      res = {'error': 'offline'};
    }
    if (!mounted) return;
    final failed = res['error'] != null || res['_status'] != null;
    final item = res['lostItem'];
    setState(() {
      _loading = false;
      _failed = failed;
      if (!failed) _item = item is Map ? Map<String, dynamic>.from(item) : null;
    });
  }

  Future<void> _answer(String answer) async {
    if (_busy) return;
    final note = _note.text.trim();
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.answerLostItem(widget.rideId, answer, note);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your internet and try again.'.tr};
    }
    if (!mounted) return;
    final failed = res['error'] != null || res['_status'] != null;
    final item = res['lostItem'];
    setState(() {
      _busy = false;
      if (!failed && item is Map) {
        _item = Map<String, dynamic>.from(item);
        _changing = false;
      }
    });
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('lost_item_result'),
      content: Text(failed
          ? lostItemError(res)
          : (answer == 'found' ? 'Thanks! We have told the rider you found it.' : 'Thanks. We have told the rider.').tr),
      backgroundColor: failed ? AppColors.red : AppColors.green,
      duration: const Duration(seconds: 5),
    ));
    // Closed by support meanwhile: show it as it is now.
    if (failed && res['code'] == 'LOST_REPORT_CLOSED') _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return widget.standalone
          ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          : const SizedBox.shrink();
    }
    final item = _item;
    if (item == null) {
      if (!widget.standalone) return const SizedBox.shrink();
      return CapCard(
        key: const ValueKey('lost_item_none'),
        child: Column(children: [
          Text(
            (_failed ? 'Could not load the report. Check your internet and try again.' : 'There is no lost item report for this ride.').tr,
            textAlign: TextAlign.center,
            style: Cap.body(size: 13.5),
          ),
          if (_failed) ...[
            const SizedBox(height: 8),
            TextButton(
              key: const ValueKey('lost_item_retry'),
              onPressed: () {
                setState(() => _loading = true);
                _load();
              },
              child: Text('Retry'.tr),
            ),
          ],
        ]),
      );
    }

    final status = (item['status'] ?? 'reported').toString();
    final open = item['open'] != false;
    final answered = status == 'found' || status == 'not_found';
    final asking = open && (!answered || _changing);
    final name = (item['riderName'] ?? '').toString().trim();
    final note = (item['note'] ?? '').toString().trim();
    final reportedAt = DateTime.tryParse((item['reportedAt'] ?? '').toString())?.toLocal();
    final (chip, chipColor) = !open && !answered
        ? ('Closed'.tr, Cap.muted)
        : switch (status) {
            'found' => ('You found it'.tr, Cap.green),
            'not_found' => ('Not in your vehicle'.tr, Cap.muted),
            _ => ('Waiting for your answer'.tr, Cap.orange),
          };

    final card = CapCard(
      key: const ValueKey('lost_item_card'),
      borderColor: asking ? Cap.orange.withValues(alpha: 0.6) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.luggage_rounded, size: 20, color: Cap.accent),
          const SizedBox(width: 8),
          Expanded(child: Text('Lost item report'.tr, style: Cap.body(size: 14.5, weight: FontWeight.w800))),
          const SizedBox(width: 6),
          Flexible(child: CapChip(chip, key: ValueKey('lost_item_status_$status'), color: chipColor)),
        ]),
        const SizedBox(height: 10),
        Text('{name} may have left this in your vehicle:'.trf({'name': name.isEmpty ? 'Rider'.tr : name}),
            style: Cap.caption(size: 12.5)),
        const SizedBox(height: 4),
        Text('"${(item['description'] ?? '').toString().trim()}"',
            key: const ValueKey('lost_item_description'), style: Cap.body(size: 14, weight: FontWeight.w800)),
        if (reportedAt != null) ...[
          const SizedBox(height: 4),
          Text('Reported {when}'.trf({'when': fmtDateTime(reportedAt)}), style: Cap.caption(size: 12)),
        ],
        if (answered && !_changing) ...[
          const SizedBox(height: 10),
          Row(children: [
            Icon(status == 'found' ? Icons.check_circle_rounded : Icons.cancel_outlined,
                size: 18, color: status == 'found' ? Cap.green : Cap.muted),
            const SizedBox(width: 6),
            Expanded(child: Text(
                (status == 'found' ? 'You said you found it.' : 'You said it was not in your vehicle.').tr,
                key: const ValueKey('lost_item_answer'),
                style: Cap.body(size: 13.5, weight: FontWeight.w700))),
          ]),
          if (note.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Your note: {note}'.trf({'note': note}), style: Cap.caption(size: 12.5)),
          ],
          if (open)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('lost_item_change'),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _changing = true;
                          _note.text = note;
                        }),
                child: Text('Change answer'.tr),
              ),
            ),
        ],
        if (asking) ...[
          const SizedBox(height: 12),
          Text('Please check your vehicle and answer.'.tr, style: Cap.body(size: 13, weight: FontWeight.w700)),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('lost_item_note'),
            controller: _note,
            maxLength: lostItemMaxNote,
            minLines: 1,
            maxLines: 3,
            enabled: !_busy,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Note for the rider (optional)'.tr,
              hintText: 'e.g. Found it under the back seat'.tr,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('lost_item_found'),
              style: FilledButton.styleFrom(backgroundColor: AppColors.green, foregroundColor: Colors.white),
              onPressed: _busy ? null : () => _answer('found'),
              icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.check_rounded, size: 19),
              label: Text(lostItemFoundLabel.tr, textAlign: TextAlign.center),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const ValueKey('lost_item_not_found'),
              onPressed: _busy ? null : () => _answer('not_found'),
              icon: const Icon(Icons.close_rounded, size: 19),
              label: Text(lostItemNotFoundLabel.tr, textAlign: TextAlign.center),
            ),
          ),
        ],
        if (!open) ...[
          const SizedBox(height: 8),
          Text('This report is closed.'.tr, key: const ValueKey('lost_item_closed'), style: Cap.caption(size: 12.5)),
        ],
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.lock_outline_rounded, size: 15, color: Cap.muted),
          const SizedBox(width: 6),
          Expanded(child: Text(lostItemPrivacyText.tr, style: Cap.caption(size: 11.5))),
        ]),
      ]),
    );
    // In a ride's details: spaced from the section above (nothing at all when
    // the ride has no report).
    return widget.standalone ? card : Padding(padding: const EdgeInsets.only(top: 10), child: card);
  }
}

/// The report on its own page: from a tapped push or notification.
class LostItemPage extends StatelessWidget {
  static const routeName = '/lost-item';
  final String rideId;
  const LostItemPage({super.key, required this.rideId});

  /// The page for [rideId]; its settings carry the ride id, so a second push
  /// for the same ride does not open it twice.
  static Route<void> route(String rideId) => MaterialPageRoute(
        settings: RouteSettings(name: routeName, arguments: rideId),
        builder: (_) => LostItemPage(rideId: rideId),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: blueAppBar('Lost item'.tr),
        backgroundColor: Cap.tile,
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [LostItemCard(rideId: rideId, standalone: true)],
        ),
      );
}
