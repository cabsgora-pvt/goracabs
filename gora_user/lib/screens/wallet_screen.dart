import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../services/payment_service.dart';
import '../providers/user_provider.dart';
import '../utils/net_errors.dart';
import '../widgets/premium.dart';

/// "₹1,234.50"-style amount with two decimals (no grouping, as elsewhere).
String walletMoney(num v) => '₹${v.toStringAsFixed(2)}';

/// What a wallet row's `source` means to a rider.
String walletSourceLabel(String source) => switch (source) {
      'recharge' => 'Money added'.tr,
      'ride' => 'Ride payment'.tr,
      'admin' => 'Adjusted by Gora'.tr,
      'refund' => 'Refund'.tr,
      'cashback' => 'Cashback'.tr,
      'cod' => 'Parcel cash on delivery'.tr,
      // A cancellation fee taken from the wallet, and a Refer & Earn reward.
      'cancellation_fee' => 'Cancellation fee'.tr,
      'referral' => 'Referral reward'.tr,
      _ => source.isEmpty ? 'Wallet'.tr : source[0].toUpperCase() + source.substring(1),
    };

/// Filter chip label for a source.
String walletSourceChip(String source) => switch (source) {
      'recharge' => 'Added'.tr,
      'ride' => 'Rides'.tr,
      'admin' => 'Adjustments'.tr,
      'refund' => 'Refunds'.tr,
      'cashback' => 'Cashback'.tr,
      'cod' => 'Parcel COD'.tr,
      'cancellation_fee' => 'Cancellation fees'.tr,
      'referral' => 'Referral rewards'.tr,
      _ => walletSourceLabel(source),
    };

/// Top-up bounds. The admin may set them in the app config
/// (`wallet: {minTopup, maxTopup}`); otherwise ₹10 to ₹1,00,000 — the server
/// refuses more than ₹1,00,000 in one payment.
class TopupLimits {
  final int min;
  final int max;
  const TopupLimits(this.min, this.max);
  static const fallback = TopupLimits(10, 100000);

  static int? _int(dynamic v) => v is num ? v.round() : int.tryParse('${v ?? ''}');

  factory TopupLimits.fromConfig(Map<String, dynamic>? cfg) {
    final w = cfg?['wallet'];
    final mn = _int(w is Map ? w['minTopup'] : null) ?? _int(cfg?['walletMinTopup']);
    final mx = _int(w is Map ? w['maxTopup'] : null) ?? _int(cfg?['walletMaxTopup']);
    var lo = (mn != null && mn > 0) ? mn : fallback.min;
    // Never above what the server accepts.
    var hi = (mx != null && mx > 0 && mx <= fallback.max) ? mx : fallback.max;
    if (lo > hi) lo = fallback.min;
    if (lo > hi) hi = fallback.max;
    return TopupLimits(lo, hi);
  }

  String get hint => 'Min ₹{min} · Max ₹{max}'.trf({'min': min, 'max': max});

  /// Null when [text] is a whole-rupee amount within bounds, else why not.
  String? check(String text) {
    final t = text.trim();
    if (t.isEmpty) return 'Enter an amount'.tr;
    final v = int.tryParse(t);
    if (v == null || v <= 0) return 'Enter a valid amount'.tr;
    if (v < min) return 'Minimum top-up is ₹{n}'.trf({'n': min});
    if (v > max) return 'Maximum top-up is ₹{n}'.trf({'n': max});
    return null;
  }
}

/// The wallet's history tabs (Rapido-style): everything, money added, money
/// spent, refunds — and referral rewards, when there are any.
enum WalletFilter { all, added, spent, refunds, referral }

/// The tab a wallet row belongs to besides All, read from the row's `type`
/// and `source` (GET /wallet): a recharge credit is Added; every debit — ride
/// payments, cancellation fees, a deduction by Gora — is Spent; a refund
/// credit is Refunds; a Refer & Earn credit is Referral. Anything else (a
/// parcel's cash-on-delivery or an adjustment by Gora paid in) is under All
/// only. Null for those.
WalletFilter? walletFilterOf(Map t) {
  if (t['type'] != 'credit') return WalletFilter.spent;
  return switch ((t['source'] ?? '').toString()) {
    'recharge' => WalletFilter.added,
    'refund' => WalletFilter.refunds,
    'referral' => WalletFilter.referral,
    _ => null,
  };
}

/// Whether row [t] shows under [f].
bool walletRowShown(WalletFilter f, Map t) => f == WalletFilter.all || walletFilterOf(t) == f;

