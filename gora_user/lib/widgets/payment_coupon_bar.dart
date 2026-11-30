import 'dart:async';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../screens/wallet_screen.dart' show showAddMoneySheet;
import '../services/api_service.dart';
import '../utils/pending_coupon.dart';
import 'ride_ui/ride_tokens.dart';

/// How long the trip (fare, tip, pickup) must stay unchanged before an
/// applied code is checked again.
const kCouponRecheckDelay = Duration(milliseconds: 600);

/// What the server said about a coupon on one trip (POST /promos/preview).
class CouponCheck {
  /// valid: the server will give [discount]. null: it could not be asked
  /// (offline, an error) — the code is checked at booking instead.
  final bool? valid;
  final int discount;
  final int? payable;
  final String reason;
  const CouponCheck({this.valid, this.discount = 0, this.payable, this.reason = ''});

  static const unchecked = CouponCheck();

  static CouponCheck fromResponse(Map<String, dynamic> res) {
    if (res['error'] != null || res['valid'] is! bool) return unchecked;
    final valid = res['valid'] == true;
    return CouponCheck(
      valid: valid,
      discount: valid ? ((res['discount'] as num?) ?? 0).round() : 0,
      payable: (res['payable'] as num?)?.round(),
      reason: (res['reason'] ?? '').toString(),
    );
  }

  /// The rider's line for it.
  String message() {
    if (valid == null) return 'Could not check the coupon right now — it is checked at booking.'.tr;
    if (valid == true) {
      return payable != null
          ? 'Coupon applied: −₹{discount} · you pay ₹{payable}'.trf({'discount': discount, 'payable': payable})
          : 'Coupon applied: −₹{discount}'.trf({'discount': discount});
    }
    return reason.isNotEmpty ? 'Coupon not applied: {reason}'.trf({'reason': reason}) : 'Coupon not valid for this trip'.tr;
  }
}

// Reusable Ola-style "Cash · Coupon" bottom row used across all booking screens.
// Picks a payment mode (cash/online/advance) and applies an admin-managed coupon,
// reporting back via [onChanged].
class PaymentCouponBar extends StatefulWidget {
  /// The fare the coupon is previewed on (and the wallet balance compared to).
  final num baseFare;
  /// The trip the coupon is for, as /rides/book will see it: the server's
  /// preview (POST /promos/preview) applies the same rules — zone (from the
  /// pickup), service, minimum fare, per-rider use. The phone no longer works
  /// a discount out from the admin's coupon list.
  final String service;
  final num tip;
  final double? pickupLat;
  final double? pickupLng;
  final void Function(String paymentMode, String couponCode, int couponDiscount) onChanged;
  final Color accent;
  /// What the bar shows when it opens. Display only — nothing is reported via
  /// [onChanged] until the rider changes something, exactly as before; this
  /// just stops a re-opened sheet from showing "Cash" when the booking already
  /// holds another choice.
  final String initialPaymentMode;
  final String initialCouponCode;
  final int initialCouponDiscount;
  const PaymentCouponBar({
    super.key,
    required this.baseFare,
    required this.onChanged,
    this.service = 'taxi',
    this.tip = 0,
    this.pickupLat,
    this.pickupLng,
    this.accent = const Color(0xFF0A3CC8),
    this.initialPaymentMode = 'cash',
    this.initialCouponCode = '',
    this.initialCouponDiscount = 0,
  });

  @override
  State<PaymentCouponBar> createState() => _PaymentCouponBarState();
}

class _PaymentCouponBarState extends State<PaymentCouponBar> {
  String _paymentMode = 'cash';
  String _couponCode = '';
  int _couponDiscount = 0;
  bool _walletEnabled = true;
  bool _onlineEnabled = false;
  num? _walletBalance;
  // The server's last word on _couponCode for this trip.
  CouponCheck _check = CouponCheck.unchecked;
  // Re-checks the code when the fare / tip / pickup change, once they settle.
  Timer? _recheck;
  // Answers to an older check are dropped.
  int _seq = 0;
  // The code came from the Offers screen's "Apply" (PendingCoupon): cleared
  // once the server has accepted or refused it on a trip.
  bool _fromPending = false;

  @override
  void initState() {
    super.initState();
    _paymentMode = widget.initialPaymentMode;
    _couponCode = widget.initialCouponCode;
    _couponDiscount = widget.initialCouponDiscount;
    _loadPaymentConfig();
    _loadWalletBalance();
    // A code the booking already holds: check it against this trip.
    if (_couponCode.isNotEmpty) {
      _scheduleRecheck();
    } else {
      _loadPendingCoupon();
    }
  }

  /// A code the rider applied on the Offers screen: take it up here and let
  /// the server check it against this trip, like a typed one.
  Future<void> _loadPendingCoupon() async {
    final p = await PendingCoupon.load();
    if (p == null || !mounted || _couponCode.isNotEmpty || !p.appliesTo(widget.service)) return;
    setState(() {
      _couponCode = p.code;
      _fromPending = true;
    });
    _scheduleRecheck();
  }

