import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../utils/format_minutes.dart';
import '../../history/pages/history_page.dart' show serviceIcon;
import '../../history/pages/trip_detail_page.dart';
import '../../history/ride_invoice.dart';
import '../../history/ride_record.dart';
import '../bloc/earnings_bloc.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

// Earnings: Today / Week / Month, or a picked day / custom range (calendar
// button), with ‹ › to step to the previous / next period. For the period:
// what the driver earned, rides, ride time, distance, cash vs online, tips,
// Gora's commission, incentives reached, a bar chart by day (by month for long
// ranges) and the completed rides — each opens its ride details and has a
// "Download invoice" button.
class EarningsPage extends StatefulWidget {
  static const route = '/earnings';
  const EarningsPage({super.key});
  @override
  State<EarningsPage> createState() => _EarningsPageState();
}

class _EarningsPageState extends State<EarningsPage> {
  late final EarningsBloc _bloc = EarningsBloc()..add(LoadEarningsEvent());
  EarningsPeriod _period = EarningsPeriod.today();

  @override
  void dispose() {
    _bloc.close();
    super.dispose();
  }

  void _load(EarningsPeriod p) {
    setState(() => _period = p);
    _bloc.add(LoadEarningsEvent(p));
  }

  Future<void> _pickDate() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Cap.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const CapSheetHandle(),
            const SizedBox(height: 12),
            Text('Show earnings for'.tr, style: Cap.title(size: 18)),
            const SizedBox(height: 8),
            ListTile(
              key: const ValueKey('earn_pick_day'),
              leading: Icon(Icons.today_rounded, color: Cap.accent),
              title: Text('Pick a day'.tr, style: Cap.body(size: 15, weight: FontWeight.w700)),
              onTap: () => Navigator.pop(c, 'day'),
            ),
            ListTile(
              key: const ValueKey('earn_pick_range'),
              leading: Icon(Icons.date_range_rounded, color: Cap.accent),
              title: Text('Custom range'.tr, style: Cap.body(size: 15, weight: FontWeight.w700)),
              onTap: () => Navigator.pop(c, 'range'),
            ),
          ]),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final now = DateTime.now();
    final first = DateTime(now.year - 2, 1, 1);
    if (choice == 'day') {
      final d = await showDatePicker(
        context: context,
        initialDate: _period.to.isAfter(now) ? now : _period.to,
        firstDate: first,
        lastDate: now,
        helpText: 'Pick a day'.tr,
      );
      if (d != null && mounted) {
        final today = DateTime(now.year, now.month, now.day);
        _load(DateTime(d.year, d.month, d.day) == today ? EarningsPeriod.today() : EarningsPeriod.day(d));
      }
    } else {
      final r = await showDateRangePicker(
        context: context,
        firstDate: first,
        lastDate: now,
        initialDateRange: DateTimeRange(start: _period.from, end: _period.to.isAfter(now) ? now : _period.to),
        helpText: 'Custom range'.tr,
      );
      if (r == null || !mounted) return;
      if (r.end.difference(r.start).inDays + 1 > 366) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pick at most one year'.tr)));
        return;
      }
      _load(EarningsPeriod.custom(r.start, r.end));
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _bloc,
      child: Scaffold(
        appBar: blueAppBar('Earnings'.tr, showBack: Navigator.of(context).canPop(), actions: [
          IconButton(
            key: const ValueKey('earn_calendar'),
            tooltip: 'Pick dates'.tr,
            icon: const Icon(Icons.calendar_month_rounded),
            onPressed: _pickDate,
          ),
        ]),
        backgroundColor: Cap.bg,
        body: BlocBuilder<EarningsBloc, EarningsState>(
          builder: (context, state) {
            if (state is EarningsError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.cloud_off_rounded, size: 40, color: Cap.muted),
                    const SizedBox(height: 10),
                    Text(state.message, textAlign: TextAlign.center, style: Cap.body(size: 14, weight: FontWeight.w700)),
                    const SizedBox(height: 14),
                    CapButton(
                      label: 'Retry'.tr,
                      icon: Icons.refresh_rounded,
                      height: 46,
                      onPressed: () => _bloc.add(LoadEarningsEvent(_period)),
                    ),
                  ]),
                ),
              );
            }
            final loaded = state is EarningsLoaded ? state : (state is EarningsPeriodLoading ? state.previous : null);
            if (loaded == null) return const AppLoader();
            final busy = state is EarningsPeriodLoading;
            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: CapSegmented(
                  key: const ValueKey('earn_modes'),
                  labels: ['Today'.tr, 'Week'.tr, 'Month'.tr],
                  index: _period.segment,
                  onChanged: (i) => _load(switch (i) {
                    1 => EarningsPeriod.week(),
                    2 => EarningsPeriod.month(),
                    _ => EarningsPeriod.today(),
                  }),
                ),
              ),
              _periodBar(),
              if (busy) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
              Expanded(child: RefreshIndicator(
                onRefresh: () async {
                  _bloc.add(LoadEarningsEvent(_period));
                  await _bloc.stream.firstWhere((s) => s is EarningsLoaded || s is EarningsError);
                },
                child: _content(loaded),
              )),
            ]);
          },
        ),
      ),
    );
  }

  /// "‹ Today, 27 Nov ›" — or the picked range with a clear button.
  Widget _periodBar() {
    final prev = _period.shift(-1), next = _period.shift(1);
    final custom = _period.mode == EarningsMode.custom;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
      child: Row(children: [
        IconButton(
          key: const ValueKey('earn_prev'),
          tooltip: 'Previous'.tr,
          onPressed: prev == null ? null : () => _load(prev),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: Text(periodTitle(_period), key: const ValueKey('earn_period_title'), textAlign: TextAlign.center,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14, weight: FontWeight.w800)),
        ),
        if (custom)
          IconButton(
            key: const ValueKey('earn_clear'),
            tooltip: 'Back to today'.tr,
            onPressed: () => _load(EarningsPeriod.today()),
            icon: const Icon(Icons.close_rounded),
          )
        else
          IconButton(
            key: const ValueKey('earn_next'),
            tooltip: 'Next'.tr,
            onPressed: next == null ? null : () => _load(next),
            icon: const Icon(Icons.chevron_right_rounded),
          ),
      ]),
    );
  }

  Widget _content(EarningsLoaded s) {
    final view = s.view ?? _fallbackView(s);
    final current = _period.isCurrent();
    final incentive = !current
        ? null
        : switch (_period.mode) {
            EarningsMode.today => s.incentives['day'],
            EarningsMode.week => s.incentives['week'],
            EarningsMode.month => s.incentives['month'],
            _ => null,
          };
    final dp = _driver();
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _heroCard(view.totals),
        if (view.chart.length > 1) ...[
          const SizedBox(height: 12),
          EarningsBarChart(
            bars: view.chart,
            focus: view.focus,
            byMonth: view.chart.isNotEmpty && view.chart.first.date.length == 7,
            onTap: (b) {
              final d = DateTime.tryParse(b.date);
              if (d == null || b.date.length != 10) return;
              final now = DateTime.now();
              _load(d == DateTime(now.year, now.month, now.day) ? EarningsPeriod.today() : EarningsPeriod.day(d));
            },
          ),
        ],
        const SizedBox(height: 12),
        _moneySplit(view.totals, incentive: incentive),
        const SizedBox(height: 12),
        _statGrid(view.totals),
        CapSectionTitle(
          'Rides in this period'.tr,
          trailing: Text('{n} rides'.trf({'n': view.totals.rides}), style: Cap.caption(size: 12.5)),
        ),
        if (s.view == null)
          _note('Update the server to see the rides of a period here. Your full ride list is under Rides.'.tr)
        else if (view.rides.isEmpty)
          _note('No completed rides in this period.'.tr)
        else ...[
          for (final r in view.rides) ...[
            EarningsRideRow(ride: r, driver: dp),
            const SizedBox(height: 8),
          ],
          if (view.truncated) _note('Showing the latest {n} rides of this period.'.trf({'n': view.rides.length})),
        ],
      ],
    );
  }

  InvoiceDriver _driver() {
    try {
      final dp = Provider.of<DriverProvider>(context, listen: false);
      return InvoiceDriver(name: dp.name, vehicleNumber: dp.vehicleNumber, phone: dp.phone);
    } catch (_) {
      return const InvoiceDriver();
    }
  }

  /// An older server: Today / Week / Month from its day and month buckets.
  EarningsView _fallbackView(EarningsLoaded s) {
    switch (_period.mode) {
      case EarningsMode.week:
        var t = const PeriodStat(label: '', sub: '');
        for (final d in s.weekly) {
          t = t + d;
        }
        return EarningsView(totals: t, chart: s.weekly);
      case EarningsMode.month:
        final m = s.monthly.isNotEmpty ? s.monthly.last : const PeriodStat(label: '', sub: '');
        return EarningsView(totals: m, chart: s.monthly);
      default:
        return EarningsView(totals: s.today, chart: s.weekly, focus: s.weekly.length - 1);
    }
  }

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Text(text, style: Cap.caption(size: 12.5)),
      );

  Widget _heroCard(PeriodStat p) {
    return SizedBox(
      width: double.infinity,
      child: CapHeroCard(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('YOU EARNED'.tr, style: Cap.overline(size: 11.5, color: Colors.white70)),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text('₹${p.amount.toStringAsFixed(0)}',
                key: const ValueKey('earn_total'),
                style: Cap.display(size: 44, color: Colors.white).copyWith(letterSpacing: -1.4)),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: [
            CapHeroPill(icon: Icons.local_taxi_rounded, label: '{n} rides'.trf({'n': p.rides})),
            CapHeroPill(icon: Icons.timer_outlined, label: _dur(p.durationMin)),
            CapHeroPill(icon: Icons.route_outlined, label: '${p.distanceKm.toStringAsFixed(1)} km'),
          ]),
        ]),
      ),
    );
  }

  static String _dur(int min) => formatMinutes(min <= 0 ? 0 : min);

  /// Where the money came from: cash vs online rides, Gora's commission, tips,
  /// and incentives reached.
  Widget _moneySplit(PeriodStat p, {double? incentive}) {
    Widget row(String label, String value, {Color? color, Key? key, IconData? icon}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(key: key, children: [
        if (icon != null) ...[Icon(icon, size: 17, color: color ?? Cap.muted), const SizedBox(width: 8)],
        Expanded(child: Text(label, style: Cap.body(size: 13.5, weight: FontWeight.w600))),
        Text(value, style: Cap.body(size: 14, weight: FontWeight.w900, color: color)),
      ]),
    );
    String rs(double v) => '₹${v.toStringAsFixed(0)}';
    final total = p.cash + p.online;
    final cashShare = total > 0 ? p.cash / total : 0.0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(Cap.radius + 2),
        border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
        boxShadow: Cap.softShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('BREAKDOWN'.tr, style: Cap.overline(size: 10.5)),
        const SizedBox(height: 10),
        // Cash vs online share
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 8,
            child: total <= 0
                ? Container(color: Cap.tile)
                : Row(children: [
                    if (p.cash > 0) Expanded(flex: (cashShare * 1000).round().clamp(1, 1000), child: Container(color: AppColors.green)),
                    if (p.online > 0) Expanded(flex: ((1 - cashShare) * 1000).round().clamp(1, 1000), child: Container(color: Cap.accent)),
                  ]),
          ),
        ),
        const SizedBox(height: 8),
        row('From cash rides'.tr, rs(p.cash), key: const ValueKey('earn_cash'), icon: Icons.payments_rounded, color: AppColors.green),
        row('From online / wallet rides'.tr, rs(p.online), key: const ValueKey('earn_online'), icon: Icons.account_balance_wallet_rounded, color: Cap.accent),
        row('Tips'.tr, rs(p.tips), color: p.tips > 0 ? AppColors.green : null, icon: Icons.volunteer_activism_rounded),
        row('Gora commission'.tr, p.commission > 0 ? '- ${rs(p.commission)}' : rs(0), key: const ValueKey('earn_commission'), icon: Icons.percent_rounded),
        if (incentive != null && incentive > 0)
          row('Incentives reached'.tr, '+ ${rs(incentive)}', color: AppColors.green, key: const ValueKey('earn_incentive'), icon: Icons.emoji_events_rounded),
      ]),
    );
  }

  Widget _statGrid(PeriodStat p) {
    final avg = p.rides > 0 ? p.amount / p.rides : 0;
    return Row(children: [
      Expanded(child: CapStatCard(icon: Icons.directions_car_filled_outlined, value: '${p.rides}', label: 'Rides'.tr, compact: true)),
      const SizedBox(width: 10),
      // Sum of the completed rides' durations — the server keeps no online time.
      Expanded(child: CapStatCard(icon: Icons.timer_outlined, value: _dur(p.durationMin), label: 'Ride time'.tr, compact: true)),
      const SizedBox(width: 10),
      Expanded(child: CapStatCard(icon: Icons.trending_up_rounded, value: '₹${avg.toStringAsFixed(0)}', label: 'Avg / ride'.tr, compact: true)),
    ]);
  }
}