/// A tab's label.
String walletFilterLabel(WalletFilter f) => switch (f) {
      WalletFilter.all => 'All'.tr,
      WalletFilter.added => 'Added'.tr,
      WalletFilter.spent => 'Spent'.tr,
      WalletFilter.refunds => 'Refunds'.tr,
      WalletFilter.referral => walletSourceChip('referral'),
    };

/// A tab's key name (`wallet-filter-<name>`).
String walletFilterKey(WalletFilter f) => switch (f) {
      WalletFilter.all => 'all',
      WalletFilter.added => 'added',
      WalletFilter.spent => 'spent',
      WalletFilter.refunds => 'refund',
      WalletFilter.referral => 'referral',
    };

/// The amounts offered as one-tap top-ups on the wallet page.
const kWalletQuickAmounts = [100, 200, 500, 1000];

/// The icon that says what a wallet row was.
IconData walletRowIcon(String source, bool credit) => switch (source) {
      'recharge' => Icons.add_card_rounded,
      'ride' => Icons.local_taxi_rounded,
      'refund' => Icons.replay_rounded,
      'referral' => Icons.card_giftcard_rounded,
      'cashback' => Icons.savings_rounded,
      'cancellation_fee' => Icons.event_busy_rounded,
      'cod' => Icons.inventory_2_rounded,
      'admin' => Icons.tune_rounded,
      _ => credit ? Icons.south_west_rounded : Icons.north_east_rounded,
    };

/// "How the Gora wallet works" (English; shown through .tr).
const kWalletFaqs = [
  (
    'How do I add money?',
    'Tap Add Money or one of the quick amounts, choose UPI, card, net banking or a wallet, and pay. '
        'The money shows in your balance as soon as the payment is confirmed.',
  ),
  (
    'How do I pay with my wallet?',
    'Choose Wallet as the payment method when you book. For most trips the fare is taken from your balance '
        'when the trip ends.',
  ),
  (
    'How do refunds work?',
    'When a trip you paid for is cancelled, or you paid more than the fare, the money comes back to your '
        'Gora wallet. You will find it under Refunds.',
  ),
  (
    'Paid, but the money is not in your wallet?',
    'Pull down on this page to refresh. If it is still missing after a few minutes, raise a ticket in '
        'Help & Support with the payment details.',
  ),
];

