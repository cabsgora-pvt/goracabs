import 'package:flutter/material.dart';
import '../../../config/app_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import 'captain_pass_page.dart' show passServicesLabel;
import '../../../widgets/captain_ui/captain_ui.dart';

/// One vehicle type's fares in the driver's zone (GET /auth/driver/ratecard).
class RateCard {
  final String vehicleType, imageUrl;
  final num baseFare, perKm, perMin, minFare, baseKm, waitingPerMin, freeWaitMin, commissionPercent;
  final bool isMine;
  final List<Map<String, dynamic>> rentals;
  final Map<String, dynamic>? outstation, delivery, hire;
  const RateCard({
    required this.vehicleType, this.imageUrl = '', this.baseFare = 0, this.perKm = 0, this.perMin = 0, this.minFare = 0,
    this.baseKm = 2, this.waitingPerMin = 0, this.freeWaitMin = 5, this.commissionPercent = 20, this.isMine = false,
    this.rentals = const [], this.outstation, this.delivery, this.hire,
  });

  static num _n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

  factory RateCard.fromJson(Map<String, dynamic> c) {
    final other = c['other'] is Map ? Map<String, dynamic>.from(c['other'] as Map) : const <String, dynamic>{};
    Map<String, dynamic>? m(String k) => other[k] is Map ? Map<String, dynamic>.from(other[k] as Map) : null;
    return RateCard(
      vehicleType: (c['vehicleType'] ?? 'Vehicle').toString(),
      imageUrl: (c['imageUrl'] ?? '').toString(),
      baseFare: _n(c['baseFare']), perKm: _n(c['perKm']), perMin: _n(c['perMin']), minFare: _n(c['minFare']),
      // Older servers send only the four rates: the app's own defaults then
      // (the same as the server's: 2 km in the base fare, 5 free minutes).
      baseKm: c['baseKm'] is num ? c['baseKm'] as num : 2,
      waitingPerMin: _n(c['waitingPerMin']),
      freeWaitMin: c['freeWaitMin'] is num ? c['freeWaitMin'] as num : 5,
      commissionPercent: c['commissionPercent'] is num ? c['commissionPercent'] as num : -1,
      isMine: c['isMine'] == true,
      rentals: ((other['rental'] as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList(),
      outstation: m('outstation'), delivery: m('delivery'), hire: m('hire_driver'),
    );
  }

  /// The taxi fare for [km] / [min] as the server prices it: base fare, then
  /// per km beyond the first [baseKm], plus per minute — at least [minFare].
  num fareFor(num km, num min) {
    final f = baseFare + (km - baseKm).clamp(0, double.infinity) * perKm + min * perMin;
    return (f < minFare ? minFare : f).round();
  }
}

/// What the driver keeps of [fare] at [percent] commission (rounded like the
/// server: commission = round(fare × % / 100)).
num earningAfter(num fare, num percent) => fare - (fare * percent / 100).round();

class RateCardPage extends StatefulWidget {
  static const route = '/rate-card';
  const RateCardPage({super.key});
  @override
  State<RateCardPage> createState() => _RateCardPageState();
}

class _RateCardPageState extends State<RateCardPage> {
  bool _loading = true;
  String? _error;
  String _zone = '';
  List<RateCard> _cards = [];
  /// Captain Pass commission while one is active (null = none).
  num? _passPercent;
  /// The services the pass applies to ([] = all). The cards show taxi fares,
  /// so the pass rate replaces the commission there only if it covers taxi.
  List<String> _passServices = const [];
  bool get _passOnTaxi => _passPercent != null && (_passServices.isEmpty || _passServices.contains('taxi'));
  /// Vehicle type name (lower-case) → its admin-uploaded image, for the card
  /// icons. Every card used to show the same car — a bike and an auto alike.
  Map<String, String> _images = {};

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final r = await DriverApiService.getRateCard();
      if (r['error'] != null) {
        _error = r['error'].toString();
      } else {
        _zone = (r['zone'] ?? '').toString();
        _cards = ((r['cards'] as List?) ?? []).whereType<Map>().map((e) => RateCard.fromJson(Map<String, dynamic>.from(e))).toList();
        final pass = r['pass'];
        _passPercent = pass is Map && pass['active'] == true && pass['commissionPercent'] is num ? pass['commissionPercent'] as num : null;
        _passServices = pass is Map ? ((pass['services'] as List?) ?? const []).map((e) => '$e').toList() : const [];
      }
    } catch (_) {
      _error = 'Could not load the rate card. Check your internet and try again.'.tr;
    }
    try {
      final types = await DriverApiService.getVehicleTypes();
      _images = {
        for (final t in types)
          if ((t['imageUrl'] ?? '').toString().trim().isNotEmpty)
            (t['name'] ?? '').toString().trim().toLowerCase(): AppConfig.imageUrl((t['imageUrl'] as String).trim()),
      };
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  static IconData iconFor(String type) {
    final s = type.toLowerCase();
    if (s.contains('bike') || s.contains('moto') || s.contains('scooter')) return Icons.two_wheeler;
    if (s.contains('auto') || s.contains('rickshaw')) return Icons.electric_rickshaw;
    if (s.contains('truck') || s.contains('tempo')) return Icons.local_shipping;
    if (s.contains('suv') || s.contains('xl')) return Icons.airport_shuttle;
    return Icons.directions_car;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Rate card'.tr),
      backgroundColor: Cap.tile,
      body: _loading
          ? const AppLoader()
          : _error != null
              ? CapEmpty(icon: Icons.cloud_off_rounded, title: _error!,
                  action: CapButton(label: 'Retry'.tr, icon: Icons.refresh_rounded, height: 46, onPressed: _load))
              : _cards.isEmpty
                  ? CapEmpty(icon: Icons.receipt_long_rounded, title: 'No rate card set for your zone yet'.tr)
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView(padding: const EdgeInsets.all(16), children: [
                        if (_zone.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10, left: 2),
                            child: Row(children: [
                              Icon(Icons.location_on_rounded, size: 18, color: Cap.accent),
                              const SizedBox(width: 4),
                              Expanded(child: Text('Fares in {zone}'.trf({'zone': _zone}), style: Cap.body(size: 14, weight: FontWeight.w800))),
                            ]),
                          ),
                        if (_passPercent != null)
                          Container(
                            key: const ValueKey('rate_pass_note'),
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(color: AppColors.green.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(14)),
                            child: Row(children: [
                              const Icon(Icons.workspace_premium_rounded, color: AppColors.green, size: 20),
                              const SizedBox(width: 8),
                              Expanded(child: Text(_passServices.isEmpty
                                      ? 'Your Captain Pass is active: you pay {p}% commission instead.'.trf({'p': _passPercent})
                                      : 'Your Captain Pass is active: you pay {p}% commission on {list} rides.'
                                          .trf({'p': _passPercent, 'list': passServicesLabel(_passServices)}),
                                  style: Cap.body(size: 12.5, weight: FontWeight.w700, color: AppColors.green))),
                            ]),
                          ),
                        for (final c in _cards) ...[
                          _rateCard(c),
                          const SizedBox(height: 12),
                        ],
                      ]),
                    ),
    );
  }

  Widget _vehicleIcon(RateCard c) {
    final icon = Icon(iconFor(c.vehicleType), color: Cap.ink, size: 26);
    final url = _images[c.vehicleType.trim().toLowerCase()] ??
        (c.imageUrl.isNotEmpty ? AppConfig.imageUrl(c.imageUrl) : '');
    return Container(
      width: 52, height: 52,
      decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(14)),
      child: url.isEmpty
          ? icon
          : Padding(padding: const EdgeInsets.all(5),
              child: Image.network(url, fit: BoxFit.contain, errorBuilder: (_, __, ___) => icon)),
    );
  }

  Widget _rateCard(RateCard c) {
    String rs(num v) => '₹${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1)}';
    final pass = _passOnTaxi ? _passPercent : null;
    final pct = pass ?? (c.commissionPercent >= 0 ? c.commissionPercent : null);
    Widget tile(String label, String value, IconData icon) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(12)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 16, color: Cap.accent),
              const SizedBox(height: 6),
              FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                  child: Text(value, maxLines: 1, style: Cap.body(size: 15, weight: FontWeight.w900))),
              Text(label, maxLines: 2, style: Cap.caption(size: 11)),
            ]),
          ),
        );
    // "How your fare is calculated": a 5 km / 15 min ride.
    const km = 5, min = 15;
    final fare = c.fareFor(km, min);
    final kmPart = ((km - c.baseKm).clamp(0, km)) * c.perKm;
    final minPart = min * c.perMin;
    final rawFare = c.baseFare + kmPart + minPart;
    return Container(
      key: ValueKey('rate_card_${c.vehicleType}'),
      decoration: BoxDecoration(
        color: Cap.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: c.isMine ? Cap.accent : Cap.divider.withValues(alpha: 0.8), width: c.isMine ? 1.8 : 1),
        boxShadow: Cap.softShadow,
      ),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _vehicleIcon(c),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.vehicleType, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 16.5, weight: FontWeight.w900)),
            Text('Taxi rides'.tr, style: Cap.caption(size: 12)),
          ])),
          if (c.isMine) CapChip('Your vehicle'.tr, color: Cap.accent, icon: Icons.check_circle_rounded),
        ]),
        const SizedBox(height: 14),
        Row(children: [
          tile('Base fare (first {km} km)'.trf({'km': c.baseKm}), rs(c.baseFare), Icons.flag_rounded),
          const SizedBox(width: 8),
          tile('Per km after that'.tr, rs(c.perKm), Icons.route_rounded),
          const SizedBox(width: 8),
          tile('Per minute'.tr, rs(c.perMin), Icons.timer_outlined),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          tile('Minimum fare'.tr, rs(c.minFare), Icons.vertical_align_bottom_rounded),
          const SizedBox(width: 8),
          tile(c.waitingPerMin > 0 ? 'Waiting / min (after {m} min free)'.trf({'m': c.freeWaitMin}) : 'Waiting'.tr,
              c.waitingPerMin > 0 ? rs(c.waitingPerMin) : '—', Icons.hourglass_bottom_rounded),
          const SizedBox(width: 8),
          tile(pass != null ? 'Commission (Captain Pass)'.tr : 'Gora commission'.tr, pct == null ? '—' : '$pct%', Icons.percent_rounded),
        ]),
        ..._otherServices(c, rs),
        const SizedBox(height: 14),
        // How a fare is worked out
        Container(
          key: ValueKey('rate_example_${c.vehicleType}'),
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(12)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('How your fare is calculated'.tr, style: Cap.body(size: 13.5, weight: FontWeight.w900)),
            const SizedBox(height: 6),
            Text('Example: a {km} km ride that takes {min} min'.trf({'km': km, 'min': min}), style: Cap.caption(size: 12)),
            const SizedBox(height: 8),
            _exLine('Base fare'.tr, rs(c.baseFare)),
            _exLine('{n} km × {r}'.trf({'n': (km - c.baseKm).clamp(0, km), 'r': rs(c.perKm)}), rs(kmPart)),
            _exLine('{n} min × {r}'.trf({'n': min, 'r': rs(c.perMin)}), rs(minPart)),
            if (rawFare < c.minFare) _exLine('Raised to the minimum fare'.tr, rs(c.minFare)),
            Divider(color: Cap.divider, height: 14),
            _exLine('Rider pays'.tr, rs(fare), bold: true),
            if (pct != null) ...[
              _exLine('Gora commission ({p}%)'.trf({'p': pct}), '− ${rs(fare - earningAfter(fare, pct))}'),
              _exLine('You get'.tr, rs(earningAfter(fare, pct)), bold: true, color: AppColors.green),
            ],
            const SizedBox(height: 4),
            Text('Tips are 100% yours. Tolls are paid by the rider.'.tr, style: Cap.caption(size: 11)),
          ]),
        ),
      ]),
    );
  }

  List<Widget> _otherServices(RateCard c, String Function(num) rs) {
    final rows = <(String, String)>[];
    for (final r in c.rentals) {
      final night = RateCard._n(r['nightCharge']);
      rows.add((
        'Rental {h} h / {km} km'.trf({'h': r['hours'], 'km': r['km']}),
        '${rs(RateCard._n(r['price']))}${night > 0 ? ' · ${'night'.tr} +${rs(night)}' : ''}',
      ));
    }
    final o = c.outstation;
    if (o != null) {
      final nh = RateCard._n(o['nightHaltCharge']);
      rows.add(('Outstation'.tr, '${rs(RateCard._n(o['perKm']))}/km${nh > 0 ? ' · ${'night halt'.tr} ${rs(nh)}' : ''}'));
    }
    final d = c.delivery;
    if (d != null) {
      final kg = RateCard._n(d['perKg']);
      rows.add(('Parcel'.tr, '${rs(RateCard._n(d['baseFare']))} + ${rs(RateCard._n(d['perKm']))}/km${kg > 0 ? ' + ${rs(kg)}/kg' : ''}'));
    }
    final h = c.hire;
    if (h != null) rows.add(('Hire a driver'.tr, '${rs(RateCard._n(h['perHour']))}/${'hour'.tr}'));
    if (rows.isEmpty) return const [];
    return [
      const SizedBox(height: 12),
      Text('OTHER SERVICES'.tr, style: Cap.overline(size: 10.5)),
      const SizedBox(height: 4),
      for (final (k, v) in rows) _exLine(k, v),
    ];
  }

  Widget _exLine(String k, String v, {bool bold = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.5),
        child: Row(children: [
          Expanded(child: Text(k, style: bold ? Cap.body(size: 13, weight: FontWeight.w800, color: color) : Cap.caption(size: 12.5))),
          const SizedBox(width: 8),
          Text(v, style: Cap.body(size: 13, weight: bold ? FontWeight.w900 : FontWeight.w700, color: color)),
        ]),
      );
}
