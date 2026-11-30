import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

/// "5m ago", "3h ago", "2d ago" — how long since [t].
String timeAgo(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return 'just now'.tr;
  if (d.inMinutes < 60) return '{n}m ago'.trf({'n': d.inMinutes});
  if (d.inHours < 24) return '{n}h ago'.trf({'n': d.inHours});
  return '{n}d ago'.trf({'n': d.inDays});
}

/// Share of offers accepted in the server's rolling 24 h window
/// (profile `dispatchStats`), as a whole percent. Null when nothing was
/// offered yet — then there is no rate to show, not a made-up 100%.
int? acceptanceRate(Object? dispatchStats) {
  if (dispatchStats is! Map) return null;
  final offers = dispatchStats['offers'];
  final accepts = dispatchStats['accepts'];
  if (offers is! num || offers <= 0 || accepts is! num) return null;
  return (accepts / offers * 100).round().clamp(0, 100);
}

/// "1 ride" / "4 rides".
String ridesCount(String n) => n == '1' ? '1 ride'.tr : '{n} rides'.trf({'n': n});

/// The driver's most recent completed ride, from GET /rides/driver/history.
class LastTrip {
  /// What the driver kept (driverEarning) when the server recorded it,
  /// otherwise the fare — [isEarning] says which.
  final num amount;
  final bool isEarning;
  final DateTime? at;
  /// The history row itself, for its detail page.
  final Map<String, dynamic>? ride;
  const LastTrip({required this.amount, required this.isEarning, this.at, this.ride});

  /// The newest completed ride in a history reply; null when there is none.
  static LastTrip? fromHistory(Map<String, dynamic> res) {
    for (final r in ((res['rides'] as List?) ?? const []).whereType<Map>()) {
      if (r['status'] != 'completed') continue;
      final earn = r['driverEarning'];
      final fare = r['totalFare'] ?? r['fare'];
      final isEarning = earn is num && earn > 0;
      return LastTrip(
        amount: isEarning ? earn : (fare is num ? fare : 0),
        isEarning: isEarning,
        at: DateTime.tryParse('${r['completedAt'] ?? r['createdAt'] ?? ''}')?.toLocal(),
        ride: Map<String, dynamic>.from(r),
      );
    }
    return null;
  }
}

/// One pill in the island's stat row.
class IslandStat {
  final String id, label, value, sub;
  final IconData icon;
  final Color tint;
  const IslandStat(this.id, this.label, this.value, this.sub, this.icon, this.tint);
}

String _rupees(num v) => '₹${v.round()}';

/// The island's stats, all from what the app already reads: the earnings
/// summary, the newest history row, the wallet and the profile. A figure not
/// known yet reads "…", one that does not exist reads "—"; none is invented.
List<IslandStat> islandStats({
  required Map<String, String> summary,
  LastTrip? lastTrip,
  bool lastTripLoading = false,
  double? walletBalance,
  Object? dispatchStats,
  String rating = '',
  DateTime? now,
}) {
  final todayRides = summary['todayRides'];
  final rate = acceptanceRate(dispatchStats);
  final r = double.tryParse(rating) ?? 0;
  return [
    IslandStat('today', 'Today'.tr, summary['today']?.replaceAll(' ', '') ?? '…',
        todayRides == null ? 'earned'.tr : ridesCount(todayRides),
        Icons.today_rounded, const Color(0xFF34C759)),
    IslandStat('last', 'Last ride'.tr,
        lastTripLoading ? '…' : (lastTrip == null ? '—' : _rupees(lastTrip.amount)),
        lastTripLoading
            ? 'loading'.tr
            : lastTrip == null
                ? 'No rides yet'.tr
                : (lastTrip.at != null ? timeAgo(lastTrip.at!, now: now) : (lastTrip.isEarning ? 'earned'.tr : 'fare'.tr)),
        Icons.history_rounded, const Color(0xFF64D2FF)),
    IslandStat('week', 'This week'.tr, summary['week'] ?? '…', 'last 7 days'.tr,
        Icons.date_range_rounded, const Color(0xFFBF5AF2)),
    IslandStat('wallet', 'Wallet'.tr, walletBalance == null ? '…' : '₹${walletBalance.toStringAsFixed(0)}',
        walletBalance == null ? 'loading'.tr : (walletBalance <= 0 ? 'top up'.tr : 'balance'.tr),
        Icons.account_balance_wallet_rounded,
        walletBalance != null && walletBalance <= 0 ? const Color(0xFFFF453A) : const Color(0xFFFFD60A)),
    if (rate != null)
      IslandStat('accept', 'Acceptance'.tr, '$rate%', 'last 24 h'.tr, Icons.task_alt_rounded, const Color(0xFF30D158))
    else
      IslandStat('rating', 'Rating'.tr, r > 0 ? r.toStringAsFixed(1) : '—', r > 0 ? 'from riders'.tr : 'no ratings yet'.tr,
          Icons.star_rounded, const Color(0xFFFF9F0A)),
  ];
}

