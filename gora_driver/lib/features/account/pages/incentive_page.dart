import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../l10n/l10n.dart';
import 'zone_page.dart' show shortDate;

// Incentives with REAL progress.
//
// This screen used to render mockIncentives — invented targets and percentages,
// promising bonuses that did not exist. Progress now comes from
// /auth/driver/incentives, which counts the driver's own completed rides (or
// earnings) inside each rule's period and hour window.
class IncentivePage extends StatefulWidget {
  static const route = '/incentives';
  const IncentivePage({super.key});
  @override
  State<IncentivePage> createState() => _IncentivePageState();
}

/// Where an incentive's bonus is: the server pays it into the wallet itself
/// once the target is reached (`paid`, `paidAt`).
class IncentivePayout {
  final bool achieved, paid;
  final num reward;
  final String paidAt; // ISO, '' when not paid
  const IncentivePayout({this.achieved = false, this.paid = false, this.reward = 0, this.paidAt = ''});

  factory IncentivePayout.fromJson(Map m) => IncentivePayout(
        achieved: m['achieved'] == true,
        paid: m['paid'] == true,
        reward: (m['reward'] as num?) ?? 0,
        paidAt: (m['paidAt'] ?? '').toString(),
      );

  /// Target reached (a paid bonus always was).
  bool get done => achieved || paid;

  /// "₹500 added to your wallet on 28 Nov 2026", "Target reached — bonus on
  /// its way", or null while the target is still being worked on.
  String? get statusText {
    if (paid) {
      final amount = reward == reward.roundToDouble() ? reward.toStringAsFixed(0) : reward.toStringAsFixed(2);
      final date = shortDate(paidAt);
      return date.isEmpty
          ? '₹{amount} added to your wallet'.trf({'amount': amount})
          : '₹{amount} added to your wallet on {date}'.trf({'amount': amount, 'date': date});
    }
    if (achieved) return 'Target reached — bonus on its way'.tr;
    return null;
  }
}

class _IncentivePageState extends State<IncentivePage> {
  List<IncentiveModel> _items = [];
  List<IncentivePayout> _payouts = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  static String _deadline(dynamic iso) {
    final t = DateTime.tryParse((iso ?? '').toString())?.toLocal();
    if (t == null) return '';
    final d = t.difference(DateTime.now());
    if (d.isNegative) return 'Ended'.tr;
    if (d.inHours < 24) {
      return d.inHours < 1 ? '{n} min left'.trf({'n': d.inMinutes}) : '{n}h left'.trf({'n': d.inHours});
    }
    return '{n}d left'.trf({'n': d.inDays});
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final res = await DriverApiService.getIncentives();
      if (!mounted) return;
      // an3-1223 item 9: a refused / failed reply (a 5xx, a proxy page) is
      // not "no incentives running" — say it could not load, with Retry.
      if (res['error'] != null) {
        setState(() { _loading = false; _error = 'Could not load incentives'.tr; });
        return;
      }
      final raw = (res['incentives'] as List?) ?? const [];
      setState(() {
        _items = raw.map((e) {
          final m = Map<String, dynamic>.from(e as Map);
          final isEarnings = (m['metric'] ?? 'rides') == 'earnings';
          final cur = (m['current'] as num?) ?? 0;
          final tgt = (m['target'] as num?) ?? 0;
          return IncentiveModel(
            title: (m['title'] ?? '').toString(),
            description: (m['description'] ?? '').toString(),
            target: isEarnings ? '₹$tgt' : '$tgt',
            current: isEarnings ? '₹$cur' : '$cur',
            reward: '₹ {n} Bonus'.trf({'n': (m['reward'] as num?) ?? 0}),
            deadline: _deadline(m['endsAt']),
            progress: ((m['progress'] as num?) ?? 0).toDouble(),
          );
        }).toList();
        _payouts = raw.map((e) => IncentivePayout.fromJson(e as Map)).toList();
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      // No invented fallback — an empty list is honest.
      setState(() { _loading = false; _error = 'Could not load incentives'.tr; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Incentives'.tr),
      backgroundColor: AppColors.cardBg,
      body: RefreshIndicator(onRefresh: _load, child: _body()),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return ListView(children: [
        const SizedBox(height: 120),
        Center(child: Column(children: [
          Text(_error!, style: TextStyle(color: AppColors.textGrey)),
          const SizedBox(height: 10),
          OutlinedButton(onPressed: _load, child: Text('Retry'.tr)),
        ])),
      ]);
    }
    if (_items.isEmpty) {
      return ListView(children: [
        const SizedBox(height: 120),
        Center(child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text('No incentives running right now. Check back — new bonuses are added regularly.'.tr,
              textAlign: TextAlign.center, style: TextStyle(color: AppColors.textGrey)),
        )),
      ]);
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: _items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, i) {
        final inc = _items[i];
        final pay = i < _payouts.length ? _payouts[i] : const IncentivePayout();
        final done = pay.done;
        final status = pay.statusText;
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(16),
            border: done ? Border.all(color: AppColors.green, width: 1.5) : null,
            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 8)],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (done ? AppColors.green : AppColors.orange).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(done ? Icons.check_circle : Icons.celebration,
                    color: done ? AppColors.green : AppColors.orange, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(inc.title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.textDark)),
                Text(done ? 'Achieved'.tr : inc.deadline,
                    style: TextStyle(fontSize: 11, color: done ? AppColors.green : AppColors.textGrey)),
              ])),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: AppColors.green.withOpacity(0.1), borderRadius: BorderRadius.circular(8)),
                child: Text(inc.reward, style: const TextStyle(fontSize: 12, color: AppColors.green, fontWeight: FontWeight.w700)),
              ),
            ]),
            if (inc.description.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(inc.description, style: TextStyle(color: AppColors.textGrey, fontSize: 13)),
            ],
            const SizedBox(height: 12),
            // Reached: where the bonus is (paid into the wallet, or on its
            // way). Otherwise how far there is still to go.
            if (status != null)
              Container(
                key: ValueKey('incentive-status-$i'),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: (pay.paid ? AppColors.green : AppColors.orange).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(children: [
                  Icon(pay.paid ? Icons.account_balance_wallet_rounded : Icons.hourglass_top_rounded,
                      size: 18, color: pay.paid ? AppColors.green : AppColors.orange),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(status,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textDark)),
                  ),
                ]),
              )
            else ...[
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Flexible(
                  child: Text('Progress: {c}/{t}'.trf({'c': inc.current, 't': inc.target}),
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.textDark)),
                ),
                const SizedBox(width: 8),
                Text('${(inc.progress * 100).toInt()}%',
                    style: TextStyle(fontSize: 12, color: Cap.accent, fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: inc.progress, minHeight: 8,
                  backgroundColor: AppColors.divider,
                  valueColor: AlwaysStoppedAnimation(Cap.accent),
                ),
              ),
            ],
          ]),
        );
      },
    );
  }
}
