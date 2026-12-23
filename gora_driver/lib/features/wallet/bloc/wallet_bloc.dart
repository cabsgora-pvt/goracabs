import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../l10n/l10n.dart';
import '../wallet_sync.dart';

abstract class WalletEvent extends Equatable {
  @override List<Object?> get props => [];
}

/// Reads the balance and history. [silent]: keep showing what is on screen
/// while reading (pull to refresh, after a top-up) instead of a spinner, and
/// keep it if the read fails. [done] completes when the read is over.
class LoadWalletEvent extends WalletEvent {
  final bool silent;
  final Completer<void>? done;
  LoadWalletEvent({this.silent = false, this.done});
  @override List<Object?> get props => [silent, done];
}

/// The server confirmed a new balance somewhere (a top-up, a withdrawal …):
/// show it at once, then read the history again for the new row.
class WalletBalanceConfirmed extends WalletEvent {
  final double balance;
  WalletBalanceConfirmed(this.balance);
  @override List<Object?> get props => [balance];
}

abstract class WalletState extends Equatable {
  @override List<Object?> get props => [];
}
class WalletInitial extends WalletState {}
class WalletLoading extends WalletState {}
class WalletLoaded extends WalletState {
  final double balance;
  final List<WalletTransaction> transactions;
  WalletLoaded(this.balance, this.transactions);
  @override List<Object?> get props => [balance, transactions];
}
/// The wallet could not be read. Never shown as a ₹0 balance: a server
/// {error} or a dropped connection used to read as "₹ 0.00 — recharge".
class WalletError extends WalletState {
  final String message;
  WalletError(this.message);
  @override List<Object?> get props => [message];
}

class WalletBloc extends Bloc<WalletEvent, WalletState> {
  StreamSubscription<double>? _sync;

  WalletBloc() : super(WalletInitial()) {
    on<LoadWalletEvent>(_onLoad);
    on<WalletBalanceConfirmed>(_onConfirmed);
    _sync = WalletSync.changes.listen((b) {
      if (!isClosed) add(WalletBalanceConfirmed(b));
    });
  }

  @override
  Future<void> close() async {
    await _sync?.cancel();
    return super.close();
  }

  Future<void> _onConfirmed(WalletBalanceConfirmed e, Emitter<WalletState> emit) async {
    final s = state;
    // A read already under way will bring it.
    if (s is WalletLoading || s is WalletInitial) return;
    // Our own load published it.
    if (s is WalletLoaded && (s.balance - e.balance).abs() < 0.001) return;
    if (s is WalletLoaded) emit(WalletLoaded(e.balance, s.transactions));
    await _onLoad(LoadWalletEvent(silent: true), emit);
  }

  Future<void> _onLoad(LoadWalletEvent e, Emitter<WalletState> emit) async {
    final keep = e.silent && state is WalletLoaded;
    if (!keep) emit(WalletLoading());
    try {
      final res = await DriverApiService.getWallet();
      final bal = res['balance'];
      if (res['error'] != null || bal is! num) {
        if (!keep) {
          emit(WalletError(res['error'] != null
              ? 'Could not load your wallet: {e}'.trf({'e': res['error']})
              : 'Could not load your wallet. Please try again.'.tr));
        }
        return;
      }
      final balance = bal.toDouble();
      final txns = ((res['transactions'] as List?) ?? []).whereType<Map>().map((raw) {
        final t = Map<String, dynamic>.from(raw);
        final amt = (t['amount'] as num?) ?? 0;
        final credit = amt >= 0;
        final kind = t['type']?.toString() ?? '';
        final rupees = amt.abs().toStringAsFixed(0);
        // Live test 2026-12-23: a 0% commission row read as a green "+₹0".
        // A row that shows as ₹0 moved nothing: neutral, no sign.
        final zero = rupees == '0';
        return WalletTransaction(
          id: t['_id']?.toString() ?? '',
          type: _prettyType(kind),
          description: walletDescription((t['description'] ?? '').toString()),
          amount: zero ? '₹0' : '${credit ? '+' : '-'}₹$rupees',
          date: _fmtDate(t['createdAt']?.toString()),
          isCredit: credit,
          kind: kind,
          isZero: zero,
        );
      }).toList();
      emit(WalletLoaded(balance, txns));
      // Home, the banners and Account show the same figure.
      WalletSync.confirmed(balance);
    } catch (_) {
      if (!keep) emit(WalletError('Could not load your wallet. Check your internet and try again.'.tr));
    } finally {
      if (e.done != null && !e.done!.isCompleted) e.done!.complete();
    }
  }