/// Where each tap on the open island goes.
class IslandActions {
  /// Today's earnings (the big figure) and "This week" → Earnings.
  final VoidCallback? onEarnings;
  /// Today's rides count → the Rides tab.
  final VoidCallback? onRides;
  /// The wallet pill → Wallet.
  final VoidCallback? onWallet;
  /// The last-ride pill → that ride's detail page.
  final void Function(LastTrip last)? onLastRide;
  /// Acceptance / rating pills → a short explainer.
  final void Function(String id)? onExplain;
  const IslandActions({this.onEarnings, this.onRides, this.onWallet, this.onLastRide, this.onExplain});
}

/// The black capsule at the top of the home map, iPhone Dynamic Island style:
/// "₹356 Today" collapsed; tapped, it grows into a rounded island with today's
/// earning, a scrollable row of real stats and a Top up action — and every
/// part of it opens the matching screen.
class DriverIsland extends StatefulWidget {
  final Map<String, String> summary;
  final bool loaded;
  final bool open;
  final VoidCallback? onToggle;
  final VoidCallback onTopUp;
  final VoidCallback onSeeEarnings;
  final IslandActions actions;
  final double? walletBalance;
  final Object? dispatchStats;
  final String rating;
  /// The driver is online (a green dot on the capsule).
  final bool online;
  /// Width the island grows to when open.
  final double fullWidth;
  /// Width of the collapsed capsule.
  final double collapsedWidth;
  const DriverIsland({
    super.key,
    required this.summary,
    required this.loaded,
    required this.open,
    required this.onToggle,
    required this.onTopUp,
    required this.onSeeEarnings,
    required this.fullWidth,
    this.actions = const IslandActions(),
    this.collapsedWidth = 168,
    this.walletBalance,
    this.dispatchStats,
    this.rating = '',
    this.online = false,
  });

  @override
  State<DriverIsland> createState() => _DriverIslandState();
}

class _DriverIslandState extends State<DriverIsland> {
  LastTrip? _last;
  bool _lastLoading = false;
  bool _lastTried = false;

