import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../bloc/wallet_bloc.dart';
import '../../../models/models.dart';
import 'withdraw_page.dart';
import '../widgets/add_balance_sheet.dart';
import '../../../providers/driver_provider.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import 'package:provider/provider.dart';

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
        body: BlocBuilder<WalletBloc, WalletState>(
          builder: (context, state) {
            if (state is WalletLoading) return const AppLoader();
            if (state is WalletError) return _ErrorView(message: state.message);
            if (state is WalletLoaded) {
              // Pull down to read the balance and history again.
              return RefreshIndicator(
                onRefresh: () async {
                  final bloc = context.read<WalletBloc>();
                  bloc.add(LoadWalletEvent());
                  await bloc.stream.firstWhere((s) => s is WalletLoaded || s is WalletError);
                },
                child: _Body(balance: state.balance, transactions: state.transactions),
              );
            }
            return const AppLoader();
          },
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

class _Body extends StatelessWidget {
  final double balance;
  final List<WalletTransaction> transactions;
  const _Body({required this.balance, required this.transactions});

  Future<void> _addBalance(BuildContext context) async {
    final bloc = context.read<WalletBloc>();
    final messenger = ScaffoldMessenger.of(context);
    String? phone;
    try { phone = context.read<DriverProvider>().phone; } catch (_) {}
    final newBalance = await showAddBalanceSheet(context, phone: phone);
    if (newBalance == null) return;
    bloc.add(LoadWalletEvent());
    messenger.showSnackBar(SnackBar(
      content: Text('Money added. Wallet balance ₹{b}'.trf({'b': newBalance.toStringAsFixed(2)})),
      backgroundColor: AppColors.green,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final negative = balance < 0;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        // Balance summary: gradient hero (red below zero)
        CapHeroCard(
          gradient: negative
              ? const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [Color(0xFFE53935), Color(0xFFB71C1C)])
              : null,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.account_balance_wallet_rounded, size: 18, color: Colors.white70),
              const SizedBox(width: 6),
              Flexible(child: Text('Available balance'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: Cap.overline(size: 11.5, color: Colors.white70).copyWith(letterSpacing: 1.0))),
            ]),
            const SizedBox(height: 10),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text('₹ ${balance.toStringAsFixed(2)}',
                  style: Cap.display(size: 42, color: Colors.white).copyWith(letterSpacing: -1.2)),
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
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: CapButton(
                  label: 'Add balance'.tr,
                  icon: Icons.add_rounded,
                  height: 50,
                  onPressed: () => _addBalance(context),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: CapButton(
                  label: 'Withdraw'.tr,
                  icon: Icons.north_east_rounded,
                  height: 50,
                  tone: CapButtonTone.outline,
                  // A request takes the money out of the wallet at once (held
                  // until paid out), so the balance and history are reloaded.
                  onPressed: () async {
                    final bloc = context.read<WalletBloc>();
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => WithdrawPage(balance: balance)));
                    bloc.add(LoadWalletEvent());
                  },
                ),
              ),
            ]),
          ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
          child: Row(children: [
            Expanded(child: Text('TRANSACTIONS'.tr, style: Cap.overline(size: 11.5))),
            if (transactions.isNotEmpty) Text('${transactions.length}', style: Cap.caption(size: 13)),
          ]),
        ),
        if (transactions.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 28),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Cap.radius),
              border: Border.all(color: Cap.divider),
            ),
            child: Column(children: [
              Icon(Icons.receipt_long_outlined, size: 34, color: Cap.muted),
              const SizedBox(height: 8),
              Text('No transactions yet'.tr, style: Cap.body(size: 14, weight: FontWeight.w700)),
            ]),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: Cap.surface,
              borderRadius: BorderRadius.circular(Cap.radius + 2),
              border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
              boxShadow: Cap.softShadow,
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(children: [
              for (var i = 0; i < transactions.length; i++) ...[
                if (i > 0) Padding(padding: const EdgeInsets.only(left: 66), child: Container(height: 1, color: Cap.divider)),
                _TxnRow(txn: transactions[i]),
              ],
            ]),
          ),
      ],
    );
  }
}

class _TxnRow extends StatelessWidget {
  final WalletTransaction txn;
  const _TxnRow({required this.txn});
  @override
  Widget build(BuildContext context) {
    final c = txn.isCredit ? AppColors.green : AppColors.red;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        Container(
          width: 38, height: 38,
          decoration: BoxDecoration(color: c.withValues(alpha: 0.10), shape: BoxShape.circle),
          child: Icon(txn.isCredit ? Icons.south_west_rounded : Icons.north_east_rounded, color: c, size: 18),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(txn.type, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14, weight: FontWeight.w800)),
          if (txn.description.isNotEmpty)
            Text(txn.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
          if (txn.date.isNotEmpty)
            Text(txn.date, style: Cap.caption(size: 11)),
        ])),
        const SizedBox(width: 8),
        Text(txn.amount, style: Cap.body(size: 15.5, weight: FontWeight.w900, color: txn.isCredit ? AppColors.green : null)
            .copyWith(letterSpacing: -0.2)),
      ]),
    );
  }
}
