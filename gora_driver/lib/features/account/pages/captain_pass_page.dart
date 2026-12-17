import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/driver_payment_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../wallet/plan_rules.dart';
import '../../wallet/wallet_sync.dart';
import '../../wallet/widgets/plan_rules_notice.dart';

/// The driver's Captain Pass (the server calls it a subscription): plans,
/// the active pass with its expiry and commission, renewal, the expired
/// state and past passes. Paid online (Razorpay) when the gateway is on, or
/// from the wallet — the server accepts both (POST
/// /auth/driver/subscription/buy, with or without the payment fields).
/// Buying while a pass is active adds its days after the current expiry.
class SubscriptionPage extends StatefulWidget {
  static const route = '/subscription';
  const SubscriptionPage({super.key});
  @override
  State<SubscriptionPage> createState() => _SubscriptionPageState();
}

/// The same page under its driver-facing name.
typedef CaptainPassPage = SubscriptionPage;

/// How the driver pays for a pass.
enum PassPayment { online, wallet }

/// Days left on a pass expiring at [expiresAt] (0 when lapsed): a part day
/// counts as a day, so a pass ending tonight reads "1 day left".
int passDaysLeft(DateTime? expiresAt, [DateTime? now]) {
  if (expiresAt == null) return 0;
  final ms = expiresAt.difference(now ?? DateTime.now()).inMilliseconds;
  if (ms <= 0) return 0;
  // A few minutes of slack: the server stamps "now + 1 day" by its clock, and
  // a phone a little behind it read a fresh 1-day pass as "2 days left".
  const slack = 5 * 60 * 1000;
  final days = ((ms - slack) / Duration.millisecondsPerDay).ceil();
  return days < 1 ? 1 : days;
}

/// The state of the driver's pass for the banner on top.
enum PassState { none, active, expiringSoon, expired }

/// How much of the pass is used, 0–1, from when it started to when it ends;
/// null when either is unknown (the card then shows no bar).
double? passUsedFraction(DateTime? startedAt, DateTime? expiresAt, [DateTime? now]) {
  if (startedAt == null || expiresAt == null) return null;
  final total = expiresAt.difference(startedAt).inMinutes;
  if (total <= 0) return null;
  final done = (now ?? DateTime.now()).toUtc().difference(startedAt.toUtc()).inMinutes;
  return (done / total).clamp(0.0, 1.0).toDouble();
}

/// [current] / [history] as GET /auth/driver/subscription returns them.
PassState passStateOf(Map<String, dynamic> current, List<Map<String, dynamic>> history, [DateTime? now]) {
  if (current['active'] == true) {
    final left = passDaysLeft(DateTime.tryParse('${current['expiresAt'] ?? ''}'), now);
    return left <= 2 ? PassState.expiringSoon : PassState.active;
  }
  return history.any((h) => h['status'] == 'expired' || h['status'] == 'active') ? PassState.expired : PassState.none;
}

/// A Captain Pass service key as the driver reads it.
String passServiceName(String s) => switch (s) {
      'rental' => 'Rental'.tr,
      'outstation' => 'Outstation'.tr,
      'delivery' => 'Parcel'.tr,
      'hire_driver' => 'Hire a driver'.tr,
      _ => 'Taxi'.tr,
    };

/// "Taxi, Outstation" for the services a pass applies to.
String passServicesLabel(List<String> services) => services.map(passServiceName).join(', ');

List<String> _strings(Object? v) =>
    ((v as List?) ?? const []).map((e) => '$e'.trim()).where((e) => e.isNotEmpty).toList();

/// The benefits listed on a plan: the admin's own `benefits`, or — when the
/// plan has none — ones made from its fields:
///   "0% commission on Taxi rides" (or "{p}% …"; "all rides" when the plan
///   is for every service), "Valid 7 days", "Keep 100% of your fare" when the
///   commission while active is 0, and "Works on Cab, Prime Sedan" (or every
///   vehicle type).
List<String> passBenefits(Map<String, dynamic> plan) {
  final own = _strings(plan['benefits']);
  if (own.isNotEmpty) return own;
  final comm = (plan['commissionPercentWhileActive'] as num?) ?? 0;
  final days = (plan['durationDays'] as num?)?.toInt() ?? 0;
  final services = _strings(plan['services']);
  final vehicles = _strings(plan['vehicleTypes']);
  final on = services.isEmpty ? 'all rides'.tr : '{list} rides'.trf({'list': passServicesLabel(services)});
  final pct = comm == comm.roundToDouble() ? comm.toStringAsFixed(0) : comm.toString();
  return [
    comm <= 0
        ? '0% commission on {services}'.trf({'services': on})
        : '{p}% commission on {services}'.trf({'p': pct, 'services': on}),
    if (days > 0) days == 1 ? 'Valid 1 day'.tr : 'Valid {n} days'.trf({'n': days}),
    if (comm <= 0) 'Keep 100% of your fare'.tr,
    vehicles.isEmpty ? 'Works on every vehicle type'.tr : 'Works on {list}'.trf({'list': vehicles.join(', ')}),
  ];
}