  String _prettyType(String t) => walletTypeLabel(t);

  String _fmtDate(String? iso) {
    if (iso == null) return '';
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '';
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final h = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
    return '${d.day} ${m[d.month - 1].tr}, $h:${d.minute.toString().padLeft(2, '0')} ${d.hour >= 12 ? 'PM' : 'AM'}';
  }
}

/// A transaction's description as the driver reads it: passes bought before
/// the rename say "Subscription: …" on the server — they are Captain Passes.
String walletDescription(String d) =>
    d.startsWith('Subscription: ') ? 'Captain Pass: ${d.substring('Subscription: '.length)}' : d;

/// The wallet-history label for a transaction type (in the app's language).
String walletTypeLabel(String t) => _walletTypeLabelEn(t).tr;

String _walletTypeLabelEn(String t) {
  switch (t) {
    case 'ride_earning': return 'Ride Earning';
    case 'commission': return 'Commission';
    case 'recharge': return 'Money Added';
    case 'withdrawal': return 'Withdrawal';
    // A withdrawal request takes the money out at once and holds it until the
    // admin pays it out — or returns it.
    case 'withdrawal_hold': return 'Withdrawal (on hold)';
    case 'withdrawal_released': return 'Withdrawal returned';
    case 'admin_credit': return 'Added by Gora';
    case 'admin_debit': return 'Deducted by Gora';
    case 'subscription': return 'Captain Pass';
    // A ride in a fleet owner's vehicle: the owner's share of the earning.
    case 'fleet_share': return 'Fleet owner share';
    // The driver's share of the fee a rider paid for cancelling late.
    case 'cancellation_fee': return 'Cancellation fee';
    // An incentive target reached: the bonus paid in.
    case 'incentive': return 'Incentive bonus';
    default: return t.isEmpty ? 'Transaction' : t;
  }
}

/// The history tabs on the wallet page.
enum WalletFilter { all, added, earnings, commission, withdrawals }

/// Which tab a server transaction type belongs to (besides All).
///   Added       — money the driver put in, or Gora added
///   Earnings    — ride earnings, cancellation fees, incentives, fleet shares
///   Commission  — Gora's commission and Captain Pass purchases
///   Withdrawals — requests, holds, payouts and returned holds
/// Anything else (a deduction by Gora, a type this app does not know) is in
/// All only.
WalletFilter? walletFilterOf(String kind) => switch (kind) {
      'recharge' || 'admin_credit' => WalletFilter.added,
      'ride_earning' || 'cancellation_fee' || 'incentive' || 'fleet_share' => WalletFilter.earnings,
      'commission' || 'subscription' => WalletFilter.commission,
      'withdrawal' || 'withdrawal_hold' || 'withdrawal_released' => WalletFilter.withdrawals,
      _ => null,
    };

bool walletRowShown(WalletFilter f, WalletTransaction t) => f == WalletFilter.all || walletFilterOf(t.kind) == f;

/// A tab's label.
String walletFilterLabel(WalletFilter f) => switch (f) {
      WalletFilter.all => 'All'.tr,
      WalletFilter.added => 'Added'.tr,
      WalletFilter.earnings => 'Earnings'.tr,
      WalletFilter.commission => 'Commission'.tr,
      WalletFilter.withdrawals => 'Withdrawals'.tr,
    };