class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});
  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> {
  // Null until the server has answered once: a failed load never shows ₹0.
  num? _balance;
  List<Map<String, dynamic>> _txns = [];
  bool _loading = true;
  String? _error;
  WalletFilter _filter = WalletFilter.all;
  int _seq = 0;
  TopupLimits _limits = TopupLimits.fallback;
  final _customAmount = TextEditingController();
  String? _customError;

  @override
  void initState() {
    super.initState();
    _load();
    ApiService.getAppConfig().then((c) {
      if (mounted) setState(() => _limits = TopupLimits.fromConfig(c));
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _customAmount.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    if (mounted) setState(() { _loading = true; _error = null; });
    String? error;
    Map<String, dynamic>? r;
    try {
      r = await ApiService.getWallet();
      if (r['error'] != null || r['balance'] is! num) {
        error = loadFailureMessage(classifyResponse(r), what: 'your wallet');
        r = null;
      }
    } catch (e) {
      error = loadFailureMessage(classifyFailure(e), what: 'your wallet');
    }
    if (!mounted || seq != _seq) return;
    final ok = r;
    setState(() {
      _loading = false;
      _error = error;
      if (ok != null) {
        _balance = ok['balance'] as num;
        _txns = ((ok['transactions'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        // The referral tab is there only while there are referral rows.
        if (_filter == WalletFilter.referral && !_hasReferral) _filter = WalletFilter.all;
      }
    });
  }

  bool get _hasReferral => _txns.any((t) => walletFilterOf(t) == WalletFilter.referral);

  String _fmtDate(String? iso) {
    if (iso == null) return '';
    final d = DateTime.tryParse(iso)?.toLocal();
    if (d == null) return '';
    const m = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    final h = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
    return '${d.day} ${m[d.month - 1].tr}, $h:${d.minute.toString().padLeft(2, '0')} ${d.hour >= 12 ? 'PM' : 'AM'}';
  }

  /// Opens Add Money; [quick] starts it with that amount chosen.
  Future<void> _openAddMoney({int? quick}) async {
    final added = await showAddMoneySheet(context, quickAmount: quick);
    if (added && mounted) {
      _customAmount.clear();
      _load();
    }
  }

  void _addCustom() {
    final problem = _limits.check(_customAmount.text);
    setState(() => _customError = problem);
    if (problem != null) return;
    FocusScope.of(context).unfocus();
    _openAddMoney(quick: int.parse(_customAmount.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final failedFirst = _balance == null && _error != null && !_loading;
    final tabs = [
      WalletFilter.all, WalletFilter.added, WalletFilter.spent, WalletFilter.refunds,
      if (_hasReferral) WalletFilter.referral,
    ];
    final shown = _txns.where((t) => walletRowShown(_filter, t)).toList();
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        title: Text('My Wallet'.tr, style: Premium.title(context, size: 20)),
        elevation: 0, centerTitle: false,
        backgroundColor: Premium.page(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
          if (failedFirst)
            _errorCard(_error!)
          else ...[
            _balanceCard(),
            if (_error != null) _staleBanner(_error!),
            if (_balance != null) _customAmountRow(),
          ],
          if (!failedFirst) ...[
            Padding(padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(child: Text('Transactions'.tr, style: Premium.title(context, size: 18))),
                if (_txns.isNotEmpty)
                  Text(_txns.length == 1 ? '1 entry'.tr : '{n} entries'.trf({'n': _txns.length}),
                      style: Premium.label(context, size: 12)),
              ])),
            if (_txns.isNotEmpty)
              // Wrapped, not scrolled sideways: every tab stays in sight on a
              // narrow phone (Referral rewards included).
              Padding(
                key: const ValueKey('wallet-tabs'),
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Wrap(spacing: 8, runSpacing: 8, children: [for (final f in tabs) _tab(f)]),
              ),
            if (_loading && _balance == null)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            else if (shown.isEmpty)
              _empty()
            else
              PremiumCard(
                key: const ValueKey('wallet-history'),
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(children: [
                  for (var i = 0; i < shown.length; i++) ...[
                    if (i > 0) Divider(height: 1, indent: 72, endIndent: 16, color: Premium.hairline(context)),
                    _txnTile(shown[i]),
                  ],
                ]),
              ),
            _faq(),
          ],
          const SizedBox(height: 20),
        ]),
      ),
    );
  }

  Widget _tab(WalletFilter f) {
    final on = _filter == f;
    final accent = Premium.accent(context);
    // Selected: filled with the brand blue (white text; navy text on the
    // lighter blue of the dark theme).
    return Material(
      color: on ? accent : Premium.card(context),
      shape: StadiumBorder(side: BorderSide(color: on ? accent : Premium.hairline(context))),
      child: InkWell(
        key: ValueKey('wallet-filter-${walletFilterKey(f)}'),
        customBorder: const StadiumBorder(),
        onTap: () => setState(() => _filter = f),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(walletFilterLabel(f),
              style: Premium.body(context, size: 13, weight: FontWeight.w700,
                  color: on ? (Theme.of(context).brightness == Brightness.dark ? AppTheme.darkBg : Colors.white) : null)),
        ),
      ),
    );
  }

  /// Nothing to show: no history at all, or none of this kind yet.
  Widget _empty() {
    final title = _txns.isEmpty
        ? 'No transactions yet'.tr
        : switch (_filter) {
            WalletFilter.added => 'No money added yet'.tr,
            WalletFilter.spent => 'No payments yet'.tr,
            WalletFilter.refunds => 'No refunds yet'.tr,
            _ => 'No transactions of this kind'.tr,
          };
    final icon = switch (_filter) {
      WalletFilter.added => Icons.add_card_rounded,
      WalletFilter.spent => Icons.local_taxi_rounded,
      WalletFilter.refunds => Icons.replay_rounded,
      _ => Icons.receipt_long_rounded,
    };
    return PremiumCard(
      key: const ValueKey('wallet-empty'),
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 20),
      child: Center(child: Column(children: [
        PremiumIcon(icon, size: 56),
        const SizedBox(height: 14),
        Text(title, textAlign: TextAlign.center, style: Premium.body(context, size: 15, weight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text('Money added, ride payments and refunds show here'.tr, textAlign: TextAlign.center,
            style: Premium.label(context)),
      ])),
    );
  }

  /// One-tap top-ups on the balance card: +₹100 … +₹1000 (those within the
  /// top-up limits), in one row on any phone. Each opens Add Money with that
  /// amount chosen.
  Widget _quickChips() {
    final quick = kWalletQuickAmounts.where((a) => a >= _limits.min && a <= _limits.max).toList();
    if (quick.isEmpty) return const SizedBox.shrink();
    return Row(key: const ValueKey('wallet-quick-add'), children: [
      for (var i = 0; i < quick.length; i++) ...[
        if (i > 0) const SizedBox(width: 6),
        Expanded(
          child: Material(
            color: Colors.white.withValues(alpha: 0.16),
            shape: StadiumBorder(side: BorderSide(color: Colors.white.withValues(alpha: 0.35))),
            child: InkWell(
              key: ValueKey('wallet-quick-${quick[i]}'),
              customBorder: const StadiumBorder(),
              onTap: () => _openAddMoney(quick: quick[i]),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('+₹${quick[i]}',
                        style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w800)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ]);
  }

  /// Any other amount, right under the balance card: checked against the
  /// top-up limits, then Add Money opens with it.
  Widget _customAmountRow() {
    final accent = Premium.accent(context);
    return Padding(
      key: const ValueKey('wallet-custom-amount'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: TextField(
            key: const ValueKey('wallet-quick-custom'),
            controller: _customAmount,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _addCustom(),
            onChanged: (_) {
              if (_customError != null) setState(() => _customError = null);
            },
            decoration: InputDecoration(
              hintText: 'Enter custom amount'.tr,
              errorText: _customError,
              errorMaxLines: 2,
              isDense: true,
              filled: true,
              fillColor: Premium.card(context),
              prefixIcon: const Icon(Icons.currency_rupee, size: 18),
              prefixIconConstraints: const BoxConstraints(minWidth: 36),
              contentPadding: const EdgeInsets.symmetric(vertical: 13, horizontal: 8),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Premium.hairline(context))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Premium.hairline(context))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: accent, width: 1.4)),
            ),
          ),
        ),
        const SizedBox(width: 10),
        ElevatedButton(
          key: const ValueKey('wallet-quick-go'),
          onPressed: _addCustom,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.primaryBlue, foregroundColor: Colors.white,
            minimumSize: const Size(0, 46), padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)), elevation: 0,
          ),
          child: Text('Proceed'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ]),
    );
  }

  /// "How the Gora wallet works": a few questions riders ask.
  Widget _faq() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          child: Text('How the Gora wallet works'.tr, style: Premium.title(context, size: 18)),
        ),
        PremiumCard(
          key: const ValueKey('wallet-faq'),
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Theme(
            // No ExpansionTile borders inside the card.
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: Column(children: [
              for (var i = 0; i < kWalletFaqs.length; i++)
                ExpansionTile(
                  key: ValueKey('wallet-faq-$i'),
                  title: Text(kWalletFaqs[i].$1.tr, style: Premium.body(context, size: 14.5, weight: FontWeight.w700)),
                  iconColor: Premium.accent(context),
                  collapsedIconColor: Premium.muted(context),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                      child: Text(kWalletFaqs[i].$2.tr, style: Premium.label(context, size: 13.5)),
                    ),
                  ],
                ),
            ]),
          ),
        ),
      ]);

  Widget _balanceCard() => PremiumHeaderCard(
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(12)),
          child: const Icon(Icons.account_balance_wallet_rounded, color: Colors.white, size: 20),
        ),
        const SizedBox(width: 10),
        Text('GORA WALLET'.tr, style: Premium.overline(context, color: Colors.white70)),
      ]),
      const SizedBox(height: 20),
      Text('Available Balance'.tr, style: const TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      _balance == null
          ? const SizedBox(height: 44, child: Align(alignment: Alignment.centerLeft, child: SizedBox(width: 26, height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.6, valueColor: AlwaysStoppedAnimation(Colors.white)))))
          : FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(walletMoney(_balance!), key: const ValueKey('wallet-balance'),
                  style: Premium.figure(context, size: 40, color: Colors.white)),
            ),
      const SizedBox(height: 6),
      Text('Use it to pay for rides, rentals and parcels'.tr, style: const TextStyle(color: Colors.white60, fontSize: 12)),
      if (_balance != null) ...[
        const SizedBox(height: 16),
        _quickChips(),
      ],
      const SizedBox(height: 14),
      SizedBox(width: double.infinity, child: ElevatedButton.icon(
        key: const ValueKey('wallet-add-money'),
        onPressed: _balance == null ? null : () => _openAddMoney(),
        icon: const Icon(Icons.add_rounded, size: 20),
        label: Text('Add Money'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.white, foregroundColor: AppTheme.primaryBlue,
          disabledBackgroundColor: Colors.white.withValues(alpha: 0.4),
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)), elevation: 0,
        ),
      )),
    ]),
  );

  /// The first load failed: say so, never a ₹0 balance.
  Widget _errorCard(String msg) => Padding(
    key: const ValueKey('wallet-error'),
    padding: const EdgeInsets.fromLTRB(24, 60, 24, 24),
    child: Column(children: [
      Icon(Icons.cloud_off_rounded, size: 56, color: Premium.muted(context)),
      const SizedBox(height: 14),
      Text("Couldn't load your wallet".tr, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6),
      Text(msg, textAlign: TextAlign.center, style: TextStyle(color: Premium.muted(context))),
      const SizedBox(height: 18),
      ElevatedButton.icon(
        key: const ValueKey('wallet-retry'),
        onPressed: _load,
        icon: const Icon(Icons.refresh),
        label: Text('Retry'.tr),
      ),
    ]),
  );

  /// A refresh failed but an earlier answer is on screen.
  Widget _staleBanner(String msg) => Container(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
    decoration: BoxDecoration(color: Premium.tint(context, Colors.orange), borderRadius: BorderRadius.circular(10)),
    child: Row(children: [
      const Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 20),
      const SizedBox(width: 8),
      Expanded(child: Text(msg, style: Premium.body(context, size: 12.5, weight: FontWeight.w500))),
      TextButton(onPressed: _load, child: Text('Retry'.tr)),
    ]),
  );

  Widget _txnTile(Map<String, dynamic> t) {
    final isCredit = t['type'] == 'credit';
    final source = (t['source'] ?? '').toString();
    final note = (t['note'] ?? '').toString().trim();
    final amount = (t['amount'] as num?) ?? 0;
    final after = t['balanceAfter'];
    final label = walletSourceLabel(source);
    // The row's own note first ("Cancelled ride to Station Rd"); without one,
    // a cancellation fee or referral reward says what it is rather than just
    // "Debited" / "Credited".
    final labelIsTitle = note.isEmpty && (source == 'cancellation_fee' || source == 'referral');
    final title = note.isNotEmpty ? note : labelIsTitle ? label : (isCredit ? 'Credited'.tr : 'Debited'.tr);
    final tone = isCredit ? const Color(0xFF16A34A) : const Color(0xFFDC2626);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Stack(clipBehavior: Clip.none, children: [
        PremiumIcon(walletRowIcon(source, isCredit), color: tone, size: 42),
        // In or out at a glance, whatever the source icon.
        Positioned(
          right: -3,
          bottom: -3,
          child: Container(
            padding: const EdgeInsets.all(1.5),
            decoration: BoxDecoration(color: Premium.card(context), shape: BoxShape.circle),
            child: Icon(isCredit ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded, size: 12, color: tone),
          ),
        ),
      ]),
      title: Text(title,
          maxLines: 1, overflow: TextOverflow.ellipsis, style: Premium.body(context, size: 14.5, weight: FontWeight.w700)),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          [if (!labelIsTitle) label, _fmtDate(t['createdAt']?.toString())].where((s) => s.isNotEmpty).join(' • '),
          style: Premium.label(context, size: 12),
        ),
      ),
      // At most ~a third of a narrow row, shrunk to fit rather than leaving
      // the title a sliver (a long Hindi "balance" squeezed it to nothing).
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 108),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${isCredit ? '+' : '-'}${walletMoney(amount)}',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15.5, letterSpacing: -0.2, color: tone)),
            if (after is num)
              Text('Bal {amount}'.trf({'amount': walletMoney(after)}), style: Premium.label(context, size: 11.5)),
          ]),
        ),
      ),
    );
  }
}

