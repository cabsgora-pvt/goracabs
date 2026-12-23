import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../l10n/l10n.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import '../account/pages/captain_pass_page.dart' show CaptainPassPage, passServiceName;
import 'widgets/add_balance_sheet.dart';

/// Going online refused by one of the admin's rules (POST /auth/driver/online
/// → 409):
///   LOW_WALLET    {error, minWallet, walletBalance, service} — the wallet is
///                 below the minimum of every service the driver takes
///   LOW_WALLET    {walletBlocked: true, minWallet: -max, maxNegativeWallet,
///                 walletBalance, amountNeeded, service, error} — the wallet
///                 is below the admin's −₹max limit (goraadmin
///                 lib/driver-gates.ts walletBlockProblem)
///   PASS_REQUIRED {error} — only Captain Pass drivers may go online now
class OnlineGate {
  static const lowWallet = 'LOW_WALLET';
  static const passRequired = 'PASS_REQUIRED';

  final String code;
  final String error;
  final num? minWallet;
  final num? walletBalance;
  /// The service key the minimum is for ('taxi', 'delivery' …).
  final String service;
  /// The wallet is below the admin's negative limit (−₹[maxNegativeWallet]),
  /// not under a service's minimum: minWallet is then that negative limit.
  final bool walletBlocked;
  /// walletBlocked: the limit, as a positive number (500 for −₹500).
  final num? maxNegativeWallet;
  /// walletBlocked: what the server says has to be added to go online.
  final num? amountNeeded;
  const OnlineGate({
    required this.code,
    this.error = '',
    this.minWallet,
    this.walletBalance,
    this.service = '',
    this.walletBlocked = false,
    this.maxNegativeWallet,
    this.amountNeeded,
  });

  /// The refusal in a reply, or null when the reply is something else.
  static OnlineGate? fromResponse(Map<String, dynamic> res) {
    final c = (res['code'] ?? '').toString();
    if (c != lowWallet && c != passRequired) return null;
    num? n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}');
    return OnlineGate(
      code: c,
      error: (res['error'] ?? '').toString(),
      minWallet: n(res['minWallet']),
      walletBalance: n(res['walletBalance']),
      service: (res['service'] ?? '').toString(),
      walletBlocked: res['walletBlocked'] == true,
      maxNegativeWallet: n(res['maxNegativeWallet']),
      amountNeeded: n(res['amountNeeded']),
    );
  }

  bool get isLowWallet => code == lowWallet;

  /// The rupees still missing to reach the minimum (null when unknown).
  int? get shortfall {
    if (walletBlocked) return blockedNeed;
    final m = minWallet, b = walletBalance;
    if (m == null || b == null) return null;
    final s = (m - b).ceil();
    return s > 0 ? s : null;
  }

  /// walletBlocked: the limit as a positive number — maxNegativeWallet, else
  /// the negative minWallet the server sends with it.
  num? get _blockLimit => (maxNegativeWallet ?? minWallet)?.abs();

  /// walletBlocked: the rupees to add to get back to −₹limit — the server's
  /// amountNeeded, else worked out from the limit and the balance.
  int? get blockedNeed {
    final need = amountNeeded;
    if (need != null) return need > 0 ? need.ceil() : null;
    final m = _blockLimit, b = walletBalance;
    if (m == null || b == null) return null;
    final s = (-m - b).ceil();
    return s > 0 ? s : null;
  }

  static String _rupees(num v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2);

  /// "Keep at least ₹200 in your wallet for Taxi rides. Your balance: ₹50"
  ///
  /// A wallet below the admin's negative limit (walletBlocked) has no
  /// "minimum" to keep — the old line read "Keep at least ₹-500 …". It says
  /// "Your wallet is below the allowed -₹500. Add ₹150 to go online.",
  /// written on the phone in the captain's language.
  String get lowWalletText {
    if (walletBlocked) {
      final limit = _blockLimit, need = blockedNeed;
      if (limit != null && need != null) {
        return 'Your wallet is below the allowed -₹{max}. Add ₹{need} to go online.'
            .trf({'max': _rupees(limit), 'need': need});
      }
      return error.isNotEmpty ? error : 'Add balance to go online'.tr;
    }
    return 'Keep at least ₹{min} in your wallet for {service} rides. Your balance: ₹{bal}'.trf({
      'min': (minWallet ?? 0).toStringAsFixed(0),
      'service': passServiceName(service.isEmpty ? 'taxi' : service),
      'bal': (walletBalance ?? 0).toStringAsFixed(0),
    });
  }

  @override
  bool operator ==(Object other) =>
      other is OnlineGate && other.code == code && other.minWallet == minWallet && other.walletBalance == walletBalance && other.service == service &&
      other.walletBlocked == walletBlocked && other.maxNegativeWallet == maxNegativeWallet && other.amountNeeded == amountNeeded;
  @override
  int get hashCode => Object.hash(code, minWallet, walletBalance, service, walletBlocked, maxNegativeWallet, amountNeeded);
}

