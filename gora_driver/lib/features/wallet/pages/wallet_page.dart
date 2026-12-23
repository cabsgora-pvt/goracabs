import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../l10n/l10n.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../models/models.dart';
import '../../../providers/driver_provider.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../bloc/wallet_bloc.dart';
import '../widgets/add_balance_sheet.dart';
import '../widgets/plan_rules_notice.dart';
import 'withdraw_page.dart';

/// One-tap top-ups on the balance card (each opens Add balance with it filled in).
const kWalletQuickAdd = [200, 500, 1000, 2000];

/// "How the wallet works" (English; shown through .tr).
const kWalletFaqs = [
  (
    'How do I add money?',
    'Tap Add balance or a quick amount and pay with UPI, card or net banking. '
        'The money shows here, on home and in Account as soon as the payment is confirmed.',
  ),
  (
    'Why keep money in the wallet?',
    "Gora's charges on cash rides are taken from your wallet, and some services need a "
        'minimum balance before you can go online for them.',
  ),
  (
    'How do I withdraw?',
    'Tap Withdraw, enter the amount and choose your bank account or UPI QR. The amount is '
        'held at once and paid out after Gora approves it.',
  ),
  (
    'Paid, but the balance did not change?',
    'It updates by itself within a minute. Pull down to refresh. If it is still missing, '
        'contact Support with the payment details.',
  ),
];

/// The icon that says what a wallet row was.
IconData walletKindIcon(String kind, bool credit) => switch (kind) {
      'recharge' => Icons.add_card_rounded,
      'ride_earning' => Icons.local_taxi_rounded,
      'commission' => Icons.percent_rounded,
      'subscription' => Icons.workspace_premium_rounded,
      'withdrawal' || 'withdrawal_hold' => Icons.account_balance_rounded,
      'withdrawal_released' => Icons.replay_rounded,
      'admin_credit' => Icons.card_giftcard_rounded,
      'admin_debit' => Icons.remove_circle_outline_rounded,
      'incentive' => Icons.emoji_events_rounded,
      'cancellation_fee' => Icons.event_busy_rounded,
      'fleet_share' => Icons.directions_car_filled_rounded,
      _ => credit ? Icons.south_west_rounded : Icons.north_east_rounded,
    };

/// The driver's wallet: balance with Add balance / Withdraw and quick
/// top-ups, the plan notice, history with filters, and a short FAQ.
///
/// A top-up confirmed by the server shows here at once (the bloc listens to
/// WalletSync), as it does on home and in Account.
class WalletPage extends StatelessWidget {
  static const route = '/wallet';
  const WalletPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => WalletBloc()..add(LoadWalletEvent()),
      child: Scaffold(
        appBar: blueAppBar('Wallet'.tr),
        backgroundColor: Cap.bg,
        body: const _WalletView(),
      ),
    );
  }
}

class _WalletView extends StatefulWidget {
  const _WalletView();
  @override
  State<_WalletView> createState() => _WalletViewState();
}

class _WalletViewState extends State<_WalletView> {
  WalletFilter _filter = WalletFilter.all;