/// Opens the Add Money sheet; true when money was added (the server credited
/// it after verifying the payment). [initialAmount] pre-fills the amount, e.g.
/// what a booking is short by.
///
/// [quickAmount]: an amount the rider already picked on the wallet page
/// (+₹500, or typed): the sheet opens with it chosen, ready to pay.
Future<bool> showAddMoneySheet(BuildContext context, {int? initialAmount, int? quickAmount}) async {
  final added = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Premium.card(context),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => AddMoneySheet(initialAmount: initialAmount, quickAmount: quickAmount),
  );
  return added == true;
}

/// A way to pay for a top-up. [key] is Razorpay's method name; the checkout
/// opens with it first (PaymentService.checkoutOptions). [label] and [hint]
/// are English; the sheet shows them in the app's language.
class TopupMethod {
  final String key;
  final String label;
  final String hint;
  final IconData icon;
  const TopupMethod(this.key, this.label, this.hint, this.icon);
}

const kTopupMethods = <TopupMethod>[
  TopupMethod('upi', 'UPI', 'GPay, PhonePe, Paytm or any UPI app', Icons.qr_code_2_rounded),
  TopupMethod('card', 'Debit / Credit card', 'Visa, Mastercard, RuPay', Icons.credit_card_rounded),
  TopupMethod('netbanking', 'Net banking', 'All major banks', Icons.account_balance_rounded),
  TopupMethod('wallet', 'Wallets', 'Mobile wallets', Icons.account_balance_wallet_outlined),
];