/// The sheet for a refused GO. Low wallet: "Add balance" opens the add-balance
/// sheet with the missing amount filled in; once the server confirms the money
/// and it covers the minimum, [goOnline] (the GO the driver had tapped) runs
/// again. Pass required: "Get Captain Pass" opens the pass page.
Future<void> showOnlineGateSheet(BuildContext context, OnlineGate gate, {Future<void> Function()? goOnline, String? phone}) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Cap.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (c) => _GateSheet(gate: gate),
  );
  if (action == null || !context.mounted) return;
  if (action == 'pass') {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const CaptainPassPage()));
    return;
  }
  final messenger = ScaffoldMessenger.maybeOf(context);
  final added = await showAddBalanceSheet(
    context,
    phone: phone,
    initialAmount: gate.shortfall,
    balanceBefore: gate.walletBalance?.toDouble(),
  );
  if (added == null) return;
  messenger?.showSnackBar(SnackBar(
    content: Text('Money added. Wallet balance ₹{b}'.trf({'b': added.toStringAsFixed(2)})),
    backgroundColor: AppColors.green,
  ));
  final min = gate.minWallet;
  if (goOnline != null && (min == null || added >= min) && context.mounted) await goOnline();
}

class _GateSheet extends StatelessWidget {
  final OnlineGate gate;
  const _GateSheet({required this.gate});

  @override
  Widget build(BuildContext context) {
    final low = gate.isLowWallet;
    final color = low ? Cap.orange : Cap.accent;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Column(
          key: ValueKey(low ? 'online_gate_low_wallet' : 'online_gate_pass_required'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const CapSheetHandle(),
            const SizedBox(height: 18),
            Center(
              child: CapIllustration(
                icon: low ? Icons.account_balance_wallet_rounded : Icons.workspace_premium_rounded,
                color: color,
                size: 84,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              low ? 'Add balance to go online'.tr : 'Only Captain Pass drivers can take rides now'.tr,
              textAlign: TextAlign.center,
              style: Cap.title(size: 19),
            ),
            const SizedBox(height: 8),
            Text(
              low ? gate.lowWalletText : 'Get a Captain Pass to go online and start getting rides.'.tr,
              key: const ValueKey('online_gate_text'),
              textAlign: TextAlign.center,
              style: Cap.caption(size: 13.5, color: Cap.ink),
            ),
            const SizedBox(height: 18),
            CapButton(
              key: ValueKey(low ? 'online_gate_add_balance' : 'online_gate_get_pass'),
              label: low ? 'Add balance'.tr : 'Get Captain Pass'.tr,
              icon: low ? Icons.add_rounded : Icons.workspace_premium_rounded,
              onPressed: () => Navigator.pop(context, low ? 'add' : 'pass'),
            ),
            const SizedBox(height: 6),
            TextButton(
              key: const ValueKey('online_gate_later'),
              onPressed: () => Navigator.pop(context),
              child: Text('Not now'.tr),
            ),
          ],
        ),
      ),
    );
  }
}