/// "Today, 27 Nov" · "21 Nov – 27 Nov" · "November 2026" · "1 Nov – 15 Nov 2026".
String periodTitle(EarningsPeriod p, [DateTime? now]) {
  String d(DateTime x, {bool year = false}) => '${x.day} ${monthShort(x.month)}${year ? ' ${x.year}' : ''}';
  final n = now ?? DateTime.now();
  switch (p.mode) {
    case EarningsMode.today:
      return '${'Today'.tr}, ${d(p.from)}';
    case EarningsMode.day:
      final y = DateTime(n.year, n.month, n.day - 1);
      if (p.from == DateTime(y.year, y.month, y.day)) return '${'Yesterday'.tr}, ${d(p.from)}';
      return d(p.from, year: p.from.year != n.year);
    case EarningsMode.month:
      return '${monthShort(p.from.month)} ${p.from.year}';
    case EarningsMode.week:
    case EarningsMode.custom:
      return '${d(p.from, year: p.from.year != p.to.year)} – ${d(p.to, year: p.to.year != n.year || p.mode == EarningsMode.custom)}';
  }
}

/// Earnings by day (or month): one bar each, the picked day highlighted.
class EarningsBarChart extends StatelessWidget {
  final List<PeriodStat> bars;
  final int focus;
  final bool byMonth;
  final ValueChanged<PeriodStat>? onTap;
  const EarningsBarChart({super.key, required this.bars, this.focus = -1, this.byMonth = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final max = bars.fold<double>(0, (m, b) => b.amount > m ? b.amount : m);
    final best = bars.isEmpty ? null : bars.reduce((a, b) => b.amount > a.amount ? b : a);
    const chartH = 120.0;
    final wide = bars.length > 10;
    Widget bar(int i) {
      final b = bars[i];
      final sel = i == focus;
      final h = max <= 0 ? 3.0 : (b.amount / max * chartH).clamp(3.0, chartH);
      return GestureDetector(
        key: ValueKey('earn_bar_${b.date}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap == null ? null : () => onTap!(b),
        child: SizedBox(
          width: wide ? 30 : null,
          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (!wide || sel)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(b.amount > 0 ? '₹${b.amount.toStringAsFixed(0)}' : '',
                    style: Cap.caption(size: 10, color: sel ? Cap.accent : null).copyWith(fontWeight: FontWeight.w800)),
              ),
            const SizedBox(height: 3),
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              height: h,
              margin: EdgeInsets.symmetric(horizontal: wide ? 5 : 6),
              decoration: BoxDecoration(
                color: sel || focus < 0 ? Cap.accent : Cap.accent.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            const SizedBox(height: 6),
            Text(byMonth ? b.label.tr : (wide ? b.sub : b.label.tr),
                maxLines: 1, style: Cap.caption(size: 10.5, color: sel ? Cap.ink : null).copyWith(fontWeight: sel ? FontWeight.w900 : FontWeight.w600)),
            if (!wide && !byMonth) Text(b.sub, maxLines: 1, style: Cap.caption(size: 10)),
          ]),
        ),
      );
    }

    return Container(
      key: const ValueKey('earn_chart'),
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(Cap.radius + 2),
        border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
        boxShadow: Cap.softShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(children: [
            Expanded(child: Text(byMonth ? 'BY MONTH'.tr : 'BY DAY'.tr, style: Cap.overline(size: 10.5))),
            if (best != null && best.amount > 0)
              Flexible(
                child: Text('Best: {d} · ₹{a}'.trf({'d': byMonth ? best.label.tr : '${best.label.tr} ${best.sub}', 'a': best.amount.toStringAsFixed(0)}),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 11.5)),
              ),
          ]),
        ),
        const SizedBox(height: 10),
        // Bar + amount above + day / date below.
        SizedBox(
          height: chartH + 62,
          child: wide
              ? ListView.builder(
                  scrollDirection: Axis.horizontal,
                  reverse: true, // the latest day in view
                  itemCount: bars.length,
                  itemBuilder: (_, i) => bar(bars.length - 1 - i),
                )
              : Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  for (var i = 0; i < bars.length; i++) Expanded(child: bar(i)),
                ]),
        ),
      ]),
    );
  }
}