/// Whether online payment (Razorpay) can take a top-up right now.
enum TopupGateway { checking, on, off, unknown }

class AddMoneySheet extends StatefulWidget {
  final int? initialAmount;
  /// Chosen on the wallet page: one of the preset amounts is selected as a
  /// chip, any other goes in the amount field.
  final int? quickAmount;
  const AddMoneySheet({super.key, this.initialAmount, this.quickAmount});
  @override
  State<AddMoneySheet> createState() => _AddMoneySheetState();
}

class _AddMoneySheetState extends State<AddMoneySheet> {
  String? _selectedAmount;
  final _customAmountController = TextEditingController();
  bool _busy = false;
  final amounts = ['100', '200', '500', '1000', '2000'];
  TopupLimits _limits = TopupLimits.fallback;
  String? _fieldError;
  TopupGateway _gateway = TopupGateway.checking;
  String _method = kTopupMethods.first.key;
  // A top-up Razorpay may have taken is being confirmed with Gora
  // (PaymentService.walletTopUpWait). Add stays off until the wallet has it,
  // Gora settles it, or PaymentService.walletConfirmTimeout passes: it used
  // to come back at once under "please do not pay again", and a second tap
  // paid twice. Also when this sheet is closed and opened again.
  bool _confirming = false;
  Timer? _confirmTimer;
  bool _checkingConfirm = false;

