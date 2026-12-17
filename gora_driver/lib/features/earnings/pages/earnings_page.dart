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
import '../statement.dart';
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
          // The monthly earnings statement (PDF) — features/earnings/statement.
          IconButton(
            key: const ValueKey('earn_statement'),
            tooltip: 'Download statement'.tr,
            icon: const Icon(Icons.receipt_long_rounded),
            onPressed: () => showStatementSheet(context),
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
    // Incentives: by day from the server. An older server sends none; then
    // only the current day / week / month's rewards reached are known.
    final current = _period.isCurrent();
    final double incentive = view.incentivesKnown
        ? view.totals.incentive
        : !current
            ? 0
            : switch (_period.mode) {
                EarningsMode.today => s.incentives['day'] ?? 0,
                EarningsMode.week => s.incentives['week'] ?? 0,
                EarningsMode.month => s.incentives['month'] ?? 0,
                _ => 0,
              };
    final dp = _driver();
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _totalBlock(view.totals, incentive),
        if (view.chart.length > 1) ...[
          const SizedBox(height: 14),
          EarningsBarChart(
            bars: view.chart,
            focus: view.focus,
            byMonth: view.chart.isNotEmpty && view.chart.first.date.length == 7,
            incentives: view.incentivesKnown,
            onTap: (b) {
              final d = DateTime.tryParse(b.date);
              if (d == null || b.date.length != 10) return;
              final now = DateTime.now();
              _load(d == DateTime(now.year, now.month, now.day) ? EarningsPeriod.today() : EarningsPeriod.day(d));
            },
          ),
        ],
        const SizedBox(height: 18),
        _breakup(view.totals, incentive),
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
      return InvoiceDriver(name: dp.name, vehicleNumber: dp.vehicleNumber);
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

  /// The period's figure, big and green: the rides plus the incentives. Under
  /// it how many rides, and their time and distance.
  Widget _totalBlock(PeriodStat p, double incentive) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 2),
      child: Column(children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(inr(p.amount + incentive),
              key: const ValueKey('earn_total'),
              style: Cap.display(size: 46, color: AppColors.green).copyWith(letterSpacing: -1.2)),
        ),
        const SizedBox(height: 4),
        Text(p.rides == 1 ? '1 ride completed'.tr : '{n} rides completed'.trf({'n': p.rides}),
            key: const ValueKey('earn_rides_line'), textAlign: TextAlign.center,
            style: Cap.body(size: 15, weight: FontWeight.w600)),
        if (p.rides > 0) ...[
          const SizedBox(height: 3),
          Text('{t} on rides · {km} km'.trf({'t': _dur(p.durationMin), 'km': p.distanceKm.toStringAsFixed(1)}),
              key: const ValueKey('earn_time_line'), textAlign: TextAlign.center, style: Cap.caption(size: 12.5)),
        ],
      ]),
    );
  }

  static String _dur(int min) => formatMinutes(min <= 0 ? 0 : min);

  /// "Weekly breakup": what the rides earned and the incentives; then,
  /// smaller, where the ride money came from, the tips and Gora's commission.
  Widget _breakup(PeriodStat p, double incentive) {
    Widget main(String label, String value, Key key) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(key: key, children: [
            Expanded(child: Text(label, style: Cap.body(size: 15, weight: FontWeight.w600))),
            Text(value, style: Cap.body(size: 16, weight: FontWeight.w800)),
          ]),
        );
    Widget small(String label, String value, IconData icon, {Key? key, Color? color}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(key: key, children: [
            Icon(icon, size: 16, color: color ?? Cap.muted),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: Cap.caption(size: 13))),
            Text(value, style: Cap.body(size: 13, weight: FontWeight.w700, color: color)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 8),
        child: Text(breakupTitle(_period.mode), key: const ValueKey('earn_breakup_title'),
            style: Cap.body(size: 15, weight: FontWeight.w800)),
      ),
      Container(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
        decoration: BoxDecoration(
          color: Cap.surface,
          borderRadius: BorderRadius.circular(Cap.radius + 2),
          border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
          boxShadow: Cap.softShadow,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          main('Earnings'.tr, inr(p.amount), const ValueKey('earn_earnings')),
          main('Incentives'.tr, inr(incentive), const ValueKey('earn_incentive')),
          Divider(height: 14, color: Cap.divider),
          small('From cash rides'.tr, inr(p.cash), Icons.payments_rounded, key: const ValueKey('earn_cash'), color: AppColors.green),
          small('From online / wallet rides'.tr, inr(p.online), Icons.account_balance_wallet_rounded,
              key: const ValueKey('earn_online'), color: Cap.accent),
          small('Tips'.tr, inr(p.tips), Icons.volunteer_activism_rounded, color: p.tips > 0 ? AppColors.green : null),
          small('Gora commission'.tr, p.commission > 0 ? '- ${inr(p.commission)}' : inr(0), Icons.percent_rounded,
              key: const ValueKey('earn_commission')),
        ]),
      ),
    ]);
  }
}