  @override
  void didUpdateWidget(covariant PaymentCouponBar old) {
    super.didUpdateWidget(old);
    if (_couponCode.isEmpty) return;
    if (old.baseFare != widget.baseFare || old.tip != widget.tip || old.service != widget.service ||
        old.pickupLat != widget.pickupLat || old.pickupLng != widget.pickupLng) {
      _scheduleRecheck();
    }
  }

  @override
  void dispose() {
    _recheck?.cancel();
    super.dispose();
  }

  void _scheduleRecheck() {
    _recheck?.cancel();
    _recheck = Timer(kCouponRecheckDelay, () async {
      final code = _couponCode;
      if (code.isEmpty || !mounted) return;
      final c = await _preview(code);
      if (c == null || !mounted || code != _couponCode) return;
      _applyCheck(code, c);
    });
  }

  /// POST /promos/preview for [code] on this trip; null when superseded.
  Future<CouponCheck?> _preview(String code) async {
    final mine = ++_seq;
    CouponCheck c;
    if (widget.baseFare <= 0) {
      c = CouponCheck.unchecked;
    } else {
      try {
        c = CouponCheck.fromResponse(await ApiService.previewPromo(
          code: code, service: widget.service, fare: widget.baseFare, tip: widget.tip,
          pickupLat: widget.pickupLat, pickupLng: widget.pickupLng,
        ));
      } catch (_) {
        c = CouponCheck.unchecked;
      }
    }
    return mine == _seq ? c : null;
  }