  @override
  void initState() {
    super.initState();
    // The island can be built already open (a new element when it expands):
    // load then too, or "Last ride" would sit on "loading" for good.
    if (widget.open) WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _loadLastTrip(); });
  }

  @override
  void didUpdateWidget(covariant DriverIsland old) {
    super.didUpdateWidget(old);
    // Fresh each time it opens: a ride finished since the last look shows.
    if (widget.open && !old.open) _loadLastTrip();
  }

  Future<void> _loadLastTrip() async {
    if (_lastLoading) return;
    setState(() => _lastLoading = !_lastTried);
    try {
      final res = await DriverApiService.getTripHistory(page: 1, limit: 5);
      if (!mounted) return;
      if (res['error'] == null) _last = LastTrip.fromHistory(res);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _lastLoading = false;
      _lastTried = true;
    });
  }

  static const _curve = Curves.easeOutCubic;
  static const _dur = Duration(milliseconds: 420);

  @override
  Widget build(BuildContext context) {
    final open = widget.open;
    final w = open ? widget.fullWidth : widget.collapsedWidth.clamp(0.0, widget.fullWidth);
    return Semantics(
      button: true,
      label: open ? 'Close today\'s stats'.tr : 'Today\'s earnings, open stats'.tr,
      child: AnimatedContainer(
        key: const ValueKey('driver_island'),
        duration: _dur,
        curve: _curve,
        width: w,
        decoration: BoxDecoration(
          // Near-black with a faint top sheen, like the hardware island.
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF1A1A1C), Color(0xFF000000)],
          ),
          borderRadius: BorderRadius.circular(open ? 30 : 26),
          border: Border.all(color: Colors.white.withValues(alpha: open ? 0.10 : 0.07)),
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: open ? 0.38 : 0.24),
                blurRadius: open ? 28 : 12, offset: Offset(0, open ? 12 : 4)),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        // The content is laid out at its final width and clipped while the
        // capsule grows or shrinks around it, so nothing reflows mid-animation.
        child: AnimatedSize(
          duration: _dur,
          curve: _curve,
          alignment: Alignment.topCenter,
          child: ConstraintsTransformBox(
            constraintsTransform: ConstraintsTransformBox.widthUnconstrained,
            alignment: Alignment.topCenter,
            clipBehavior: Clip.hardEdge,
            // Each face keeps its own width while the other fades out, so the
            // open layout is never squeezed into the capsule (or vice versa).
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              layoutBuilder: (cur, prev) => Stack(alignment: Alignment.topCenter, clipBehavior: Clip.hardEdge, children: [
                ...prev,
                if (cur != null) cur,
              ]),
              child: open
                  ? SizedBox(key: const ValueKey('face_open'), width: widget.fullWidth, child: _expanded())
                  : SizedBox(key: const ValueKey('face_closed'), width: widget.collapsedWidth.clamp(0.0, widget.fullWidth),
                      child: _collapsed()),
            ),
          ),
        ),
      ),
    );
  }

  Widget _onlineDot() => Container(
        key: const ValueKey('island_online_dot'),
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: const Color(0xFF30D158),
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: const Color(0xFF30D158).withValues(alpha: 0.7), blurRadius: 6, spreadRadius: 1)],
        ),
      );

  Widget _collapsed() => InkWell(
    key: const ValueKey('island_collapsed'),
    onTap: widget.onToggle,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      child: Row(mainAxisSize: MainAxisSize.max, mainAxisAlignment: MainAxisAlignment.center, children: [
        if (widget.online) ...[_onlineDot(), const SizedBox(width: 8)],
        Flexible(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(widget.loaded ? (widget.summary['today'] ?? '₹ 0') : '…', maxLines: 1,
                  style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900,
                      letterSpacing: -0.3)),
            ),
            Text('Today'.tr, maxLines: 1, style: const TextStyle(color: Colors.white60, fontSize: 10.5, fontWeight: FontWeight.w700,
                letterSpacing: 0.4)),
          ]),
        ),
        const SizedBox(width: 4),
        const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white70, size: 18),
      ]),
    ),
  );

  void _tapStat(IslandStat s) {
    final a = widget.actions;
    switch (s.id) {
      case 'today':
      case 'week':
        (a.onEarnings ?? widget.onSeeEarnings)();
      case 'last':
        final last = _last;
        if (last != null) a.onLastRide?.call(last);
      case 'wallet':
        if (a.onWallet != null) {
          a.onWallet!();
        } else {
          widget.onTopUp();
        }
      case 'accept':
      case 'rating':
        a.onExplain?.call(s.id);
    }
  }

  Widget _expanded() {
    final stats = islandStats(
      summary: widget.summary,
      lastTrip: _last,
      lastTripLoading: _lastLoading || !_lastTried,
      walletBalance: widget.walletBalance,
      dispatchStats: widget.dispatchStats,
      rating: widget.rating,
    );
    final rides = widget.summary['todayRides'];
    final dist = widget.summary['totalDistance'];
    return Padding(
      key: const ValueKey('island_expanded'),
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 8),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Expanded(
            // Today's figure → the Earnings page.
            child: InkWell(
              key: const ValueKey('island_today'),
              borderRadius: BorderRadius.circular(14),
              onTap: widget.actions.onEarnings ?? widget.onSeeEarnings,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  if (widget.online) ...[_onlineDot(), const SizedBox(width: 7)],
                  Flexible(
                    child: Text('TODAY\'S EARNINGS'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white54, fontSize: 10.5, fontWeight: FontWeight.w800,
                            letterSpacing: 1.6)),
                  ),
                ]),
                const SizedBox(height: 2),
                Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text((widget.summary['today'] ?? '₹ 0').replaceAll(' ', ''), maxLines: 1,
                          style: const TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.w900,
                              letterSpacing: -1, height: 1.1)),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right_rounded, color: Colors.white38, size: 22),
                ]),
              ]),
            ),
          ),
          const SizedBox(width: 10),
          Material(
            color: Colors.white,
            shape: const StadiumBorder(),
            child: InkWell(
              key: const ValueKey('island_top_up'),
              customBorder: const StadiumBorder(),
              onTap: widget.onTopUp,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.add_rounded, size: 18, color: Colors.black),
                  const SizedBox(width: 4),
                  Text('Top up'.tr, maxLines: 1,
                      style: const TextStyle(color: Colors.black, fontSize: 13.5, fontWeight: FontWeight.w900)),
                ]),
              ),
            ),
          ),
        ]),
        if (rides != null || dist != null) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            if (rides != null)
              _chip(
                key: const ValueKey('island_rides'),
                icon: Icons.local_taxi_rounded,
                text: ridesCount(rides),
                onTap: widget.actions.onRides,
              ),
            if (dist != null) _chip(icon: Icons.route_rounded, text: dist),
          ]),
        ],
        const SizedBox(height: 12),
        SizedBox(
          height: 84,
          child: ListView.separated(
            key: const ValueKey('island_stats'),
            scrollDirection: Axis.horizontal,
            itemCount: stats.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) => _pill(stats[i]),
          ),
        ),
        const SizedBox(height: 4),
        Row(children: [
          Flexible(
            child: TextButton.icon(
              key: const ValueKey('island_see_earnings'),
              onPressed: widget.actions.onEarnings ?? widget.onSeeEarnings,
              style: TextButton.styleFrom(foregroundColor: Colors.white70, padding: const EdgeInsets.symmetric(horizontal: 6)),
              icon: const Icon(Icons.insights_rounded, size: 18),
              label: Text('See earnings'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          const Spacer(),
          IconButton(
            key: const ValueKey('island_close'),
            tooltip: 'Close'.tr,
            onPressed: widget.onToggle,
            icon: const Icon(Icons.keyboard_arrow_up_rounded, color: Colors.white70),
          ),
        ]),
      ]),
    );
  }

  Widget _chip({Key? key, required IconData icon, required String text, VoidCallback? onTap}) => Material(
    key: key,
    color: Colors.white.withValues(alpha: 0.09),
    shape: const StadiumBorder(),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: Colors.white70),
          const SizedBox(width: 5),
          Text(text, maxLines: 1, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
          if (onTap != null) ...[
            const SizedBox(width: 2),
            const Icon(Icons.chevron_right_rounded, size: 15, color: Colors.white54),
          ],
        ]),
      ),
    ),
  );

  Widget _pill(IslandStat s) => Material(
    key: ValueKey('island_stat_${s.id}'),
    color: const Color(0xFF1C1C1E),
    borderRadius: BorderRadius.circular(18),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _tapStat(s),
      child: Container(
        width: 118,
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [s.tint.withValues(alpha: 0.10), Colors.transparent],
          ),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
          Row(children: [
            Icon(s.icon, size: 14, color: s.tint),
            const SizedBox(width: 5),
            Expanded(
              child: Text(s.label.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 9.5, fontWeight: FontWeight.w800,
                      letterSpacing: 1.1)),
            ),
            const Icon(Icons.chevron_right_rounded, size: 14, color: Colors.white30),
          ]),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(s.value, maxLines: 1,
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900, letterSpacing: -0.4)),
          ),
          Text(s.sub, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: s.tint.withValues(alpha: 0.9), fontSize: 11, fontWeight: FontWeight.w700)),
        ]),
      ),
    ),
  );
}

