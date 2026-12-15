import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../utils/server_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// C9: "Rider didn't pay cash?" — the driver reports a completed cash ride the
// rider left without paying (POST /rides/:id/cash-not-paid). The server opens
// one support ticket; no money moves. It accepts it for 48 hours after the
// ride; a second report answers {ok:true, already:true}.
// ─────────────────────────────────────────────────────────────────────────────

const cashNotPaidLabel = "Rider didn't pay cash?";
const cashNotPaidDoneText = 'Reported. Our team will contact you.';
const cashNotPaidAlreadyText = 'Already reported. Our team will contact you.';
const cashNotPaidConfirmTitle = 'Report unpaid cash?';
const cashNotPaidConfirmBody =
    'Report this only if the rider left without paying the cash fare. Our team will look into it and contact you. Nothing is charged or paid now.';

/// How long after the ride the server takes the report.
const cashNotPaidWindow = Duration(hours: 48);

/// Whether a ride can still be reported: completed, cash, ended within
/// [cashNotPaidWindow] (an unknown end time is left to the server).
bool cashReportOpen({
  required bool completed,
  required String? paymentMode,
  DateTime? completedAt,
  DateTime? now,
}) {
  if (!completed || paymentMode != 'cash') return false;
  if (completedAt == null) return true;
  return (now ?? DateTime.now()).difference(completedAt) <= cashNotPaidWindow;
}

/// Whether the ride document says it was already reported (cashDispute).
bool cashAlreadyReported(Map<String, dynamic>? ride) => ride?['cashDispute'] is Map;

class CashNotPaidButton extends StatefulWidget {
  final String rideId;
  final bool alreadyReported;
  const CashNotPaidButton({super.key, required this.rideId, this.alreadyReported = false});

  @override
  State<CashNotPaidButton> createState() => _CashNotPaidButtonState();
}

class _CashNotPaidButtonState extends State<CashNotPaidButton> {
  late bool _reported = widget.alreadyReported;
  bool _busy = false;

  Future<void> _report() async {
    if (_busy || _reported || widget.rideId.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('cash_not_paid_confirm'),
        title: Text(cashNotPaidConfirmTitle.tr),
        content: Text(cashNotPaidConfirmBody.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          FilledButton(
            key: const ValueKey('cash_not_paid_send'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Report'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.reportCashNotPaid(widget.rideId);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your internet and try again.'.tr};
    }
    if (!mounted) return;
    final failed = res['error'] != null || res['_status'] != null;
    setState(() {
      _busy = false;
      if (!failed) _reported = true;
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: const ValueKey('cash_not_paid_result'),
      content: Text(failed
          ? serverText((res['error'] ?? 'Could not send the report. Please try again.'.tr).toString())
          : (res['already'] == true ? cashNotPaidAlreadyText : cashNotPaidDoneText).tr),
      backgroundColor: failed ? AppColors.red : AppColors.green,
      duration: const Duration(seconds: 5),
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (_reported) {
      return Padding(
        key: const ValueKey('cash_not_paid_reported'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(Icons.check_circle_outline_rounded, size: 18, color: AppColors.textGrey),
          const SizedBox(width: 6),
          Flexible(
            child: Text(cashNotPaidDoneText.tr,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textGrey)),
          ),
        ]),
      );
    }
    return Center(
      child: TextButton.icon(
        key: const ValueKey('cash_not_paid_button'),
        onPressed: _busy ? null : _report,
        icon: _busy
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.report_gmailerrorred_rounded, size: 19, color: AppColors.red),
        label: Text(cashNotPaidLabel.tr,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.red)),
      ),
    );
  }
}