  @override
  void initState() {
    super.initState();
    // The Captain Pass / commission modes may have changed since home loaded
    // the profile: read it again for the notice.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        unawaited(context.read<DriverProvider>().refreshProfile());
      } catch (_) {}
    });
  }

  Future<void> _refresh() {
    final done = Completer<void>();
    context.read<WalletBloc>().add(LoadWalletEvent(silent: true, done: done));
    return done.future;
  }

  Future<void> _addBalance({int? amount}) async {
    final bloc = context.read<WalletBloc>();
    final messenger = ScaffoldMessenger.of(context);
    String? phone;
    try { phone = context.read<DriverProvider>().phone; } catch (_) {}
    final s = bloc.state;
    final newBalance = await showAddBalanceSheet(context,
        phone: phone, initialAmount: amount, balanceBefore: s is WalletLoaded ? s.balance : null);
    if (newBalance == null) {
      // Closed, or paid but not confirmed yet (it is being looked for): read
      // once more in case the money already landed.
      bloc.add(LoadWalletEvent(silent: true));
      return;
    }
    // The sheet published the confirmed balance: this page, home and Account
    // already show it, and the history is being read for the new row.
    messenger.showSnackBar(SnackBar(
      content: Text('Money added. Wallet balance ₹{b}'.trf({'b': newBalance.toStringAsFixed(2)})),
      backgroundColor: AppColors.green,
    ));
  }

  Future<void> _withdraw(double balance) async {
    final bloc = context.read<WalletBloc>();
    // A request takes the money out of the wallet at once (held until paid
    // out), so the balance and history are read again.
    await Navigator.push(context, MaterialPageRoute(builder: (_) => WithdrawPage(balance: balance)));
    bloc.add(LoadWalletEvent(silent: true));
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<WalletBloc, WalletState>(
      builder: (context, state) {
        if (state is WalletError) return _ErrorView(message: state.message);
        if (state is! WalletLoaded) return const AppLoader();
        final shown = state.transactions.where((t) => walletRowShown(_filter, t)).toList();
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            key: const ValueKey('wallet_list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
            children: [
              const PlanRulesNotice(padding: EdgeInsets.only(bottom: 14)),
              _BalanceCard(
                balance: state.balance,
                onAdd: () => _addBalance(),
                onQuick: (a) => _addBalance(amount: a),
                onWithdraw: () => _withdraw(state.balance),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Expanded(child: Text('Transactions'.tr, style: Cap.title(size: 17))),
                  if (state.transactions.isNotEmpty)
                    Text(state.transactions.length == 1 ? '1 entry'.tr : '{n} entries'.trf({'n': state.transactions.length}),
                        style: Cap.caption(size: 12.5)),
                ]),
              ),
              if (state.transactions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Wrap(
                    key: const ValueKey('wallet_filters'),
                    spacing: 8,
                    runSpacing: 8,
                    children: [for (final f in WalletFilter.values) _filterChip(f)],
                  ),
                ),
              if (shown.isEmpty)
                _Empty(filter: state.transactions.isEmpty ? WalletFilter.all : _filter, none: state.transactions.isEmpty)
              else
                Container(
                  key: const ValueKey('wallet_history'),
                  decoration: BoxDecoration(
                    color: Cap.surface,
                    borderRadius: BorderRadius.circular(Cap.radius + 2),
                    border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
                    boxShadow: Cap.softShadow,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(children: [
                    for (var i = 0; i < shown.length; i++) ...[
                      if (i > 0) Padding(padding: const EdgeInsets.only(left: 66), child: Container(height: 1, color: Cap.divider)),
                      _TxnRow(txn: shown[i]),
                    ],
                  ]),
                ),
              const _Faq(),
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip(WalletFilter f) {
    final on = _filter == f;
    return Material(
      color: on ? Cap.navy : Cap.surface,
      shape: StadiumBorder(side: BorderSide(color: on ? Cap.navy : Cap.divider)),
      child: InkWell(
        key: ValueKey('wallet_filter_${f.name}'),
        customBorder: const StadiumBorder(),
        onTap: () => setState(() => _filter = f),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(walletFilterLabel(f),
              style: Cap.body(size: 13, weight: FontWeight.w800, color: on ? Colors.white : Cap.ink)),
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  final String message;
  const _ErrorView({required this.message});
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.cloud_off_rounded, size: 40, color: Cap.muted),
        const SizedBox(height: 10),
        Text(message, textAlign: TextAlign.center, style: Cap.body(size: 14, weight: FontWeight.w700)),
        const SizedBox(height: 14),
        CapButton(
          label: 'Retry'.tr,
          icon: Icons.refresh_rounded,
          height: 46,
          onPressed: () => context.read<WalletBloc>().add(LoadWalletEvent()),
        ),
      ]),
    ),
  );
}

/// The brand-gradient balance card (red below zero): the balance, quick
/// top-ups, Add balance and Withdraw.
class _BalanceCard extends StatelessWidget {
  final double balance;
  final VoidCallback onAdd;
  final ValueChanged<int> onQuick;
  final VoidCallback onWithdraw;
  const _BalanceCard({required this.balance, required this.onAdd, required this.onQuick, required this.onWithdraw});

  @override
  Widget build(BuildContext context) {
    final negative = balance < 0;
    return CapHeroCard(
      gradient: negative
          ? const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xFFE53935), Color(0xFFB71C1C)])
          : null,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(11)),
            child: const Icon(Icons.account_balance_wallet_rounded, size: 18, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Flexible(child: Text('Available balance'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: Cap.overline(size: 11.5, color: Colors.white70).copyWith(letterSpacing: 1.0))),
        ]),
        const SizedBox(height: 12),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text('₹ ${balance.toStringAsFixed(2)}', key: const ValueKey('wallet_balance'),
              style: Cap.display(size: 40, color: Colors.white).copyWith(letterSpacing: -1.2)),
        ),
        if (balance <= 0) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(20)),
            child: Text('Recharge to keep receiving rides'.tr,
                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
          ),
        ],
        const SizedBox(height: 16),
        // Quick top-ups in one row on any phone.
        Row(key: const ValueKey('wallet_quick_add'), children: [
          for (var i = 0; i < kWalletQuickAdd.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: Material(
                color: Colors.white.withValues(alpha: 0.16),
                shape: StadiumBorder(side: BorderSide(color: Colors.white.withValues(alpha: 0.35))),
                child: InkWell(
                  key: ValueKey('wallet_quick_${kWalletQuickAdd[i]}'),
                  customBorder: const StadiumBorder(),
                  onTap: () => onQuick(kWalletQuickAdd[i]),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('+₹${kWalletQuickAdd[i]}',
                            style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: _heroButton(
              key: const ValueKey('wallet_add_balance'),
              label: 'Add balance'.tr,
              icon: Icons.add_rounded,
              filled: true,
              onTap: onAdd,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _heroButton(
              key: const ValueKey('wallet_withdraw'),
              label: 'Withdraw'.tr,
              icon: Icons.north_east_rounded,
              filled: false,
              onTap: onWithdraw,
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _heroButton({required Key key, required String label, required IconData icon, required bool filled, required VoidCallback onTap}) {
    final fg = filled ? Cap.navy : Colors.white;
    return SizedBox(
      height: 48,
      child: ElevatedButton(
        key: key,
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: filled ? Colors.white : Colors.white.withValues(alpha: 0.10),
          foregroundColor: fg,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: filled ? BorderSide.none : BorderSide(color: Colors.white.withValues(alpha: 0.6), width: 1.2),
          ),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 19, color: fg),
          const SizedBox(width: 6),
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: fg)),
          ),
        ]),
      ),
    );
  }
}