/// ₹ amounts on the pass page: paise only when there are any (39 → "39",
/// 7.02 → "7.02").
String passMoney(num n) => n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2);

/// What the driver pays for [plan]: the server's `total` (price + the admin's
/// GST), or the price from an older server.
num passTotal(Map<String, dynamic> plan) => (plan['total'] as num?) ?? (plan['price'] as num?) ?? 0;

/// The GST on [plan] (0 = none).
num passGstAmount(Map<String, dynamic> plan) => (plan['gstAmount'] as num?) ?? 0;

/// The terms the driver reads before buying: the admin's own ([own]), or the
/// built-in ones — each true for how passes work here: GST (only when the
/// admin set it), no refund (there is none), what happens without a pass
/// under the admin's modes, the pass's services, its expiry, and renewals
/// starting after the current pass. [city]: the driver's city on servers that
/// bind a pass to the city it is bought in ('' = older server, any city).
List<String> captainPassTerms({required num gstPercent, List<String> own = const [], PlanRules rules = PlanRules.both, String city = ''}) {
  if (own.isNotEmpty) return own;
  return [
    if (gstPercent > 0) 'GST of {p}% is added to the pass price.'.trf({'p': passMoney(gstPercent)}),
    'Once bought, a pass cannot be refunded.'.tr,
    rules.passRequired
        ? 'You get ride requests only while your Captain Pass is active.'.tr
        : 'Without an active pass, the normal commission is taken on every ride.'.tr,
    'A pass works only on the services written on it.'.tr,
    'Every pass has an expiry date and stops working after it.'.tr,
    if (city.isNotEmpty) ...[
      'A pass works only in the city you buy it in ({city}). Changing city ends it — no refund.'.trf({'city': city}),
      'A pass bought while another is active in this city starts after the current one ends.'.tr,
    ] else
      'A pass bought while another is active starts after the current one ends.'.tr,
  ];
}

class _SubscriptionPageState extends State<SubscriptionPage> {
  bool _loading = true;
  String? _loadError;
  String? _busyPlan;
  bool _rzpEnabled = false;
  Map<String, dynamic> _current = {};
  List<Map<String, dynamic>> _plans = [];
  List<Map<String, dynamic>> _history = [];
  num _wallet = 0;
  // The admin's Captain Pass GST % and own terms (GET … captainPass).
  num _gstPercent = 0;
  List<String> _ownTerms = const [];
  /// The driver's city now (servers that bind a pass to its city send it).
  String _zoneName = '';
  StreamSubscription<double>? _walletSub;

  @override
  void initState() {
    super.initState();
    // Money added elsewhere (or a withdrawal) shows on the card at once.
    _walletSub = WalletSync.changes.listen((b) {
      if (mounted) setState(() => _wallet = b);
    });
    _load();
  }

  @override
  void dispose() {
    _walletSub?.cancel();
    super.dispose();
  }

  DriverProvider? get _dp {
    try {
      return Provider.of<DriverProvider>(context, listen: false);
    } catch (_) {
      return null;
    }
  }

  /// The admin's Captain Pass / commission modes (both on when unknown).
  PlanRules get _rules {
    try {
      return Provider.of<DriverProvider>(context).planRules;
    } catch (_) {
      return PlanRules.both;
    }
  }