  /// Keeps the server's verdict. A code it refused is dropped (with its
  /// reason shown); one it could not check is kept, to be checked at booking.
  void _applyCheck(String code, CouponCheck c) {
    final fromPending = _fromPending && code == _couponCode;
    setState(() {
      _check = c;
      _couponCode = c.valid == false ? '' : code;
      _couponDiscount = c.discount;
    });
    _notify();
    // The Offers screen's code has been used up here (applied or refused);
    // one that could not be checked stays for the booking to check.
    if (fromPending && c.valid != null) {
      _fromPending = false;
      PendingCoupon.clear();
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(
            c.valid == true ? c.message() : '$code: ${c.message()}')));
      }
    }
  }

  Future<void> _loadPaymentConfig() async {
    final cfg = await ApiService.getPaymentConfig();
    if (!mounted) return;
    setState(() {
      _walletEnabled = cfg['walletEnabled'] != false;
      _onlineEnabled = (cfg['razorpay'] is Map) && (cfg['razorpay']['enabled'] == true);
    });
  }

  // Shown up front so a rider isn't only told their wallet was short at the
  // very end of the ride — the actual insufficient-balance check still runs
  // for real, server-side, at charge time; this is just an earlier heads-up.
  Future<void> _loadWalletBalance() async {
    try {
      final res = await ApiService.getWallet();
      // Only a real balance: an error answer is not "₹0".
      if (mounted && res['balance'] is num) setState(() => _walletBalance = res['balance'] as num);
    } catch (_) {}
  }

  /// How much the wallet is short of the fare (whole rupees, rounded up), or 0.
  int get _walletShort {
    final b = _walletBalance;
    if (b == null || widget.baseFare <= 0 || b >= widget.baseFare) return 0;
    return (widget.baseFare - b).ceil();
  }

  /// Opens the wallet top-up for what is short, then reads the new balance.
  /// Money is added only by a verified payment (the wallet's own sheet).
  Future<bool> _addMoney(BuildContext from) async {
    final added = await showAddMoneySheet(from, initialAmount: _walletShort > 0 ? _walletShort : null);
    if (added) await _loadWalletBalance();
    return added;
  }

  Color _warn(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? Colors.orange[300]! : Colors.orange[800]!;

  void _notify() => widget.onChanged(_paymentMode, _couponCode, _couponDiscount);

  Future<void> _pickPayment() async {
    // The default navy is too dark on the dark sheet: use the lighter brand blue there.
    final accent = widget.accent == RideUi.navy ? RideUi.accent(context) : widget.accent;
    Widget tile(BuildContext ctx, String mode, IconData ic, String label, String sub, {Color? subColor, Widget? action}) => ListTile(
      leading: Icon(ic, color: accent),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(sub, style: TextStyle(fontSize: 11, color: subColor, fontWeight: subColor != null ? FontWeight.w700 : null)),
      trailing: action == null && _paymentMode != mode
          ? null
          : Row(mainAxisSize: MainAxisSize.min, children: [
              ?action,
              if (_paymentMode == mode) Icon(Icons.check_circle, color: accent),
            ]),
      onTap: () => Navigator.pop(ctx, mode),
    );
    final m = await showModalBottomSheet<String>(
      context: context, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      // Rebuilt after a top-up from here, so the new balance shows at once.
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final balance = _walletBalance;
        final short = _walletShort > 0;
        final walletSub = balance == null
            ? 'Pay from your wallet balance'.tr
            : short
                ? 'Only ₹{balance} available — ₹{short} short of the fare'.trf({
                    'balance': balance.toStringAsFixed(0),
                    'short': (widget.baseFare - balance).toStringAsFixed(0),
                  })
                : '₹{balance} available'.trf({'balance': balance.toStringAsFixed(0)});
        return Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(8), child: Text('Payment method'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
          tile(ctx, 'cash', Icons.payments_outlined, 'Cash'.tr, 'Pay the driver directly'.tr),
          if (_walletEnabled)
            tile(ctx, 'wallet', Icons.account_balance_wallet_outlined, 'Gora Wallet'.tr, walletSub,
                subColor: short ? _warn(ctx) : null,
                action: short
                    ? TextButton(
                        key: const ValueKey('picker-wallet-add-money'),
                        onPressed: () async {
                          if (await _addMoney(ctx) && ctx.mounted) setSheet(() {});
                        },
                        child: Text('Add money'.tr),
                      )
                    : null),
          if (_onlineEnabled) tile(ctx, 'online', Icons.credit_card, 'Online'.tr, 'UPI / card / net banking'.tr),
        ]));
      }),
    );
    if (m != null) { setState(() => _paymentMode = m); _notify(); }
  }

  Future<void> _pickCoupon() async {
    final ctrl = TextEditingController(text: _couponCode);
    await showDialog(context: context, builder: (dctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Apply coupon'.tr),
      content: TextField(controller: ctrl, textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(hintText: 'e.g. FLAT100, GORA10'.tr, prefixIcon: const Icon(Icons.local_offer_outlined),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)))),
      actions: [
        TextButton(onPressed: () {
          _recheck?.cancel();
          _seq++;
          if (_fromPending) { _fromPending = false; PendingCoupon.clear(); }
          setState(() { _couponCode = ''; _couponDiscount = 0; _check = CouponCheck.unchecked; });
          _notify();
          Navigator.pop(dctx);
        }, child: Text('Remove'.tr)),
        ElevatedButton(
          key: const ValueKey('coupon-apply'),
          style: ElevatedButton.styleFrom(backgroundColor: widget.accent),
          onPressed: () async {
            final code = ctrl.text.trim().toUpperCase();
            if (code.isEmpty) return;
            _recheck?.cancel();
            // A typed code replaces the Offers screen's one (and says its own result).
            if (_fromPending) { _fromPending = false; PendingCoupon.clear(); }
            final c = await _preview(code);
            if (dctx.mounted) Navigator.pop(dctx);
            if (c == null || !mounted) return;
            _applyCheck(code, c);
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(c.message())));
          },
          child: Text('Apply'.tr, style: const TextStyle(color: Colors.white)),
        ),
      ],
    ));
  }

  @override
  Widget build(BuildContext context) {
    final payLabel = _paymentMode == 'online' ? 'Online'.tr : (_paymentMode == 'wallet' ? 'Wallet'.tr : 'Cash'.tr);
    final payIcon = _paymentMode == 'online' ? Icons.credit_card : (_paymentMode == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.payments_outlined);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tile = dark ? Colors.white.withValues(alpha: 0.08) : const Color(0xFFF3F4F6);
    final ink = dark ? Colors.white : const Color(0xFF111111);
    // Two light-grey pills side by side, Uber style: "Cash ▾" | "Coupon ▾".
    Widget item(IconData ic, String label, VoidCallback onTap, {Color? c}) => Expanded(child: Material(
      color: tile,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(children: [
            Icon(ic, size: 19, color: c ?? ink),
            const SizedBox(width: 8),
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: c ?? ink))),
            Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: c ?? ink),
          ]),
        ),
      ),
    ));
    final row = Row(children: [
      item(payIcon, payLabel, _pickPayment),
      const SizedBox(width: 8),
      // The server's discount; a code it could not check yet says so.
      item(Icons.local_offer_outlined,
          _couponDiscount > 0
              ? '−₹$_couponDiscount'
              : (_couponCode.isNotEmpty && _check.valid == null ? '{code} · checked at booking'.trf({'code': _couponCode}) : 'Coupon'.tr),
          _pickCoupon,
          c: _couponDiscount > 0 ? (dark ? Colors.green[400] : Colors.green[700]) : null),
    ]);
    // Paying by wallet with less in it than the fare: say so, with a way to
    // top up right here. (The server still checks the balance when it charges.)
    final short = _paymentMode == 'wallet' ? _walletShort : 0;
    if (short <= 0) return row;
    final warn = _warn(context);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      row,
      Padding(
        padding: const EdgeInsets.only(top: 6, left: 4),
        child: Row(key: const ValueKey('wallet-short-notice'), children: [
          Icon(Icons.info_outline_rounded, size: 16, color: warn),
          const SizedBox(width: 6),
          Expanded(child: Text(
              'Wallet ₹{balance} · ₹{short} short of the fare'.trf({'balance': _walletBalance!.toStringAsFixed(0), 'short': short}),
              maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: warn))),
          TextButton(
            key: const ValueKey('wallet-short-add-money'),
            onPressed: () => _addMoney(context),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
            child: Text('Add money'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
        ]),
      ),
    ]);
  }
}
