import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import 'ride_ui/ride_tokens.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Hire a Driver: the extra charges the admin sets per zone (0 = not charged).
//
// The rates come from the fare estimate (`vehicles[].extras`) while booking,
// and from the ride (`hireRates`, the rates at booking) afterwards. What a
// finished hire was actually charged is on the ride as hireExtraCharge
// (extra hours), hireNightCharge, hireFoodCharge and hireOvernightCharge — all
// already inside hireFinalFare. Display only: nothing here prices a hire.
// ─────────────────────────────────────────────────────────────────────────────

/// The zone's hire extras: `{nightCharge, overtimePerHour, foodPerDay,
/// overnightCharge}` in rupees. Missing, negative or non-numbers read as 0.
class HireRates {
  /// Once, when any part of the hire is between 10 PM and 6 AM.
  final num nightCharge;
  /// Per hour beyond the booked hours.
  final num overtimePerHour;
  /// Per started day, when the hire lasts 8 hours or more.
  final num foodPerDay;
  /// Per night the hire runs past midnight.
  final num overnightCharge;

  const HireRates({
    this.nightCharge = 0,
    this.overtimePerHour = 0,
    this.foodPerDay = 0,
    this.overnightCharge = 0,
  });

  static const none = HireRates();

  static num _n(dynamic v) {
    final n = v is num ? v : num.tryParse('${v ?? ''}');
    return n == null || !n.isFinite || n <= 0 ? 0 : n;
  }

  /// From an estimate vehicle's `extras` or a ride's `hireRates` (any other
  /// value: no extras).
  factory HireRates.from(dynamic m) {
    if (m is! Map) return none;
    return HireRates(
      nightCharge: _n(m['nightCharge']),
      overtimePerHour: _n(m['overtimePerHour']),
      foodPerDay: _n(m['foodPerDay']),
      overnightCharge: _n(m['overnightCharge']),
    );
  }

  bool get isEmpty => nightCharge <= 0 && overtimePerHour <= 0 && foodPerDay <= 0 && overnightCharge <= 0;

  /// "150", "37.5": whole rupees without decimals.
  static String _rupees(num v) {
    if (v == v.roundToDouble()) return '${v.round()}';
    return v.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  /// One line per charge that applies (above 0), in the app's language, with
  /// an icon. The night, food and overnight charges are billed in whole
  /// rupees, so they are shown rounded; the hourly rate as it is.
  List<(IconData, String)> get lines => [
        if (nightCharge > 0)
          (Icons.nightlight_round, 'Night (10 PM – 6 AM): ₹{x} once'.trf({'x': nightCharge.round()})),
        if (overtimePerHour > 0)
          (Icons.more_time, 'Extra hours: ₹{x} per hour'.trf({'x': _rupees(overtimePerHour)})),
        if (foodPerDay > 0)
          (Icons.restaurant, 'Food allowance: ₹{x} per day (8+ hours)'.trf({'x': foodPerDay.round()})),
        if (overnightCharge > 0)
          (Icons.hotel_outlined, 'Overnight stay: ₹{x} per night'.trf({'x': overnightCharge.round()})),
      ];
}

/// "Extra charges" and one line per rate above 0; nothing at all when every
/// rate is 0 or missing.
class HireExtrasBlock extends StatelessWidget {
  final HireRates rates;
  /// The heading ("Extra charges" when not given).
  final String? title;
  const HireExtrasBlock(this.rates, {super.key, this.title});

  @override
  Widget build(BuildContext context) {
    final lines = rates.lines;
    if (lines.isEmpty) return const SizedBox.shrink();
    final muted = RideUi.muted(context);
    return Column(
      key: const ValueKey('hire-extras'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title ?? 'Extra charges'.tr, style: RideUi.body(context, size: 13.5, weight: FontWeight.w800)),
        const SizedBox(height: 2),
        Text('Added to your bill only if they apply'.tr, style: RideUi.caption(context, size: 11.5)),
        for (final (icon, text) in lines)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 15, color: muted)),
              const SizedBox(width: 8),
              Expanded(child: Text(text, style: RideUi.body(context, size: 12.5, weight: FontWeight.w500))),
            ]),
          ),
      ],
    );
  }
}