  Future<void> _load() async {
    setState(() { _loading = true; _loadError = null; });
    // The modes may have changed since the profile was read.
    final dp = _dp;
    if (dp != null) unawaited(dp.refreshProfile());
    try {
      final r = await DriverApiService.getSubscription();
      Map<String, dynamic> cfg = {};
      try { cfg = await DriverApiService.getPaymentConfig(); } catch (_) {}
      if (!mounted) return;
      if (r['error'] != null) {
        setState(() { _loading = false; _loadError = r['error'].toString(); });
        return;
      }
      setState(() {
        _current = (r['current'] as Map?)?.cast<String, dynamic>() ?? {};
        _plans = ((r['plans'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _history = ((r['history'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _wallet = (r['walletBalance'] as num?) ?? 0;
        final cp = (r['captainPass'] as Map?) ?? const {};
        _gstPercent = (cp['gstPercent'] as num?) ?? 0;
        _ownTerms = _strings(cp['terms']);
        _zoneName = (r['zoneName'] ?? '').toString();
        _rzpEnabled = (cfg['razorpay'] is Map) && (cfg['razorpay']['enabled'] == true);
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _loadError = 'Could not load Captain Pass. Check your internet and try again.'.tr; });
    }
  }

  static const _mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  String _fmtDate(dynamic iso, {bool time = false}) {
    final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (d == null) return '—';
    final base = '${d.day} ${_mon[d.month - 1].tr} ${d.year}';
    return time ? '$base, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}' : base;
  }

  bool get _active => _current['active'] == true;
  /// The active pass works in the driver's city now. A pass works only in the
  /// city it was bought in; older servers do not say, and it worked anywhere.
  bool get _validHere => _current['validHere'] != false;
  /// Active here: a new pass is added after it. Active in another city: a new
  /// pass starts now and that one ends (no refund).
  bool get _activeHere => _active && _validHere;
  String get _passCity => (_current['zoneName'] ?? '').toString();
  String get _cityNote =>
      'A pass works only in the city you buy it in ({city}). Changing city ends it — no refund.'.trf({'city': _zoneName});
  List<String> get _terms => captainPassTerms(gstPercent: _gstPercent, own: _ownTerms, rules: _rules, city: _zoneName);
  /// The services the active pass applies to ([] = all).
  List<String> get _passServices => ((_current['services'] as List?) ?? const []).map((e) => '$e').toList();
  DateTime? get _expiresAt => DateTime.tryParse('${_current['expiresAt'] ?? ''}');

  Future<void> _buy(Map<String, dynamic> plan) async {
    final price = (plan['price'] as num?) ?? 0;
    final gst = passGstAmount(plan);
    final total = passTotal(plan);
    final days = (plan['durationDays'] as num?)?.toInt() ?? 0;
    final canWallet = _wallet >= total;
    // The city rule is the notice right above them: not twice.
    final terms = _terms.where((t) => t != _cityNote).toList();
    final pay = await showModalBottomSheet<PassPayment>(
      context: context,
      backgroundColor: Cap.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const CapSheetHandle(),
            const SizedBox(height: 14),
            Text('{name} · ₹{price}'.trf({'name': plan['name'] ?? 'Captain Pass'.tr, 'price': price.toStringAsFixed(0)}),
                style: Cap.title(size: 19)),
            const SizedBox(height: 4),
            Text(_activeHere
                    ? 'Adds {d} days after your current pass ends ({date}).'.trf({'d': days, 'date': _fmtDate(_current['expiresAt'])})
                    : _active && _passCity.isNotEmpty
                        ? (days == 1
                            ? 'Starts now and is valid for 1 day. Your {city} pass ends now — no refund.'.trf({'city': _passCity})
                            : 'Starts now and is valid for {d} days. Your {city} pass ends now — no refund.'.trf({'d': days, 'city': _passCity}))
                        : (days == 1 ? 'Starts now and is valid for 1 day.'.tr : 'Starts now and is valid for {d} days.'.trf({'d': days})),
                key: const ValueKey('pass_sheet_when'),
                style: Cap.caption(size: 13)),
            if (_zoneName.isNotEmpty) ...[
              const SizedBox(height: 10),
              _notice(
                key: 'pass_sheet_city',
                color: AppColors.orange,
                icon: Icons.location_city_rounded,
                text: _cityNote,
              ),
            ],
            const SizedBox(height: 14),
            _termsBox(terms, key: 'pass_sheet_terms', compact: true),
            const SizedBox(height: 12),
            // What is paid: the price, and the GST on top when the admin set one.
            Container(
              key: const ValueKey('pass_pay_total'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(12)),
              child: Text(
                gst > 0
                    ? 'Pay ₹{price} + ₹{gst} ({p}% GST) = ₹{total}'.trf({
                        'price': passMoney(price), 'gst': passMoney(gst),
                        'p': passMoney((plan['gstPercent'] as num?) ?? _gstPercent), 'total': passMoney(total)})
                    : 'Pay ₹{total}'.trf({'total': passMoney(total)}),
                style: Cap.body(size: 15, weight: FontWeight.w900),
              ),
            ),
            const SizedBox(height: 14),
            if (_rzpEnabled)
              _payOption(c, key: 'pass_pay_online', icon: Icons.credit_card_rounded,
                  title: 'Pay online'.tr, sub: 'UPI, card or net banking'.tr, value: PassPayment.online),
            _payOption(c, key: 'pass_pay_wallet', icon: Icons.account_balance_wallet_rounded,
                title: 'Pay from wallet'.tr,
                sub: canWallet
                    ? 'Balance ₹{b} — ₹{p} will be deducted'.trf({'b': _wallet.toStringAsFixed(0), 'p': passMoney(total)})
                    : 'Balance ₹{b} — not enough, add money first'.trf({'b': _wallet.toStringAsFixed(0)}),
                value: canWallet ? PassPayment.wallet : null),
            const SizedBox(height: 4),
            TextButton(onPressed: () => Navigator.pop(c), child: Text('Cancel'.tr)),
          ]),
        ),
      ),
    );
    if (pay == null || !mounted) return;
    setState(() => _busyPlan = plan['_id']?.toString());
    final planId = plan['_id'].toString();
    Map<String, dynamic> r;
    try {
      if (pay == PassPayment.online) {
        String? phone;
        try { phone = Provider.of<DriverProvider>(context, listen: false).phone; } catch (_) {}
        r = await DriverPaymentService.paySubscription(planId: planId, contact: phone, expectedTotal: total);
      } else {
        r = await DriverApiService.buySubscription(planId, expectedTotal: total);
      }
    } catch (_) {
      r = {'error': 'Could not reach the server. Check your internet and try again.'.tr};
    }
    if (!mounted) return;
    setState(() => _busyPlan = null);
    // alreadyApplied: this payment had already activated the plan (a retried
    // or duplicate confirm) — a success, not an error.
    if (r['success'] == true || r['alreadyApplied'] == true) {
      final exp = r['expiresAt'];
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(exp != null
            ? 'Captain Pass active till {date}'.trf({'date': _fmtDate(exp)})
            : 'Captain Pass activated!'.tr),
        backgroundColor: AppColors.green,
      ));
      // Paid from the wallet: the new balance everywhere at once.
      final bal = r['walletBalance'];
      if (bal is num) WalletSync.confirmed(bal);
      try { Provider.of<DriverProvider>(context, listen: false).refreshBalance(); } catch (_) {}
      _load();
    } else if (r['code'] == 'PASS_PRICE_CHANGED' || r['code'] == 'PASS_UPDATE_APP') {
      // The price (GST) changed since the page loaded: nothing was taken; show
      // the new price.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('pass_price_changed_snack'),
        content: Text('The pass price has changed. Please check the new price and try again.'.tr),
        backgroundColor: AppColors.orange,
      ));
      _load();
    } else if (r['code'] == 'PASS_OFF') {
      // Switched off by Gora since the page was opened: say so, and show the
      // plans as unavailable.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('pass_off_snack'),
        content: Text('Captain Pass is not available right now.'.tr),
        backgroundColor: AppColors.orange,
      ));
      _load();
    } else {
      final insufficient = r['_status'] == 402;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(insufficient
            ? 'Not enough wallet balance. Add money to your wallet to buy this pass.'.tr
            : (r['error']?.toString() ?? 'Could not buy the pass. Please try again.'.tr)),
        backgroundColor: AppColors.red,
      ));
    }
  }

  Widget _payOption(BuildContext c, {required String key, required IconData icon, required String title, required String sub, PassPayment? value}) {
    final enabled = value != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Opacity(
        opacity: enabled ? 1 : 0.55,
        child: CapTile(
          key: ValueKey(key),
          onTap: enabled ? () => Navigator.pop(c, value) : null,
          child: Row(children: [
            Icon(icon, color: Cap.accent),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: Cap.body(size: 15, weight: FontWeight.w800)),
              Text(sub, style: Cap.caption(size: 12.5)),
            ])),
            Icon(Icons.chevron_right_rounded, color: Cap.muted),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: blueAppBar('Captain Pass'.tr),
    backgroundColor: Cap.tile,
    body: _loading
      ? const AppLoader()
      : _loadError != null
          ? CapEmpty(
              icon: Icons.cloud_off_rounded,
              title: _loadError!,
              action: CapButton(label: 'Retry'.tr, icon: Icons.refresh_rounded, height: 46, onPressed: _load),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                // The admin's modes: a pass needed to go online (A), or the
                // driver's pass paused by Gora (C). The plans are right below,
                // so no buy button here.
                PlanRulesNotice(rules: _rules, passActive: _activeHere, showBuy: false, padding: const EdgeInsets.only(bottom: 14)),
                // A driver with a pass sees it first (the current plan card);
                // without one, the pitch and then why they have none.
                if (_active) ...[
                  _statusCard(),
                  const SizedBox(height: 14),
                  _hero(),
                ] else ...[
                  _hero(),
                  if (!_rules.passOff) ...[
                    const SizedBox(height: 14),
                    _why(),
                  ],
                  const SizedBox(height: 14),
                  _statusCard(),
                ],
                const SizedBox(height: 18),
                Text(_activeHere ? 'Renew or extend'.tr : 'Choose your pass'.tr, style: Cap.title(size: 17)),
                const SizedBox(height: 4),
                Text(_activeHere
                        ? 'A new pass starts when your current one ends — you never lose days.'.tr
                        : 'Pay once, pay less commission on every ride while it lasts.'.tr,
                    style: Cap.caption(size: 12.5)),
                const SizedBox(height: 12),
                if (_rules.passOff && _plans.isNotEmpty) ...[
                  _notice(
                    key: 'pass_unavailable',
                    color: Cap.muted,
                    icon: Icons.block_rounded,
                    text: 'Captain Pass is not available right now.'.tr,
                  ),
                  const SizedBox(height: 12),
                ],
                if (_plans.isEmpty)
                  Padding(padding: const EdgeInsets.all(20), child: Center(child: Text('No passes available right now'.tr, style: Cap.caption(size: 13))))
                else
                  ..._plans.map((p) => _planCard(p,
                      isActivePlan: _activeHere && (_current['planId']?.toString() == p['_id']?.toString() ||
                          _current['planName']?.toString() == p['name']?.toString()))),
                if (_plans.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  _termsBox(_terms, key: 'pass_terms'),
                ],
                if (_history.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Text('Your passes'.tr, style: Cap.title(size: 16)),
                  const SizedBox(height: 8),
                  ..._history.map(_historyRow),
                ],
                const SizedBox(height: 20),
              ]),
            ),
  );

  Widget _hero() => CapHeroCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(14)),
              child: const Icon(Icons.workspace_premium_rounded, color: Cap.amber, size: 28),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Captain Pass'.tr, style: Cap.display(size: 22, color: Colors.white)),
              const SizedBox(height: 2),
              Text('Keep more of every fare'.tr, style: const TextStyle(color: Colors.white70, fontSize: 12.5, fontWeight: FontWeight.w600)),
            ])),
          ]),
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              const Icon(Icons.account_balance_wallet_rounded, color: Colors.white, size: 18),
              const SizedBox(width: 8),
              // The label gives way on a narrow phone (320 px, Hindi); the figure never does.
              Expanded(
                child: Text('Wallet balance'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 13)),
              ),
              const SizedBox(width: 8),
              Text('₹${_wallet.toStringAsFixed(0)}', key: const ValueKey('pass_wallet'),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15)),
            ]),
          ),
        ]),
      );

  /// "Why Captain Pass?": three short reasons under the hero.
  Widget _why() {
    Widget row(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(9)),
              child: Icon(icon, size: 16, color: Cap.accent),
            ),
            const SizedBox(width: 10),
            Expanded(child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(text, style: Cap.body(size: 13, weight: FontWeight.w600)),
            )),
          ]),
        );
    return Container(
      key: const ValueKey('pass_why'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Why Captain Pass?'.tr, style: Cap.body(size: 14.5, weight: FontWeight.w900)),
        row(Icons.savings_rounded, 'Pay less — or no — commission on every ride'.tr),
        row(Icons.event_available_rounded, 'One fixed price for the days you choose'.tr),
        row(Icons.autorenew_rounded, 'Renew any time: new days start after your current pass'.tr),
      ]),
    );
  }

  /// Active (with expiry, days left and commission), expiring soon, expired,
  /// or never bought.
  Widget _statusCard() {
    final state = passStateOf(_current, _history);
    switch (state) {
      case PassState.active:
      case PassState.expiringSoon:
        // "Current plan" (redesigned Dec 2026): a membership card — the plan
        // and the days left big, how much of the pass is used, then its
        // validity, rate, services and city. Same facts as before.
        final soon = state == PassState.expiringSoon;
        final left = passDaysLeft(_expiresAt);
        final used = passUsedFraction(DateTime.tryParse('${_current['startedAt'] ?? ''}'), _expiresAt);
        final accent = soon ? AppColors.orange : AppColors.green;
        const onCard = Colors.white;
        return Container(
          key: const ValueKey('pass_active'),
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: soon ? const [Color(0xFF7A2E00), Color(0xFFE8650A)] : const [Color(0xFF071A4D), Color(0xFF0A3CC8)],
            ),
            boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 14, offset: const Offset(0, 6))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.16), shape: BoxShape.circle),
                child: const Icon(Icons.workspace_premium_rounded, color: onCard, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('CURRENT PLAN'.tr, style: const TextStyle(color: Colors.white70, fontSize: 10.5, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                Text('${_current['planName'] ?? 'Captain Pass'.tr}', key: const ValueKey('pass_active_name'),
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: onCard, fontSize: 19, fontWeight: FontWeight.w900)),
              ])),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(soon ? Icons.timelapse_rounded : Icons.verified_rounded, color: accent, size: 14),
                  const SizedBox(width: 4),
                  Text(soon ? 'Ends soon'.tr : 'Active'.tr, style: TextStyle(color: accent, fontSize: 11.5, fontWeight: FontWeight.w900)),
                ]),
              ),
            ]),
            const SizedBox(height: 16),
            Text(left == 1 ? '1 day left'.tr : '{n} days left'.trf({'n': left}),
                key: const ValueKey('pass_days_left'),
                style: const TextStyle(color: onCard, fontSize: 26, fontWeight: FontWeight.w900, height: 1.1)),
            if (used != null) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  key: const ValueKey('pass_progress'),
                  value: 1 - used, minHeight: 6,
                  backgroundColor: Colors.white.withValues(alpha: 0.22),
                  valueColor: const AlwaysStoppedAnimation(onCard),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Expanded(child: _activeStat('Valid till'.tr, _fmtDate(_current['expiresAt'], time: true), onCard: true)),
                Container(width: 1, height: 30, color: Colors.white24),
                const SizedBox(width: 12),
                // Mode C: the pass's rate does not apply while Gora has passes paused.
                Expanded(child: _activeStat('Your commission'.tr,
                    _rules.passOff ? 'Paused (normal rate)'.tr : '${_current['commissionPercent'] ?? 0}%', onCard: true)),
              ]),
            ),
            // A pass limited to some services: say so, or a driver on another
            // service would expect the pass rate and get the normal one.
            if (_passServices.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.local_taxi_rounded, size: 16, color: Colors.white70),
                const SizedBox(width: 6),
                Expanded(child: Text('Only on {list} rides. Other rides pay the normal commission.'.trf({'list': passServicesLabel(_passServices)}),
                    key: const ValueKey('pass_active_services'),
                    style: const TextStyle(color: onCard, fontSize: 12.5, fontWeight: FontWeight.w700))),
              ]),
            ],
            // A pass works only in the city it was bought in.
            if (!_validHere)
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
                child: Text('Not valid in your current city. It works only in {city}.'.trf({'city': _passCity.isNotEmpty ? _passCity : 'its own city'.tr}),
                    key: const ValueKey('pass_not_here'),
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.red)),
              )
            else if (_passCity.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(children: [
                  const Icon(Icons.location_city_rounded, size: 16, color: Colors.white70),
                  const SizedBox(width: 6),
                  Expanded(child: Text('Works only in {city}'.trf({'city': _passCity}),
                      key: const ValueKey('pass_city'), style: const TextStyle(color: onCard, fontSize: 12.5, fontWeight: FontWeight.w700))),
                ]),
              ),
            if (soon) ...[
              const SizedBox(height: 10),
              Text('Your pass ends soon. Renew now to keep paying less commission.'.tr,
                  style: const TextStyle(color: onCard, fontSize: 12.5, fontWeight: FontWeight.w800)),
            ],
          ]),
        );
      case PassState.expired:
        final last = _history.first;
        return _notice(
          key: 'pass_expired',
          color: AppColors.red,
          icon: Icons.event_busy_rounded,
          text: 'Your Captain Pass ({name}) ended on {date}. Normal commission applies now — renew to pay less.'
              // A pass ended early (city changed): the day it ended.
              .trf({'name': last['planName'] ?? '', 'date': _fmtDate(last['endedAt'] ?? last['expiresAt'])}),
        );
      case PassState.none:
        return _notice(
          key: 'pass_none',
          color: AppColors.orange,
          icon: Icons.info_rounded,
          text: 'You have no Captain Pass — the normal commission is taken on every ride. Buy a pass to keep more of your earnings.'.tr,
        );
    }
  }

  /// "Read terms & conditions" with the terms as bullets (the page card, and
  /// a compact copy in the buy sheet right above the price).
  Widget _termsBox(List<String> terms, {required String key, bool compact = false}) => Container(
        key: ValueKey(key),
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(14, compact ? 10 : 12, 14, compact ? 6 : 8),
        decoration: BoxDecoration(
          color: compact ? Cap.tile : Cap.surface,
          borderRadius: BorderRadius.circular(compact ? 12 : 16),
          border: compact ? null : Border.all(color: Cap.divider.withValues(alpha: 0.7)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Read terms & conditions'.tr, style: Cap.body(size: compact ? 13.5 : 14.5, weight: FontWeight.w900)),
          SizedBox(height: compact ? 6 : 8),
          ...terms.map((t) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6, right: 8),
                    child: Container(width: 5, height: 5, decoration: BoxDecoration(color: Cap.muted, shape: BoxShape.circle)),
                  ),
                  Expanded(child: Text(t, style: Cap.body(size: compact ? 12 : 12.5, weight: FontWeight.w600))),
                ]),
              )),
        ]),
      );

  Widget _notice({required String key, required Color color, required IconData icon, required String text}) => Container(
        key: ValueKey(key),
        padding: const EdgeInsets.all(14), width: double.infinity,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(14), border: Border.all(color: color.withValues(alpha: 0.4))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: Cap.body(size: 12.5, weight: FontWeight.w600))),
        ]),
      );

  Widget _historyRow(Map<String, dynamic> h) {
    final s = h['status']?.toString() ?? '';
    // Ended because the driver changed city: says so, with the day it ended.
    final cityEnded = s == 'cancelled' && h['endReason'] == 'city_change';
    final (label, color) = switch (s) {
      _ when cityEnded => ('City changed'.tr, AppColors.orange),
      'active' => ('Active'.tr, AppColors.green),
      'cancelled' => ('Cancelled'.tr, AppColors.red),
      'expired' => ('Expired'.tr, Cap.muted),
      _ => (s.isEmpty ? '—' : s, Cap.muted),
    };
    final via = h['paidVia'] == 'razorpay' ? 'Paid online'.tr : (h['paidVia'] == 'wallet' ? 'Paid from wallet'.tr : '');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Cap.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: Cap.divider.withValues(alpha: 0.7))),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(h['planName']?.toString() ?? 'Captain Pass'.tr, style: Cap.body(size: 13, weight: FontWeight.w800)),
          Text(
              cityEnded && h['endedAt'] != null
                  ? '{from} → ended {date}'.trf({'from': _fmtDate(h['startedAt']), 'date': _fmtDate(h['endedAt'])})
                  : '${_fmtDate(h['startedAt'])} → ${_fmtDate(h['expiresAt'])}',
              style: Cap.caption(size: 11.5)),
          if (via.isNotEmpty) Text(via, style: Cap.caption(size: 11)),
        ])),
        // What was paid: price + GST when the pass had GST (older passes: the price).
        Text('₹${passMoney((h['total'] as num?) ?? (h['price'] as num?) ?? 0)}', style: Cap.body(size: 13.5, weight: FontWeight.w800)),
        const SizedBox(width: 8),
        CapChip(label, color: color, fontSize: 10),
      ]),
    );
  }

  Widget _activeStat(String label, String value, {bool onCard = false}) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(label, style: onCard ? const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w600) : Cap.caption(size: 11)),
    const SizedBox(height: 2),
    Text(value, style: onCard ? const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w900) : Cap.body(size: 13, weight: FontWeight.w800)),
  ]);

  Widget _planCard(Map<String, dynamic> plan, {bool isActivePlan = false}) {
    final benefits = passBenefits(plan);
    final off = _rules.passOff;
    final price = (plan['price'] as num?) ?? 0;
    final days = (plan['durationDays'] as num?)?.toInt() ?? 0;
    final comm = (plan['commissionPercentWhileActive'] as num?) ?? 0;
    final featured = plan['recommended'] == true || plan['popular'] == true;
    // Per day on what is paid (price + GST when the admin set one).
    final perDay = days > 0 ? passTotal(plan) / days : 0;
    final busy = _busyPlan == plan['_id']?.toString();
    final services = ((plan['services'] as List?) ?? const []).map((e) => '$e').toList();
    return Container(
      key: ValueKey('pass_plan_${plan['_id']}'),
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: featured || isActivePlan ? Cap.accent : Cap.divider, width: featured || isActivePlan ? 1.8 : 1),
        boxShadow: Cap.softShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (featured || isActivePlan)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 6),
            color: isActivePlan ? AppColors.green : AppColors.primary,
            child: Text(isActivePlan ? 'YOUR CURRENT PASS'.tr : 'MOST POPULAR'.tr, textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 11, letterSpacing: 0.5)),
          ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(plan['name']?.toString() ?? 'Captain Pass'.tr, style: Cap.body(size: 17, weight: FontWeight.w900)),
                const SizedBox(height: 2),
                Text(days == 1 ? 'Valid for 1 day'.tr : 'Valid for {d} days'.trf({'d': days}), style: Cap.caption(size: 12)),
              ])),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text('₹${price.toStringAsFixed(0)}', style: Cap.display(size: 24, color: Cap.accent)),
                if (passGstAmount(plan) > 0)
                  Text('+ ₹{g} GST'.trf({'g': passMoney(passGstAmount(plan))}),
                      key: ValueKey('pass_gst_${plan['_id']}'), style: Cap.caption(size: 11)),
                if (perDay > 0 && days > 1) Text('≈ ₹{n}/day'.trf({'n': perDay.toStringAsFixed(0)}), style: Cap.caption(size: 11)),
              ]),
            ]),
            const SizedBox(height: 12),
            // Commission highlight
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(color: (comm == 0 ? AppColors.green : AppColors.orange).withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                Icon(comm == 0 ? Icons.verified_rounded : Icons.percent_rounded, size: 16, color: comm == 0 ? AppColors.green : AppColors.orange),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(comm == 0 ? 'Zero commission — keep 100% of the fare'.tr : 'Only {p}% commission per ride'.trf({'p': comm}),
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: comm == 0 ? AppColors.green : AppColors.orange)),
                ),
              ]),
            ),
            if (services.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('For: {list}'.trf({'list': passServicesLabel(services)}), style: Cap.caption(size: 12)),
            ],
            if ((plan['description']?.toString() ?? '').isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(plan['description'].toString(), style: Cap.caption(size: 12.5)),
            ],
            if (benefits.isNotEmpty) ...[
              const SizedBox(height: 14),
              Container(
                key: ValueKey('pass_benefits_${plan['_id']}'),
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(12)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('BENEFITS'.tr, style: Cap.overline(size: 10.5)),
                  const SizedBox(height: 8),
                  ...benefits.map((f) => Padding(padding: const EdgeInsets.only(bottom: 6), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Icon(Icons.check_circle_rounded, color: AppColors.green, size: 17),
                    const SizedBox(width: 8),
                    Expanded(child: Text(f, style: Cap.body(size: 13, weight: FontWeight.w600))),
                  ]))),
                ]),
              ),
            ],
            const SizedBox(height: 14),
            CapButton(
              key: ValueKey('pass_buy_${plan['_id']}'),
              label: off
                  ? 'Not available right now'.tr
                  : busy ? 'Please wait...'.tr : (isActivePlan ? (days == 1 ? 'Renew — add 1 day'.tr : 'Renew — add {d} days'.trf({'d': days})) : (_activeHere ? 'Buy — starts after current pass'.tr : 'Buy pass'.tr)),
              icon: off ? Icons.block_rounded : (isActivePlan ? Icons.autorenew_rounded : Icons.workspace_premium_rounded),
              height: 50,
              onPressed: off || _busyPlan != null ? null : () => _buy(plan),
            ),
          ]),
        ),
      ]),
    );
  }
}