/// One completed ride in the earnings list: time, service, route, what the
/// driver earned, payment, and a "Download invoice" button.
class EarningsRideRow extends StatelessWidget {
  final RideRecord ride;
  final InvoiceDriver driver;
  const EarningsRideRow({super.key, required this.ride, this.driver = const InvoiceDriver()});

  @override
  Widget build(BuildContext context) {
    final r = ride;
    return CapCard(
      key: ValueKey('earn_ride_${r.id}'),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TripDetailPage.record(ride: r))),
      child: Row(children: [
        Container(
          width: 40, height: 40,
          decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
          child: Icon(serviceIcon(r.service), size: 20, color: Cap.accent),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${fmtDateTime(r.completedAt ?? r.when)} · ${r.serviceLabel}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 12.5, weight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(r.drop.isNotEmpty ? '${r.pickup} → ${r.drop}' : r.pickup,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
            const SizedBox(height: 4),
            Wrap(spacing: 6, children: [
              CapChip(r.paymentLabel, color: r.paymentMode == 'cash' ? AppColors.green : Cap.accent, fontSize: 10),
              if (r.earningPending) CapChip('Payment pending'.tr, color: AppColors.orange, fontSize: 10),
            ]),
          ]),
        ),
        const SizedBox(width: 6),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(rupees(r.driverEarning > 0 ? r.driverEarning : r.totalFare), style: Cap.body(size: 15, weight: FontWeight.w900)),
          if (r.commission > 0) Text('− ${rupees(r.commission)}', style: Cap.caption(size: 11)),
        ]),
        InvoiceButton(ride: r, driver: driver, compact: true),
      ]),
    );
  }
}