/// The short explainer behind the island's Acceptance (or Rating) pill.
Future<void> showIslandExplainer(BuildContext context, String id, {int? rate, String rating = ''}) {
  final isAccept = id == 'accept';
  final r = double.tryParse(rating) ?? 0;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Cap.surface,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (c) => SafeArea(
      child: Padding(
        key: ValueKey('island_explainer_$id'),
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Center(child: CapSheetHandle()),
          const SizedBox(height: 14),
          Row(children: [
            Icon(isAccept ? Icons.task_alt_rounded : Icons.star_rounded, color: isAccept ? Cap.green : Cap.amber, size: 26),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isAccept
                    ? (rate == null ? 'Acceptance rate'.tr : 'Acceptance rate: {n}%'.trf({'n': rate}))
                    : (r > 0 ? 'Your rating: {r}'.trf({'r': r.toStringAsFixed(1)}) : 'Your rating'.tr),
                style: Cap.title(size: 19),
              ),
            ),
          ]),
          const SizedBox(height: 10),
          Text(
            isAccept
                ? 'The share of ride requests offered to you in the last 24 hours that you accepted. '
                        'Accepting more keeps you first in line for nearby requests; rejecting many in a short time '
                        'pauses new requests for a while.'
                    .tr
                : 'The average of the stars riders gave you after their rides. Arriving on time, a clean vehicle '
                        'and a safe, polite ride raise it.'
                    .tr,
            style: Cap.body(size: 14, weight: FontWeight.w500, color: Cap.muted),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(onPressed: () => Navigator.pop(c), child: Text('OK'.tr)),
          ),
        ]),
      ),
    ),
  );
}