/// "Weekly breakup" and its kin, by how the period was chosen.
String breakupTitle(EarningsMode m) => switch (m) {
      EarningsMode.today || EarningsMode.day => 'Day breakup'.tr,
      EarningsMode.week => 'Weekly breakup'.tr,
      EarningsMode.month => 'Monthly breakup'.tr,
      EarningsMode.custom => 'Breakup'.tr,
    };

/// "₹33,000", "₹1,23,456": whole rupees, Indian grouping.
String inr(num v) {
  final n = v.round();
  var s = n.abs().toString();
  if (s.length > 3) {
    final last3 = s.substring(s.length - 3);
    var rest = s.substring(0, s.length - 3);
    final groups = <String>[];
    while (rest.length > 2) {
      groups.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) groups.insert(0, rest);
    s = '${groups.join(',')},$last3';
  }
  return '${n < 0 ? '-' : ''}₹$s';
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

/// Earnings by day (or by month) as stacked bars — what the rides earned, the
/// incentives on top — over a scale with three lines. Above: the period's
/// best day. The picked day (else the best one) has its date in green; tap a
/// day to open it.
class EarningsBarChart extends StatelessWidget {
  final List<PeriodStat> bars;
  final int focus;
  final bool byMonth;
  /// The server sent incentives by day: stack them, and name them in the key.
  final bool incentives;
  final ValueChanged<PeriodStat>? onTap;
  const EarningsBarChart({super.key, required this.bars, this.focus = -1, this.byMonth = false, this.incentives = false, this.onTap});

  static Color get earningColor => AppColors.dark ? const Color(0xFF2FA36B) : const Color(0xFF1F6B45);
  static const incentiveColor = Color(0xFF3DD68C);
  static const barHeight = 150.0;
  static const _labelsHeight = 46.0;

  /// The top of the scale: three even steps of 1, 1.5, 2, 2.5, 3 or 5 × 10ⁿ,
  /// at or above [max] (₹300 when there is nothing yet).
  static double scaleTop(double max) {
    if (max <= 0) return 300;
    final raw = max / 3;
    var p = 1.0;
    while (p * 10 <= raw) {
      p *= 10;
    }
    while (p > raw) {
      p /= 10;
    }
    for (final m in const [1.0, 1.5, 2.0, 2.5, 3.0, 5.0, 10.0]) {
      if (m * p >= raw) return m * p * 3;
    }
    return p * 30;
  }

  /// "1.5k", "600".
  static String axisLabel(double v) {
    String t(double x) => x == x.roundToDouble() ? x.round().toString() : x.toStringAsFixed(1);
    return v >= 1000 ? '${t(v / 1000)}k' : t(v);
  }

  double _value(PeriodStat b) => b.amount + (incentives ? b.incentive : 0);

  @override
  Widget build(BuildContext context) {
    final maxV = bars.fold<double>(0, (m, b) => _value(b) > m ? _value(b) : m);
    final best = bars.isEmpty ? null : bars.reduce((a, b) => _value(b) > _value(a) ? b : a);
    final hasBest = best != null && _value(best) > 0;
    final top = scaleTop(maxV);
    final wide = bars.length > 10;
    final mark = focus >= 0 ? focus : (hasBest ? bars.indexOf(best) : -1);

    Widget column(int i) {
      final b = bars[i];
      final sel = i == mark;
      final faded = focus >= 0 && i != focus;
      final hEarn = (b.amount / top * barHeight).clamp(0.0, barHeight);
      final hInc = incentives ? (b.incentive / top * barHeight).clamp(0.0, barHeight - hEarn) : 0.0;
      final labelStyle = Cap.caption(size: 12, color: sel ? AppColors.green : Cap.muted)
          .copyWith(fontWeight: sel ? FontWeight.w800 : FontWeight.w500);
      final date = DateTime.tryParse(b.date);
      return GestureDetector(
        key: ValueKey('earn_bar_${b.date}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap == null ? null : () => onTap!(b),
        child: SizedBox(
          width: wide ? 34 : null,
          child: Column(children: [
            SizedBox(
              height: _labelsHeight,
              child: Column(mainAxisAlignment: MainAxisAlignment.start, children: [
                Text(byMonth ? b.label.tr : b.sub.padLeft(2, '0'), maxLines: 1, style: labelStyle),
                const SizedBox(height: 4),
                if (!byMonth && date != null)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(!L10n.isEnglish ? b.label.tr : b.label.substring(0, 1), maxLines: 1, style: labelStyle),
                  ),
              ]),
            ),
            SizedBox(
              height: barHeight,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  widthFactor: wide ? 0.62 : 0.5,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (hInc > 0)
                      Container(
                          key: ValueKey('earn_inc_${b.date}'),
                          height: hInc,
                          color: incentiveColor.withValues(alpha: faded ? 0.35 : 1)),
                    Container(
                        height: b.amount > 0 ? hEarn.clamp(2.0, barHeight) : 0,
                        color: earningColor.withValues(alpha: faded ? 0.35 : 1)),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      );
    }

    Widget swatch(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, color: c),
          const SizedBox(width: 6),
          Text(label, style: Cap.body(size: 12.5, weight: FontWeight.w600)),
        ]);

    final plot = SizedBox(
      height: _labelsHeight + barHeight,
      child: Stack(children: [
        Positioned(
          left: 0, right: 0, bottom: 0, height: barHeight,
          child: CustomPaint(painter: _ChartGrid(Cap.divider)),
        ),
        if (wide)
          ListView.builder(
            scrollDirection: Axis.horizontal,
            reverse: true, // the latest day in view
            itemCount: bars.length,
            itemBuilder: (_, i) => column(bars.length - 1 - i),
          )
        else
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var i = 0; i < bars.length; i++) Expanded(child: column(i)),
          ]),
      ]),
    );

    return Container(
      key: const ValueKey('earn_chart'),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(Cap.radius + 2),
        border: Border.all(color: Cap.divider.withValues(alpha: 0.7)),
        boxShadow: Cap.softShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(hasBest ? '{a} Highest earning'.trf({'a': inr(_value(best))}) : 'No earnings in this period'.tr,
            key: const ValueKey('earn_best'), style: Cap.body(size: 16, weight: FontWeight.w800)),
        if (hasBest) ...[
          const SizedBox(height: 4),
          Text(_bestWhen(best), key: const ValueKey('earn_best_when'), style: Cap.caption(size: 13)),
        ],
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          // The scale, beside the plot: its three lines.
          SizedBox(
            width: 32,
            height: _labelsHeight + barHeight,
            child: Stack(children: [
              for (var k = 1; k <= 3; k++)
                Positioned(
                  left: 0,
                  bottom: barHeight * k / 3 - 7,
                  child: Text(axisLabel(top * k / 3), style: Cap.caption(size: 10.5)),
                ),
            ]),
          ),
          Expanded(child: plot),
        ]),
        const SizedBox(height: 10),
        Center(
          child: Wrap(spacing: 18, runSpacing: 6, children: [
            swatch(earningColor, 'Earnings'.tr),
            if (incentives) swatch(incentiveColor, 'Incentives'.tr),
          ]),
        ),
      ]),
    );
  }

  /// "On 03 Sep" / "In Sep 2026".
  String _bestWhen(PeriodStat b) {
    if (byMonth) return 'In {m}'.trf({'m': '${b.label.tr} ${b.sub}'});
    final d = DateTime.tryParse(b.date);
    if (d == null) return '';
    return 'On {d}'.trf({'d': '${d.day.toString().padLeft(2, '0')} ${monthShort(d.month)}'});
  }
}

/// The chart's three scale lines and its base line.
class _ChartGrid extends CustomPainter {
  final Color color;
  _ChartGrid(this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var k = 0; k <= 3; k++) {
      final y = size.height - size.height * k / 3;
      canvas.drawLine(Offset(0, y.clamp(0.5, size.height - 0.5)), Offset(size.width, y.clamp(0.5, size.height - 0.5)), p);
    }
  }

  @override
  bool shouldRepaint(_ChartGrid old) => old.color != color;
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