class _TxnRow extends StatelessWidget {
  final WalletTransaction txn;
  const _TxnRow({required this.txn});
  @override
  Widget build(BuildContext context) {
    // A ₹0 row (a 0% commission) is neither money in nor out: grey.
    final c = txn.isZero ? Cap.muted : (txn.isCredit ? AppColors.green : AppColors.red);
    return Padding(
      key: ValueKey('wallet_txn_${txn.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        Container(
          width: 40, height: 40,
          decoration: BoxDecoration(color: c.withValues(alpha: 0.12), shape: BoxShape.circle),
          child: Icon(walletKindIcon(txn.kind, txn.isCredit), color: c, size: 19),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(txn.type, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14, weight: FontWeight.w800)),
          if (txn.description.isNotEmpty)
            Text(txn.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
          if (txn.date.isNotEmpty)
            Text(txn.date, style: Cap.caption(size: 11)),
        ])),
        const SizedBox(width: 8),
        Text(txn.amount, style: Cap.body(size: 15.5, weight: FontWeight.w900, color: c).copyWith(letterSpacing: -0.2)),
      ]),
    );
  }
}

/// Nothing to show: no history at all, or none of this kind yet.
class _Empty extends StatelessWidget {
  final WalletFilter filter;
  final bool none;
  const _Empty({required this.filter, required this.none});

  @override
  Widget build(BuildContext context) {
    final title = none
        ? 'No transactions yet'.tr
        : switch (filter) {
            WalletFilter.added => 'No money added yet'.tr,
            WalletFilter.earnings => 'No ride earnings yet'.tr,
            WalletFilter.commission => 'No commission yet'.tr,
            WalletFilter.withdrawals => 'No withdrawals yet'.tr,
            WalletFilter.all => 'No transactions yet'.tr,
          };
    final icon = none
        ? Icons.receipt_long_outlined
        : switch (filter) {
            WalletFilter.added => Icons.add_card_rounded,
            WalletFilter.earnings => Icons.local_taxi_rounded,
            WalletFilter.commission => Icons.percent_rounded,
            WalletFilter.withdrawals => Icons.account_balance_rounded,
            WalletFilter.all => Icons.receipt_long_outlined,
          };
    return Container(
      key: const ValueKey('wallet_empty'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(Cap.radius),
        border: Border.all(color: Cap.divider),
      ),
      child: Column(children: [
        CapIllustration(icon: icon, color: Cap.muted, size: 64),
        const SizedBox(height: 10),
        Text(title, textAlign: TextAlign.center, style: Cap.body(size: 14.5, weight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text('Money you add, ride earnings and withdrawals show here.'.tr,
            textAlign: TextAlign.center, style: Cap.caption(size: 12.5)),
      ]),
    );
  }
}

/// "How the wallet works": a few questions drivers ask.
class _Faq extends StatelessWidget {
  const _Faq();
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
          child: Text('How the wallet works'.tr, style: Cap.title(size: 17)),
        ),
        Container(
          key: const ValueKey('wallet_faq'),
          decoration: BoxDecoration(
            color: Cap.surface,
            borderRadius: BorderRadius.circular(Cap.radius),
            border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Theme(
            // No ExpansionTile borders inside the card.
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: Column(children: [
              for (var i = 0; i < kWalletFaqs.length; i++)
                ExpansionTile(
                  key: ValueKey('wallet_faq_$i'),
                  title: Text(kWalletFaqs[i].$1.tr, style: Cap.body(size: 14, weight: FontWeight.w800)),
                  iconColor: Cap.accent,
                  collapsedIconColor: Cap.muted,
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  children: [Text(kWalletFaqs[i].$2.tr, style: Cap.caption(size: 13))],
                ),
            ]),
          ),
        ),
      ]);
}
