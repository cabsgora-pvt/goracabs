import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../services/driver_api_service.dart';
import '../../history/ride_record.dart';
import '../../../l10n/l10n.dart';

// Aggregated earnings for one period (a day, or a month, or "today").
class PeriodStat extends Equatable {
  final String label;    // "Mon" / "Jul" / "Today"
  final String sub;      // "12" (date) / "2026" (year) / "6 Jul"
  /// What the driver kept (driverEarning), all modes.
  final double amount;
  final int rides;
  final double distanceKm;
  final int durationMin;
  final bool isCurrent;  // the current day / month → highlighted
  /// Of [amount]: earned on cash rides, and on online / wallet rides.
  final double cash;
  final double online;
  /// Gora's commission on these trips, and the riders' tips.
  final double commission;
  final double tips;
  /// The IST day ('2026-11-27') of a day bucket; '' for months / totals.
  final String date;
  /// Incentive rewards paid into the wallet in this period (server range
  /// `incentive`) — on top of [amount], never part of it.
  final double incentive;
  const PeriodStat({
    required this.label,
    required this.sub,
    this.amount = 0,
    this.rides = 0,
    this.distanceKm = 0,
    this.durationMin = 0,
    this.isCurrent = false,
    this.cash = 0,
    this.online = 0,
    this.commission = 0,
    this.tips = 0,
    this.date = '',
    this.incentive = 0,
  });
  @override
  List<Object?> get props => [label, sub, amount, rides, distanceKm, durationMin, isCurrent, cash, online, commission, tips, date, incentive];

  /// Rides plus incentives: the period's headline figure.
  double get total => amount + incentive;

  PeriodStat operator +(PeriodStat o) => PeriodStat(
        label: label, sub: sub, isCurrent: isCurrent || o.isCurrent, date: date,
        amount: amount + o.amount, rides: rides + o.rides, distanceKm: distanceKm + o.distanceKm,
        durationMin: durationMin + o.durationMin, cash: cash + o.cash, online: online + o.online,
        commission: commission + o.commission, tips: tips + o.tips, incentive: incentive + o.incentive,
      );
}