  @override
  void initState() {
    super.initState();
    if (PaymentService.walletTopUpWait != null) {
      _confirming = true;
      _startConfirmTimer();
      _checkConfirm();
    }
    final q = widget.quickAmount;
    if (q != null && q > 0) {
      if (amounts.contains('$q')) {
        _selectedAmount = '$q';
      } else {
        _customAmountController.text = '$q';
      }
    }
    _suggest();
    ApiService.getAppConfig().then((c) {
      if (mounted) setState(() { _limits = TopupLimits.fromConfig(c); _suggest(); });
    }).catchError((_) {});
    _checkGateway();
  }

  /// Pre-fills [AddMoneySheet.initialAmount] (what a booking is short by),
  /// raised to the minimum top-up and capped at the maximum. Leaves an amount
  /// the rider has typed alone.
  void _suggest() {
    final a = widget.initialAmount;
    if (a == null || a <= 0) return;
    final text = _customAmountController.text.trim();
    final prev = int.tryParse(text);
    if (text.isNotEmpty && prev != a && prev != _suggested) return;
    final v = a < _limits.min ? _limits.min : (a > _limits.max ? _limits.max : a);
    _suggested = v;
    _customAmountController.text = '$v';
  }

  int? _suggested;

  /// Asks the server whether online payment is set up: Razorpay on and a
  /// key. An answer that never came (offline, a 502) is "unknown", not "off".
  Future<TopupGateway> _checkGateway() async {
    // (Already "checking" on the first call, from initState.)
    if (mounted && _gateway != TopupGateway.checking) setState(() => _gateway = TopupGateway.checking);
    TopupGateway g;
    try {
      final res = await ApiService.get('/payment/config');
      final rzp = res['razorpay'];
      if (res['error'] != null || rzp is! Map) {
        g = TopupGateway.unknown;
      } else {
        g = rzp['enabled'] == true && '${rzp['keyId'] ?? ''}'.trim().isNotEmpty ? TopupGateway.on : TopupGateway.off;
      }
    } catch (_) {
      g = TopupGateway.unknown;
    }
    if (mounted) setState(() => _gateway = g);
    return g;
  }

  @override
  void dispose() {
    _confirmTimer?.cancel();
    _customAmountController.dispose();
    super.dispose();
  }

  void _startConfirmTimer() {
    _confirmTimer?.cancel();
    _confirmTimer = Timer.periodic(PaymentService.walletConfirmEvery, (_) => _checkConfirm());
  }

