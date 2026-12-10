import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../utils/duration_format.dart';
import 'ride_ui/ride_ui.dart';

/// The one "why are you cancelling?" sheet, shared by the booking screen and the
/// live ride screen. They used to differ: one asked for a reason and a confirm,
/// the other cancelled the moment a reason was tapped — an accidental tap was a
/// cancelled ride.
///
/// Resolves to the chosen reason once the rider confirms, or null when they
/// back out ("Don't cancel", system back, or a tap outside). The caller makes
/// the cancel request and decides what happens next, so each screen keeps its
/// own API call and post-cancel behaviour.
///
/// [cancelFee] above zero shows what the server will actually take, and from
/// where ([chargedFrom], see [cancelFeeNotice]), before the rider commits.
/// [freeNotice] (see [cancelFreeNotice]) says when cancelling costs nothing.
Future<String?> showCancelReasonsSheet(
  BuildContext context, {
  required List<String> reasons,
  num cancelFee = 0,
  String? chargedFrom,
  String? freeNotice,
}) =>
    showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheet) => CancelReasonsSheet(
          reasons: reasons, cancelFee: cancelFee, chargedFrom: chargedFrom, freeNotice: freeNotice),
    );

/// The fee line of the cancel sheet, or null for none.
///
/// GET /rides/{id}/cancel-fee answers {fee, chargedFrom}: `fee` is what will
/// actually be taken (0 when nothing is) and `chargedFrom` where from —
/// 'wallet' (the Gora wallet) or 'prepaid' (kept from the advance payment);
/// 'none' means nothing is taken. Nothing is shown for a fee of 0, so the
/// rider is never told about a fee they will not pay. An older server sends
/// no `chargedFrom`: its fee is then shown without a source.
String? cancelFeeNotice(num fee, String? chargedFrom) {
  if (fee <= 0 || chargedFrom == 'none') return null;
  final amount = fee == fee.roundToDouble() ? '${fee.round()}' : fee.toStringAsFixed(2);
  return switch (chargedFrom) {
    'wallet' => '₹{fee} cancellation fee will be taken from your Gora wallet'.trf({'fee': amount}),
    'prepaid' => '₹{fee} will be kept from your advance payment'.trf({'fee': amount}),
    _ => 'A ₹{fee} cancellation fee applies — your driver is already on the way.'.trf({'fee': amount}),
  };
}

/// The "free" line of the cancel sheet, from the same GET
/// /rides/{id}/cancel-fee answer, or null for none:
///  * no fee now, free until [`freeUntil`] (still ahead):
///    "Free cancellation until 4:05 PM";
///  * no fee although one is set (`waived`: true, or why — 'driver_late',
///    'free_window'): says no fee will be charged. A free window already
///    over by the time the sheet opens promises nothing;
///  * a fee that applies now, but not once the driver is late (`lateAt`,
///    still ahead): "Free to cancel if your driver has not arrived by 4:12 PM."
/// Times are judged by the server's clock ([now] in tests).
String? cancelFreeNotice(Map<String, dynamic> feeRes, {DateTime? now}) {
  if (feeRes['error'] != null) return null;
  final n = now ?? ApiService.serverNow();
  DateTime? ahead(String key) {
    final t = DateTime.tryParse('${feeRes[key] ?? ''}');
    return t != null && t.isAfter(n) ? t : null;
  }
  final feeNow = feeRes['appliesNow'] == true;
  final until = ahead('freeUntil');
  if (!feeNow && until != null) return 'Free cancellation until {time}'.trf({'time': clockTime(until)});
  final waived = feeRes['waived'];
  if (!feeNow && (waived == true || (waived is String && waived.isNotEmpty))) {
    if (waived == 'driver_late') return 'Your driver is late, so no cancellation fee will be charged.'.tr;
    // The free window, already over: nothing promised.
    if (waived == 'free_window' && feeRes['freeUntil'] != null) return null;
    return 'No cancellation fee will be charged.'.tr;
  }
  final lateAt = ahead('lateAt');
  if (feeNow && lateAt != null) {
    return 'Free to cancel if your driver has not arrived by {time}.'.trf({'time': clockTime(lateAt)});
  }
  return null;
}

class CancelReasonsSheet extends StatefulWidget {
  final List<String> reasons;
  final num cancelFee;
  final String? chargedFrom;
  final String? freeNotice;
  const CancelReasonsSheet({super.key, required this.reasons, this.cancelFee = 0, this.chargedFrom, this.freeNotice});

  @override
  State<CancelReasonsSheet> createState() => _CancelReasonsSheetState();
}

class _CancelReasonsSheetState extends State<CancelReasonsSheet> {
  String? _reason;

  @override
  Widget build(BuildContext context) {
    final feeNotice = cancelFeeNotice(widget.cancelFee, widget.chargedFrom);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
      child: RideSheetContainer(
        radius: 24,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SheetHandle(bottom: 16),
                Text('Cancel Ride'.tr, style: RideUi.title(context, size: 22)),
                const SizedBox(height: 4),
                Text('Please select a reason for cancellation'.tr, style: RideUi.caption(context, size: 13.5)),
                if (feeNotice != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const ValueKey('cancel-fee-notice'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.info_outline, size: 18, color: Colors.orange),
                      const SizedBox(width: 8),
                      Expanded(child: Text(
                        feeNotice,
                        style: const TextStyle(fontSize: 12.5, color: Colors.orange, fontWeight: FontWeight.w600),
                      )),
                    ]),
                  ),
                ],
                if (widget.freeNotice != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const ValueKey('cancel-free-notice'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.green.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.green.withValues(alpha: 0.3)),
                    ),
                    child: Row(children: [
                      Icon(Icons.check_circle_outline, size: 18, color: Colors.green.shade700),
                      const SizedBox(width: 8),
                      Expanded(child: Text(
                        widget.freeNotice!,
                        style: TextStyle(fontSize: 12.5, color: Colors.green.shade700, fontWeight: FontWeight.w600),
                      )),
                    ]),
                  ),
                ],
                const SizedBox(height: 10),
                for (var i = 0; i < widget.reasons.length; i++) ...[
                  if (i > 0) const RideDivider(),
                  _reasonTile(widget.reasons[i]),
                ],
                const SizedBox(height: 16),
                PrimaryRideButton(
                  label: 'Confirm Cancellation'.tr,
                  color: const Color(0xFFD32F2F),
                  onPressed: _reason == null ? null : () => Navigator.pop(context, _reason),
                ),
                const SizedBox(height: 4),
                RideTextAction(
                  label: "Don't cancel".tr,
                  color: RideUi.muted(context),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _reasonTile(String r) {
    final sel = _reason == r;
    return InkWell(
      onTap: () => setState(() => _reason = r),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(children: [
          // The reason goes back to the caller (and the server) in English;
          // only its label is shown in the rider's language.
          Expanded(child: Text(r.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w600))),
          Icon(sel ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: sel ? RideUi.accent(context) : RideUi.muted(context), size: 22),
        ]),
      ),
    );
  }
}
