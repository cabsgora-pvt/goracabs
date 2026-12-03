import 'package:flutter/material.dart';
import '../../../config/app_config.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

/// The one fare figure shown for a service's starting price. Admins set the
/// base fare and the minimum fare to the same amount, so the card shows a
/// single "Base fare"; if they ever differ, the higher one is what a short
/// ride costs.
num baseFareShown(num baseFare, num minFare) => baseFare >= minFare ? baseFare : minFare;

/// One vehicle type's fares in the driver's zone (GET /auth/driver/ratecard).
/// Commission is deliberately not read: the rate card shows fares only.
class RateCard {
  final String vehicleType, imageUrl;
  final num baseFare, perKm, perMin, minFare, baseKm, waitingPerMin, freeWaitMin;
  final bool isMine;
  final List<Map<String, dynamic>> rentals;
  final Map<String, dynamic>? outstation, delivery, hire;
  const RateCard({
    required this.vehicleType, this.imageUrl = '', this.baseFare = 0, this.perKm = 0, this.perMin = 0, this.minFare = 0,
    this.baseKm = 2, this.waitingPerMin = 0, this.freeWaitMin = 5, this.isMine = false,
    this.rentals = const [], this.outstation, this.delivery, this.hire,
  });

  static num n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

  factory RateCard.fromJson(Map<String, dynamic> c) {
    final other = c['other'] is Map ? Map<String, dynamic>.from(c['other'] as Map) : const <String, dynamic>{};
    Map<String, dynamic>? m(String k) => other[k] is Map ? Map<String, dynamic>.from(other[k] as Map) : null;
    return RateCard(
      vehicleType: (c['vehicleType'] ?? 'Vehicle').toString(),
      imageUrl: (c['imageUrl'] ?? '').toString(),
      baseFare: n(c['baseFare']), perKm: n(c['perKm']), perMin: n(c['perMin']), minFare: n(c['minFare']),
      // Older servers send only the four rates: the app's own defaults then
      // (the same as the server's: 2 km in the base fare, 5 free minutes).
      baseKm: c['baseKm'] is num ? c['baseKm'] as num : 2,
      waitingPerMin: n(c['waitingPerMin']),
      freeWaitMin: c['freeWaitMin'] is num ? c['freeWaitMin'] as num : 5,
      isMine: c['isMine'] == true,
      rentals: ((other['rental'] as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList(),
      outstation: m('outstation'), delivery: m('delivery'), hire: m('hire_driver'),
    );
  }

  /// The taxi base fare shown (see [baseFareShown]).
  num get baseFareShownTaxi => baseFareShown(baseFare, minFare);

  /// The taxi fare for [km] / [min] as the server prices it: base fare, then
  /// per km beyond the first [baseKm], plus per minute — at least [minFare].
  num fareFor(num km, num min) {
    final f = baseFare + (km - baseKm).clamp(0, double.infinity) * perKm + min * perMin;
    return (f < minFare ? minFare : f).round();
  }
}

/// Rupees as the card shows them: ₹40, ₹1.5.
String rateRs(num v) => '₹${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1)}';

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
  /// The vehicle whose fares are shown (the driver's own first).
  int _selected = 0;
  /// Vehicle type name (lower-case) → its admin-uploaded image, for the
  /// vehicle icons. Every card used to show the same car — a bike and an auto
  /// alike.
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
        final mine = _cards.indexWhere((c) => c.isMine);
        _selected = mine >= 0 ? mine : 0;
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
                      child: ListView(padding: const EdgeInsets.all(16), children: _content()),
                    ),
    );
  }

  List<Widget> _content() {
    final c = _cards[_selected.clamp(0, _cards.length - 1)];
    final many = _cards.length > 1;
    return [
      if (_zone.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 10, left: 2),
          child: Row(children: [
            Icon(Icons.location_on_rounded, size: 18, color: Cap.accent),
            const SizedBox(width: 4),
            Expanded(child: Text('Fares in {zone}'.trf({'zone': _zone}), style: Cap.body(size: 14, weight: FontWeight.w800))),
          ]),
        ),
      if (many) ...[
        _vehicleSelector(),
        const SizedBox(height: 14),
      ],
      _vehicleHeader(c, withIcon: !many),
      const SizedBox(height: 12),
      _taxiCard(c),
      if (c.rentals.isNotEmpty) ...[const SizedBox(height: 12), _rentalCard(c)],
      if (c.outstation != null) ...[const SizedBox(height: 12), _outstationCard(c.outstation!)],
      if (c.delivery != null) ...[const SizedBox(height: 12), _parcelCard(c.delivery!)],
      if (c.hire != null) ...[const SizedBox(height: 12), _hireCard(c.hire!)],
      const SizedBox(height: 14),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.info_outline_rounded, size: 16, color: Cap.muted),
        const SizedBox(width: 6),
        // No "%" anywhere on the rate card (the client: no commission of any kind).
        Expanded(child: Text('Tips are fully yours. Tolls are paid by the rider.'.tr, style: Cap.caption(size: 12))),
      ]),
      const SizedBox(height: 12),
    ];
  }

  Widget _vehicleIcon(RateCard c, {double size = 44}) {
    final icon = Icon(iconFor(c.vehicleType), color: Cap.ink, size: size * 0.5);
    final url = _images[c.vehicleType.trim().toLowerCase()] ??
        (c.imageUrl.isNotEmpty ? AppConfig.imageUrl(c.imageUrl) : '');
    return Container(
      width: size, height: size,
      decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(12)),
      child: url.isEmpty
          ? icon
          : Padding(padding: const EdgeInsets.all(4),
              child: Image.network(url, fit: BoxFit.contain, errorBuilder: (_, __, ___) => icon)),
    );
  }

  /// One tile per vehicle type (with its picture); the chosen one's fares
  /// show below.
  Widget _vehicleSelector() => SingleChildScrollView(
        key: const ValueKey('rate_vehicles'),
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (var i = 0; i < _cards.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _vehicleChip(i),
          ],
        ]),
      );

  Widget _vehicleChip(int i) {
    final c = _cards[i];
    final on = i == _selected;
    return Material(
      color: Cap.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: on ? Cap.accent : Cap.divider, width: on ? 1.8 : 1),
      ),
      child: InkWell(
        key: ValueKey('rate_vehicle_${c.vehicleType}'),
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _selected = i),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _vehicleIcon(c, size: 36),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(c.vehicleType, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Cap.body(size: 13.5, weight: on ? FontWeight.w900 : FontWeight.w700)),
                if (c.isMine) Text('Your vehicle'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Cap.caption(size: 11, color: Cap.accent)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _vehicleHeader(RateCard c, {required bool withIcon}) => Row(children: [
        if (withIcon) ...[_vehicleIcon(c, size: 48), const SizedBox(width: 12)],
        Expanded(child: Text('{vehicle} fares'.trf({'vehicle': c.vehicleType}),
            maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.title(size: 18))),
        if (c.isMine && withIcon) ...[
          const SizedBox(width: 8),
          CapChip('Your vehicle'.tr, color: Cap.accent, icon: Icons.check_circle_rounded),
        ],
      ]);

  // ── Service cards ─────────────────────────────────────────────────────────

  Widget _serviceCard({required String keyName, required IconData icon, required String title, String? subtitle, required List<Widget> rows}) =>
      Container(
        key: ValueKey('rate_service_$keyName'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: Cap.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Cap.divider.withValues(alpha: 0.8)),
          boxShadow: Cap.softShadow,
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, size: 18, color: Cap.accent),
            ),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: Cap.body(size: 15.5, weight: FontWeight.w900)),
              if (subtitle != null) Text(subtitle, style: Cap.caption(size: 11.5)),
            ])),
          ]),
          const SizedBox(height: 6),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: Cap.divider),
            rows[i],
          ],
        ]),
      );

  Widget _row(String label, String value, {String? note, Key? key, bool strong = false}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: Cap.body(size: 13.5, weight: strong ? FontWeight.w800 : FontWeight.w600)),
            if (note != null) Text(note, style: Cap.caption(size: 11.5)),
          ])),
          const SizedBox(width: 10),
          Text(value, style: Cap.body(size: 14.5, weight: FontWeight.w900, color: strong ? Cap.accent : null)),
        ]),
      );

  Widget _taxiCard(RateCard c) {
    const km = 5, min = 15;
    return _serviceCard(keyName: 'taxi', icon: Icons.local_taxi_rounded, title: 'Taxi'.tr, subtitle: 'Point-to-point city rides'.tr, rows: [
      // One "Base fare" row (#22). When the zone's minimum is above its base,
      // the row shows the minimum, so it is named as the least a ride costs —
      // "includes the first 2 km" would not add up with the example below.
      _row('Base fare'.tr, rateRs(c.baseFareShownTaxi),
          note: c.minFare > c.baseFare
              ? 'The least any ride costs'.tr
              : 'Includes the first {km} km'.trf({'km': c.baseKm}),
          key: const ValueKey('rate_taxi_base')),
      _row('Per km'.tr, rateRs(c.perKm), note: 'After the first {km} km'.trf({'km': c.baseKm})),
      _row('Per minute'.tr, rateRs(c.perMin)),
      if (c.waitingPerMin > 0)
        _row('Waiting'.tr, '${rateRs(c.waitingPerMin)}/${'min'.tr}', note: 'After {m} min free'.trf({'m': c.freeWaitMin})),
      _row('Example: {km} km, {min} min'.trf({'km': km, 'min': min}), rateRs(c.fareFor(km, min)),
          note: 'What the rider pays for this ride'.tr, key: ValueKey('rate_example_${c.vehicleType}'), strong: true),
    ]);
  }

  Widget _rentalCard(RateCard c) => _serviceCard(
        keyName: 'rental', icon: Icons.schedule_rounded, title: 'Rental'.tr, subtitle: 'Hourly rental packages'.tr,
        rows: [
          for (final r in c.rentals)
            _row('{h} h / {km} km'.trf({'h': r['hours'], 'km': r['km']}), rateRs(RateCard.n(r['price'])), note: _rentalNote(r)),
        ],
      );

  String? _rentalNote(Map<String, dynamic> r) {
    final parts = [
      if (RateCard.n(r['extraHourRate']) > 0) '${'Extra hour'.tr} ${rateRs(RateCard.n(r['extraHourRate']))}',
      if (RateCard.n(r['extraKmRate']) > 0) '${'Extra km'.tr} ${rateRs(RateCard.n(r['extraKmRate']))}',
      if (RateCard.n(r['nightCharge']) > 0) '${'Night'.tr} +${rateRs(RateCard.n(r['nightCharge']))}',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _outstationCard(Map<String, dynamic> o) {
    final base = baseFareShown(RateCard.n(o['baseFare']), RateCard.n(o['minFare']));
    return _serviceCard(keyName: 'outstation', icon: Icons.route_rounded, title: 'Outstation'.tr, subtitle: 'City-to-city long rides'.tr, rows: [
      if (base > 0) _row('Base fare'.tr, rateRs(base)),
      _row('Per km'.tr, rateRs(RateCard.n(o['perKm']))),
      if (RateCard.n(o['perHour']) > 0) _row('Per hour'.tr, rateRs(RateCard.n(o['perHour']))),
      if (RateCard.n(o['nightHaltCharge']) > 0) _row('Night halt'.tr, rateRs(RateCard.n(o['nightHaltCharge']))),
      if (RateCard.n(o['driverAllowance']) > 0) _row('Driver allowance'.tr, rateRs(RateCard.n(o['driverAllowance']))),
    ]);
  }

  Widget _parcelCard(Map<String, dynamic> d) {
    final base = baseFareShown(RateCard.n(d['baseFare']), RateCard.n(d['minFare']));
    return _serviceCard(keyName: 'delivery', icon: Icons.inventory_2_rounded, title: 'Parcel'.tr, subtitle: 'Pick up & deliver packages'.tr, rows: [
      if (base > 0) _row('Base fare'.tr, rateRs(base)),
      _row('Per km'.tr, rateRs(RateCard.n(d['perKm']))),
      if (RateCard.n(d['perKg']) > 0) _row('Per kg'.tr, rateRs(RateCard.n(d['perKg']))),
    ]);
  }

  Widget _hireCard(Map<String, dynamic> h) {
    final base = baseFareShown(RateCard.n(h['baseFare']), RateCard.n(h['minFare']));
    return _serviceCard(keyName: 'hire', icon: Icons.badge_rounded, title: 'Hire a driver'.tr, subtitle: "Drive customer's own car".tr, rows: [
      if (base > 0) _row('Base fare'.tr, rateRs(base)),
      _row('Per hour'.tr, rateRs(RateCard.n(h['perHour']))),
    ]);
  }
}
