import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../l10n/l10n.dart';

abstract class WalletEvent extends Equatable {
  @override List<Object?> get props => [];
}
class LoadWalletEvent extends WalletEvent {}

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
  WalletBloc() : super(WalletInitial()) {
    on<LoadWalletEvent>(_onLoad);
  }
  Future<void> _onLoad(LoadWalletEvent e, Emitter emit) async {
    emit(WalletLoading());
    try {
      final res = await DriverApiService.getWallet();
      final bal = res['balance'];
      if (res['error'] != null || bal is! num) {
        emit(WalletError(res['error'] != null
            ? 'Could not load your wallet: {e}'.trf({'e': res['error']})
            : 'Could not load your wallet. Please try again.'.tr));
        return;
      }
      final balance = bal.toDouble();
      final txns = ((res['transactions'] as List?) ?? []).map((raw) {
        final t = Map<String, dynamic>.from(raw as Map);
        final amt = (t['amount'] as num?) ?? 0;
        final credit = amt >= 0;
        return WalletTransaction(
          id: t['_id']?.toString() ?? '',
          type: _prettyType(t['type']?.toString() ?? ''),
          description: walletDescription((t['description'] ?? '').toString()),
          amount: '${credit ? '+' : '-'}₹${amt.abs().toStringAsFixed(0)}',
          date: _fmtDate(t['createdAt']?.toString()),
          isCredit: credit,
        );
      }).toList();
      emit(WalletLoaded(balance, txns));
    } catch (_) {
      emit(WalletError('Could not load your wallet. Check your internet and try again.'.tr));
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