// -- Periods (Today / Week / Month / a picked day / a custom range) --
enum EarningsMode { today, week, month, day, custom }

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// 'YYYY-MM-DD' of a calendar date.
String ymd(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The IST calendar day of an instant ('2026-11-27') - the server buckets
/// earnings by it, whatever the phone's own time zone.
String istYmd(DateTime t) => ymd(t.toUtc().add(const Duration(hours: 5, minutes: 30)));

/// The dates an earnings view covers (inclusive), and how it was chosen.
class EarningsPeriod extends Equatable {
  final EarningsMode mode;
  final DateTime from, to;
  EarningsPeriod._(this.mode, DateTime from, DateTime to) : from = _day(from), to = _day(to);

  /// Today.
  factory EarningsPeriod.today([DateTime? now]) {
    final n = _day(now ?? DateTime.now());
    return EarningsPeriod._(EarningsMode.today, n, n);
  }
  /// The last 7 days, ending [end] (today by default) - the same window the
  /// server's `week` total uses.
  factory EarningsPeriod.week([DateTime? end]) {
    final e = _day(end ?? DateTime.now());
    return EarningsPeriod._(EarningsMode.week, e.subtract(const Duration(days: 6)), e);
  }
  /// The calendar month of [inMonth], up to today at most.
  factory EarningsPeriod.month([DateTime? inMonth, DateTime? now]) {
    final n = _day(now ?? DateTime.now());
    final m = inMonth ?? n;
    final first = DateTime(m.year, m.month, 1);
    final last = DateTime(m.year, m.month + 1, 0);
    return EarningsPeriod._(EarningsMode.month, first, last.isAfter(n) ? n : last);
  }
  /// One picked day.
  factory EarningsPeriod.day(DateTime d) => EarningsPeriod._(EarningsMode.day, d, d);
  /// A picked range.
  factory EarningsPeriod.custom(DateTime from, DateTime to) =>
      EarningsPeriod._(EarningsMode.custom, from.isAfter(to) ? to : from, from.isAfter(to) ? from : to);

  bool get single => from == to;
  int get days => to.difference(from).inDays + 1;

  /// The previous / next period of the same kind ([dir] -1 / +1); null when
  /// it would start in the future (or for a custom range).
  EarningsPeriod? shift(int dir, [DateTime? now]) {
    final n = _day(now ?? DateTime.now());
    EarningsPeriod p;
    switch (mode) {
      case EarningsMode.today:
      case EarningsMode.day:
        final d = DateTime(from.year, from.month, from.day + dir);
        p = d == n ? EarningsPeriod.today(n) : EarningsPeriod.day(d);
      case EarningsMode.week:
        p = EarningsPeriod.week(DateTime(to.year, to.month, to.day + 7 * dir));
      case EarningsMode.month:
        p = EarningsPeriod.month(DateTime(from.year, from.month + dir, 1), n);
      case EarningsMode.custom:
        return null;
    }
    if (p.from.isAfter(n)) return null;
    // A week can not end after today.
    if (p.mode == EarningsMode.week && p.to.isAfter(n)) return EarningsPeriod.week(n);
    return p;
  }

  /// What is asked of the server: a single day comes with the 6 days before
  /// it, for the chart.
  String get queryFrom => ymd(single ? DateTime(from.year, from.month, from.day - 6) : from);
  String get queryTo => ymd(to);

  /// Which of the dashboard's Today / Week / Month this is (-1 = none).
  int get segment => switch (mode) {
        EarningsMode.today => 0,
        EarningsMode.week => 1,
        EarningsMode.month => 2,
        _ => -1,
      };

  /// Whether this is the current day / week / month (incentives apply).
  bool isCurrent([DateTime? now]) {
    final n = _day(now ?? DateTime.now());
    return switch (mode) {
      EarningsMode.today => from == n,
      EarningsMode.week => to == n,
      EarningsMode.month => from.year == n.year && from.month == n.month,
      _ => false,
    };
  }

  @override
  List<Object?> get props => [mode, from, to];
}

/// One period's figures: totals, the chart's bars, and its completed rides.
class EarningsView extends Equatable {
  final PeriodStat totals;
  final List<PeriodStat> chart;
  /// Index of the bar for the picked day (single-day periods), else -1.
  final int focus;
  final List<RideRecord> rides;
  /// The server sent at most its limit of rides; there are more.
  final bool truncated;
  /// The server sent incentives by day (`incentive`); an older one did not,
  /// and then only the current period's rewards reached are known.
  final bool incentivesKnown;
  const EarningsView({required this.totals, this.chart = const [], this.focus = -1, this.rides = const [], this.truncated = false,
      this.incentivesKnown = false});
  @override
  List<Object?> get props => [totals, chart, focus, rides.map((r) => r.id).join(','), truncated, incentivesKnown];
}

abstract class EarningsEvent extends Equatable {
  @override List<Object?> get props => [];
}
/// Loads [period] (Today by default).
class LoadEarningsEvent extends EarningsEvent {
  final EarningsPeriod? period;
  LoadEarningsEvent([this.period]);
  @override List<Object?> get props => [period];
}

abstract class EarningsState extends Equatable {
  @override List<Object?> get props => [];
}
class EarningsInitial extends EarningsState {}
class EarningsLoading extends EarningsState {}
/// Another period is loading; the previous figures stay on screen.
class EarningsPeriodLoading extends EarningsState {
  final EarningsLoaded previous;
  final EarningsPeriod period;
  EarningsPeriodLoading(this.previous, this.period);
  @override List<Object?> get props => [previous, period];
}
class EarningsLoaded extends EarningsState {
  final PeriodStat today;
  final List<PeriodStat> weekly;   // last 7 days
  final List<PeriodStat> monthly;  // the current year, up to this month
  /// Incentive rewards reached in the current day / week / month
  /// (GET /auth/driver/incentives), by period.
  final Map<String, double> incentives;
  /// The period on screen and its figures. [view] is null when the server is
  /// older than the date-range earnings (then only Today / Week / Month from
  /// the buckets above, without the ride list).
  final EarningsPeriod? period;
  final EarningsView? view;
  EarningsLoaded({required this.today, required this.weekly, required this.monthly, this.incentives = const {}, this.period, this.view});
  EarningsLoaded withPeriod(EarningsPeriod p, EarningsView? v) =>
      EarningsLoaded(today: today, weekly: weekly, monthly: monthly, incentives: incentives, period: p, view: v);
  @override List<Object?> get props => [today, weekly, monthly, incentives, period, view];
}
/// The earnings could not be read. Not shown as ₹0: a driver who sees "₹0
/// today" after a day's work thinks the money is gone.
class EarningsError extends EarningsState {
  final String message;
  EarningsError(this.message);
  @override List<Object?> get props => [message];
}

const _dow = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
int _i(Object? v) => _d(v).round();

PeriodStat _stat(String label, String sub, Map? b, {bool current = false}) => PeriodStat(
  label: label, sub: sub, isCurrent: current,
  amount: _d(b?['earning']), rides: _i(b?['rides']),
  distanceKm: _d(b?['distanceKm']), durationMin: _i(b?['durationMin']),
  cash: _d(b?['cash']), online: _d(b?['online']),
  commission: _d(b?['commission']), tips: _d(b?['tips']), incentive: _d(b?['incentive']),
);

/// The Earnings screen's figures from GET /rides/driver/earnings.
///
/// The server buckets completed trips by the IST day of completedAt
/// (`breakdown`: today, days[7], months[this year]). [now] is the phone's
/// day, used only for labels. An older server without `breakdown` gives its
/// 7-day `daily` amounts (no split) and no months.
EarningsLoaded earningsFrom(Map<String, dynamic> res, {Map<String, double> incentives = const {}, DateTime? now}) {
  final n = now ?? DateTime.now();
  final b = res['breakdown'];
  if (b is Map) {
    final days = ((b['days'] as List?) ?? const []).whereType<Map>().toList();
    final weekly = <PeriodStat>[];
    for (var i = 0; i < days.length; i++) {
      final date = DateTime.tryParse('${days[i]['date']}');
      final isLast = i == days.length - 1;
      weekly.add(_stat(date != null ? _dow[date.weekday - 1] : '', date != null ? '${date.day}' : '',
          days[i], current: isLast));
    }
    final months = ((b['months'] as List?) ?? const []).whereType<Map>().toList();
    final monthly = <PeriodStat>[
      for (var i = 0; i < months.length; i++)
        _stat(_mon[(_i(months[i]['month']) - 1).clamp(0, 11)], '${months[i]['year'] ?? n.year}', months[i],
            current: i == months.length - 1),
    ];
    final todayDate = days.isNotEmpty ? DateTime.tryParse('${days.last['date']}') : null;
    final t = todayDate ?? n;
    return EarningsLoaded(
      today: _stat('Today', '${t.day} ${_mon[t.month - 1]}', b['today'] as Map?, current: true),
      weekly: weekly,
      monthly: monthly,
      incentives: incentives,
    );
  }
  // Older server: amounts only.
  final daily = ((res['daily'] as List?) ?? const []).whereType<Map>().toList();
  final weekly = <PeriodStat>[];
  for (var i = 0; i < 7; i++) {
    final day = n.subtract(Duration(days: 6 - i));
    final row = i < daily.length ? daily[i] : null;
    weekly.add(PeriodStat(
      label: _dow[day.weekday - 1], sub: '${day.day}', isCurrent: i == 6,
      amount: _d(row?['amount']), rides: _i(row?['rides']), distanceKm: _d(row?['distance']),
    ));
  }
  final monthly = [
    for (var m = 1; m <= n.month; m++) PeriodStat(label: _mon[m - 1], sub: '${n.year}', isCurrent: m == n.month),
  ];
  final todayRow = weekly.last;
  return EarningsLoaded(
    today: PeriodStat(label: 'Today', sub: '${n.day} ${_mon[n.month - 1]}', isCurrent: true,
        amount: todayRow.amount, rides: todayRow.rides, distanceKm: todayRow.distanceKm),
    weekly: weekly,
    monthly: monthly,
    incentives: incentives,
  );
}

PeriodStat _rangeDay(Map b, {bool current = false}) {
  final date = DateTime.tryParse('${b['date']}');
  return PeriodStat(
    label: date != null ? _dow[date.weekday - 1] : '', sub: date != null ? '${date.day}' : '',
    date: '${b['date'] ?? ''}', isCurrent: current,
    amount: _d(b['earning']), rides: _i(b['rides']), distanceKm: _d(b['distanceKm']), durationMin: _i(b['durationMin']),
    cash: _d(b['cash']), online: _d(b['online']), commission: _d(b['commission']), tips: _d(b['tips']),
    incentive: _d(b['incentive']),
  );
}

/// [period]'s figures from GET /rides/driver/earnings?from&to -> `range`
/// (null when the server sent none - an older server).
///
/// A single day was asked with the 6 days before it: its totals are its own
/// bucket, its rides those completed on that IST day, and the chart the 7
/// days. A range longer than two months is charted by month.
EarningsView? earningsViewFrom(Map<String, dynamic> res, EarningsPeriod period) {
  final r = res['range'];
  if (r is! Map) return null;
  final days = ((r['days'] as List?) ?? const []).whereType<Map>().toList();
  final rides = rideRecordsFrom(r['rides']);
  final truncated = r['ridesTruncated'] == true;
  final incentivesKnown = days.any((b) => b.containsKey('incentive')) || (r['totals'] is Map && (r['totals'] as Map).containsKey('incentive'));
  final focusDate = ymd(period.to);
  var chart = [for (final b in days) _rangeDay(b, current: period.single && '${b['date']}' == focusDate)];
  if (period.single) {
    final i = chart.indexWhere((d) => d.date == focusDate);
    final totals = i >= 0 ? chart[i] : PeriodStat(label: '', sub: '', date: focusDate);
    return EarningsView(
      totals: totals, chart: chart, focus: i,
      rides: rides.where((x) => x.completedAt != null && istYmd(x.completedAt!) == focusDate).toList(),
      truncated: truncated,
      incentivesKnown: incentivesKnown,
    );
  }
  var totals = const PeriodStat(label: '', sub: '');
  for (final d in chart) {
    totals = totals + d;
  }
  if (r['totals'] is Map) totals = _stat('', '', r['totals'] as Map);
  if (chart.length > 62) {
    // By month: "Jan 2026", ...
    final byMonth = <String, PeriodStat>{};
    for (final d in chart) {
      final key = d.date.length >= 7 ? d.date.substring(0, 7) : '';
      final m = int.tryParse(key.length == 7 ? key.substring(5) : '') ?? 1;
      byMonth[key] = (byMonth[key] ?? PeriodStat(label: _mon[(m - 1).clamp(0, 11)], sub: key.length >= 4 ? key.substring(0, 4) : '', date: key)) + d;
    }
    chart = byMonth.values.toList();
  }
  return EarningsView(totals: totals, chart: chart, rides: rides, truncated: truncated, incentivesKnown: incentivesKnown);
}

/// Incentive rewards reached so far, by period ('day' | 'week' | 'month').
Map<String, double> incentivesReached(Map<String, dynamic> res) {
  final out = <String, double>{};
  for (final r in ((res['incentives'] as List?) ?? const []).whereType<Map>()) {
    if (r['achieved'] != true) continue;
    final p = (r['period'] ?? 'day').toString();
    out[p] = (out[p] ?? 0) + _d(r['reward']);
  }
  return out;
}

class EarningsBloc extends Bloc<EarningsEvent, EarningsState> {
  EarningsBloc() : super(EarningsInitial()) {
    on<LoadEarningsEvent>(_onLoad);
  }

  /// The last loaded figures, kept on screen while another period loads.
  EarningsLoaded? _last;

  Future<void> _onLoad(LoadEarningsEvent e, Emitter emit) async {
    final period = e.period ?? EarningsPeriod.today();
    final last = _last;
    emit(last == null ? EarningsLoading() : EarningsPeriodLoading(last, period));
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.get('/rides/driver/earnings?from=${period.queryFrom}&to=${period.queryTo}');
    } catch (_) {
      emit(EarningsError('Could not load your earnings. Check your internet and try again.'.tr));
      return;
    }
    if (res['error'] != null) {
      emit(EarningsError('Could not load your earnings: {e}'.trf({'e': res['error']})));
      return;
    }
    // Incentives are extra: when they cannot be read the earnings still show.
    var incentives = const <String, double>{};
    try {
      final inc = await DriverApiService.getIncentives();
      if (inc['error'] == null) incentives = incentivesReached(inc);
    } catch (_) {}
    final base = earningsFrom(res, incentives: incentives);
    emit(_last = base.withPeriod(period, earningsViewFrom(res, period)));
  }
}