  /// One look at the top-up being confirmed ([PaymentService.checkWalletTopUp]).
  Future<void> _checkConfirm() async {
    if (_checkingConfirm || !mounted) return;
    _checkingConfirm = true;
    final amount = PaymentService.walletTopUpWait?.amount;
    try {
      final c = await PaymentService.checkWalletTopUp();
      if (!mounted || c == WalletTopUpCheck.waiting) return;
      _confirmTimer?.cancel();
      _confirmTimer = null;
      final messenger = ScaffoldMessenger.of(context);
      if (c == WalletTopUpCheck.credited) {
        messenger.showSnackBar(SnackBar(content: Text('₹{n} added to wallet'.trf({'n': amount is num ? amount.round() : ''}))));
        Navigator.pop(context, true);
        return;
      }
      setState(() => _confirming = false);
      if (c == WalletTopUpCheck.failed) {
        messenger.showSnackBar(SnackBar(content: Text('Payment could not be confirmed'.tr)));
      } else if (c == WalletTopUpCheck.timedOut) {
        // Not settled yet: the kept proof is still sent again later.
        messenger.showSnackBar(SnackBar(content: Text(checkoutFailureMessage(CheckoutFailure.unknown))));
      }
    } finally {
      _checkingConfirm = false;
    }
  }

  String get _amountText => _customAmountController.text.trim().isNotEmpty
      ? _customAmountController.text.trim()
      : (_selectedAmount ?? '');

  static String get _offMessage => ('Online payment isn’t set up yet, so money can’t be added to the wallet right now. '
      'You can still pay for rides in cash.').tr;

  Future<void> _add() async {
    if (_confirming) return;
    final problem = _limits.check(_amountText);
    if (problem != null) {
      setState(() => _fieldError = problem);
      return;
    }
    final amt = int.parse(_amountText.trim());
    final messenger = ScaffoldMessenger.of(context);
    setState(() { _busy = true; _fieldError = null; });
    try {
      // Not known yet (or the last check failed): ask once more.
      final gateway = _gateway == TopupGateway.on ? TopupGateway.on : await _checkGateway();
      if (!mounted) return;
      if (gateway != TopupGateway.on) {
        // No gateway: there is no other way to add money. The old fallback
        // credited the wallet with no payment at all (POST /wallet, now 410).
        setState(() => _busy = false);
        messenger.showSnackBar(SnackBar(content: Text(gateway == TopupGateway.off
            ? _offMessage
            : 'Couldn’t reach Gora to start the payment. Check your connection and try again.'.tr)));
        return;
      }

      // Real payment via Razorpay — the server credits the wallet only after
      // it has verified the payment.
      final user = context.read<UserProvider>().user;
      final res = await PaymentService.topUpWallet(
        amount: amt,
        contact: user?['phone']?.toString(),
        email: user?['email']?.toString(),
        method: _method,
      );
      if (!mounted) return;
      if (res.success) {
        messenger.showSnackBar(SnackBar(content: Text('₹{n} added to wallet'.trf({'n': amt}))));
        Navigator.pop(context, true);
      } else if (res.confirming) {
        // Razorpay may have it: no second payment until Gora says.
        setState(() { _busy = false; _confirming = true; });
        _startConfirmTimer();
        messenger.showSnackBar(SnackBar(content: Text(res.error?.tr ?? PaymentService.confirmingLater.tr)));
      } else {
        setState(() => _busy = false);
        messenger.showSnackBar(SnackBar(content: Text(res.error?.tr ?? 'Payment failed'.tr)));
      }
    } catch (_) {
      if (mounted) { setState(() => _busy = false); messenger.showSnackBar(SnackBar(content: Text('Failed to add money'.tr))); }
    }
  }