/// Red low-balance / top-up banner on the home map: red gradient, white icon
/// and text, a white "Top up" pill.
class TopUpBanner extends StatelessWidget {
  final bool negative;
  final VoidCallback onTap;
  final VoidCallback onTopUp;
  const TopUpBanner({super.key, required this.negative, required this.onTap, required this.onTopUp});

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('top_up_banner'),
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xFFE53935), Color(0xFFB71C1C)],
      ),
      borderRadius: BorderRadius.circular(Cap.radius + 2),
      boxShadow: [BoxShadow(color: const Color(0xFFB71C1C).withValues(alpha: 0.35), blurRadius: 16, offset: const Offset(0, 6))],
    ),
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(Cap.radius + 2),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Row(children: [
            Container(
              width: 38, height: 38,
              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.account_balance_wallet_rounded, color: Colors.white, size: 21),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(negative ? 'Cash rides paused'.tr : 'Low wallet balance'.tr,
                    style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w900)),
                const SizedBox(height: 2),
                Text(negative
                        ? 'Wallet negative — cash rides are paused. Recharge to get cash rides again; '
                                'online and wallet rides still come.'
                            .tr
                        : 'Your wallet balance is low. Please recharge to continue'.tr,
                    maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.35, fontWeight: FontWeight.w500)),
              ]),
            ),
            const SizedBox(width: 8),
            Material(
              color: Colors.white,
              shape: const StadiumBorder(),
              child: InkWell(
                key: const ValueKey('banner_top_up'),
                customBorder: const StadiumBorder(),
                onTap: onTopUp,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Text('Top up'.tr, style: const TextStyle(color: Color(0xFFB71C1C), fontSize: 13, fontWeight: FontWeight.w900)),
                ),
              ),
            ),
          ]),
        ),
      ),
    ),
  );
}