  Widget _notice({required Key key, required IconData icon, required String title, required String body, VoidCallback? onRetry}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: key,
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
      decoration: BoxDecoration(
        color: Premium.tint(context, Colors.orange),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: Colors.orange[800], size: 22),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Premium.body(context, size: 14, weight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(body, style: Premium.label(context, size: 12.5)),
        ])),
        if (onRetry != null)
          TextButton(onPressed: onRetry, style: TextButton.styleFrom(foregroundColor: scheme.primary), child: Text('Retry'.tr)),
      ]),
    );
  }

  Widget _methodTile(TopupMethod m) {
    final selected = _method == m.key;
    final accent = Premium.accent(context);
    return Material(
      color: selected ? Premium.tint(context, accent) : Premium.card(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? accent : Premium.hairline(context), width: selected ? 1.6 : 1),
      ),
      child: InkWell(
        key: ValueKey('topup-method-${m.key}'),
        borderRadius: BorderRadius.circular(12),
        onTap: _busy ? null : () => setState(() => _method = m.key),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Row(children: [
            Icon(m.icon, color: selected ? accent : Premium.muted(context), size: 24),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m.label.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: Premium.body(context, size: 14, weight: FontWeight.w700)),
              Text(m.hint.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: Premium.label(context, size: 11.5)),
            ])),
            Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: selected ? accent : Premium.muted(context), size: 20),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final valid = _limits.check(_amountText) == null;
    final chosen = _amountText.isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Add Money to Wallet'.tr, style: Premium.title(context, size: 20))),
            IconButton(tooltip: 'Close'.tr, onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
          ]),
          const SizedBox(height: 16),
          Text('SELECT AMOUNT'.tr, style: Premium.overline(context)),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: amounts.where((a) {
            final v = int.parse(a);
            return v >= _limits.min && v <= _limits.max;
          }).map((amt) {
            final isSelected = _selectedAmount == amt;
            return GestureDetector(
              onTap: () => setState(() { _selectedAmount = amt; _customAmountController.clear(); _fieldError = null; }),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                decoration: BoxDecoration(
                  color: isSelected ? AppTheme.primaryBlue : Premium.card(context),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: isSelected ? AppTheme.primaryBlue : Premium.hairline(context)),
                ),
                child: Text('₹$amt', style: TextStyle(color: isSelected ? Colors.white : scheme.onSurface, fontWeight: FontWeight.w600)),
              ),
            );
          }).toList()),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('wallet-topup-amount'),
            controller: _customAmountController,
            keyboardType: TextInputType.number,
            // Whole rupees only: no "1e3", "-50", "10.5" or pasted spaces.
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            decoration: InputDecoration(
              hintText: 'Enter custom amount'.tr,
              helperText: _limits.hint,
              errorText: _fieldError,
              prefixIcon: const Icon(Icons.currency_rupee, size: 18),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onChanged: (val) => setState(() {
              if (val.isNotEmpty) _selectedAmount = null;
              _fieldError = null;
            }),
          ),
          const SizedBox(height: 18),
          // How to pay: shown once an amount is chosen and online payment is on.
          if (_gateway == TopupGateway.checking)
            Row(key: const ValueKey('topup-gateway-checking'), children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              // Expanded: the label wraps on a narrow phone instead of overflowing.
              Expanded(child: Text('Checking payment options…'.tr, style: Premium.label(context))),
            ])
          else if (_gateway == TopupGateway.off)
            _notice(
              key: const ValueKey('topup-online-off'),
              icon: Icons.info_outline_rounded,
              title: 'Online payment isn’t set up yet'.tr,
              body: 'Money can’t be added to the wallet right now. You can still pay for rides in cash.'.tr,
            )
          else if (_gateway == TopupGateway.unknown)
            _notice(
              key: const ValueKey('topup-online-unknown'),
              icon: Icons.wifi_off_rounded,
              title: 'Couldn’t load payment options'.tr,
              body: 'Check your connection and try again.'.tr,
              onRetry: _busy ? null : _checkGateway,
            )
          else if (chosen) ...[
            Text('PAY USING'.tr, style: Premium.overline(context)),
            const SizedBox(height: 10),
            for (final m in kTopupMethods) ...[
              _methodTile(m),
              const SizedBox(height: 8),
            ],
          ],
          const SizedBox(height: 16),
          if (_confirming) ...[
            Container(
              key: const ValueKey('topup-confirming'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Premium.tint(context, AppTheme.primaryBlue),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2)),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Confirming your payment…'.tr, style: Premium.body(context, size: 14, weight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text(PaymentService.confirmingLater.tr, style: Premium.label(context, size: 12.5)),
                ])),
              ]),
            ),
            const SizedBox(height: 12),
          ],
          ElevatedButton(
            key: const ValueKey('wallet-topup-add'),
            onPressed: _busy || _confirming ? null : _add,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryBlue, minimumSize: const Size(double.infinity, 50),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, valueColor: AlwaysStoppedAnimation(Colors.white)))
              : Text(valid && _gateway == TopupGateway.on ? 'Add ₹{n}'.trf({'n': _amountText.trim()}) : 'Add Money'.tr,
                  style: const TextStyle(fontSize: 16, color: Colors.white)),
          ),
        ]),
      ),
    );
  }
}
