import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'ride_ui/ride_ui.dart';

/// One "Things to keep in mind" line (Uber's intercity sheet has a list like
/// it): an icon, a title and an optional line under it. Already translated.
class KeepInMindItem {
  final IconData icon;
  final String title;
  final String subtitle;
  const KeepInMindItem(this.icon, this.title, [this.subtitle = '']);
}

String _num(num v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);

num _n(dynamic v) => v is num && v.isFinite && v > 0 ? v : 0;

/// What an outstation trip charges outside its fare, or already has in it,
/// each line true to how the trip is billed:
///
/// - Tolls. With the admin's toll per km (breakdown.toll) they are in the fare,
///   and the driver cannot add any (/rides/{id}/toll answers 409
///   TOLL_INCLUDED). Without it the driver adds each toll in the app as it is
///   paid (the rider is told of each one) and the rider pays the driver
///   directly at the end: tolls never go on the fare.
/// - State permit and state tax: never in the fare.
/// - Parking: airport / station parking (breakdown.parking, the estimate's
///   parkingLines) is in the fare; any other paid parking is not.
List<KeepInMindItem> outstationChargeNotes({required Map bk, dynamic parkingLines}) {
  final toll = _n(bk['toll']);
  final rate = _n(bk['tollPerKm']);
  final parking = _n(bk['parking']);
  final places = <String>[
    if (parkingLines is List)
      for (final l in parkingLines)
        if (l is Map && _n(l['fee']) > 0 && '${l['name'] ?? ''}'.trim().isNotEmpty) '${l['name']}'.trim(),
  ];
  return [
    if (toll > 0)
      KeepInMindItem(
        Icons.toll,
        'Tolls are in the fare'.tr,
        rate > 0
            ? "₹{n} for tolls (₹{r}/km) is already in your fare. You don't pay tolls separately."
                .trf({'n': _num(toll), 'r': _num(rate)})
            : "₹{n} for tolls is already in your fare. You don't pay tolls separately.".trf({'n': _num(toll)}),
      )
    else
      KeepInMindItem(Icons.toll, 'Tolls are extra'.tr,
          'Your driver adds each toll in the app as it is paid. Pay the driver directly at the end of the trip.'.tr),
    KeepInMindItem(Icons.account_balance_outlined, 'State permit and state tax are extra'.tr,
        'If your route needs them, pay the driver directly.'.tr),
    KeepInMindItem(
      Icons.local_parking,
      'Parking charges'.tr,
      parking <= 0
          ? 'Extra charges apply for paid parking. Pay the driver directly.'.tr
          : places.isEmpty
              ? '₹{n} airport / station parking is in your fare. Other paid parking is extra.'.trf({'n': _num(parking)})
              : '₹{n} parking at {place} is in your fare. Other paid parking is extra.'
                  .trf({'n': _num(parking), 'place': places.join(', ')}),
    ),
  ];
}

/// The first line of the fine print under an outstation fare. Ola's reads
/// "Excludes toll costs, parking, permits and state tax"; here it says what
/// this fare really leaves out: with the admin's toll per km the tolls are in
/// it, and airport / station parking is in it when the trip has some (only
/// other paid parking is then extra). Permits and state tax never are.
String outstationExclusionsLine(Map bk) {
  final toll = _n(bk['toll']) > 0;
  final parking = _n(bk['parking']) > 0;
  if (toll && parking) return 'Excludes other parking, permits and state tax'.tr;
  if (toll) return 'Excludes parking, permits and state tax'.tr;
  if (parking) return 'Excludes toll costs, other parking, permits and state tax'.tr;
  return 'Excludes toll costs, parking, permits and state tax'.tr;
}

/// The trip's own terms from the estimate, in the words the trip conditions
/// use: extra hours and km, the driver's allowances, and the drop city. A term
/// that is 0 is left out.
List<KeepInMindItem> outstationTermNotes({
  num perHour = 0,
  num extraKmRate = 0,
  num driverAllowancePerDay = 0,
  num nightHaltPerNight = 0,
  String dropCity = '',
}) =>
    [
      if (_n(perHour) > 0)
        KeepInMindItem(Icons.more_time, '₹{n}/hr will be charged for additional hours'.trf({'n': _num(perHour)})),
      if (_n(extraKmRate) > 0)
        KeepInMindItem(Icons.add_road, '₹{n}/km will be charged for extra km'.trf({'n': _num(extraKmRate)})),
      if (_n(driverAllowancePerDay) > 0)
        KeepInMindItem(Icons.person_outline, 'Driver allowance per 24 hours - ₹{n}'.trf({'n': _num(driverAllowancePerDay)})),
      if (_n(nightHaltPerNight) > 0)
        KeepInMindItem(Icons.nightlight_outlined,
            'Night time allowance (11:00 PM - 06:00 AM) - ₹{n}/night'.trf({'n': _num(nightHaltPerNight)})),
      KeepInMindItem(Icons.flag_outlined,
          "Extra fare may apply if you don't end trip at {city}".trf({'city': dropCity.isEmpty ? 'drop city'.tr : dropCity})),
    ];

/// "Things to keep in mind": a heading and the items, a big plain icon on the
/// left of each, a thin line between them.
class ThingsToKeepInMind extends StatelessWidget {
  final List<KeepInMindItem> items;
  const ThingsToKeepInMind({super.key, required this.items});

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Things to keep in mind'.tr, style: RideUi.title(context, size: 20)),
          const SizedBox(height: 4),
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Container(height: 1, margin: const EdgeInsets.only(left: 40), color: RideUi.divider(context)),
            Padding(
              key: ValueKey('keep-in-mind-$i'),
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 28, child: Icon(items[i].icon, size: 24, color: RideUi.ink(context))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(items[i].title, style: RideUi.body(context, size: 15, weight: FontWeight.w600).copyWith(height: 1.3)),
                    if (items[i].subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(items[i].subtitle, style: RideUi.caption(context, size: 13).copyWith(height: 1.35)),
                    ],
                  ]),
                ),
              ]),
            ),
          ],
        ],
      );
}

/// A place split for the route: the first part of the address in bold, the
/// rest under it ("Sadar" / "Rajkot").
(String, String) splitPlace(String address) {
  final a = address.trim();
  final i = a.indexOf(',');
  if (i < 0) return (a, '');
  return (a.substring(0, i).trim(), a.substring(i + 1).trim());
}

/// Pick-up → stops → drop-off, each with its label above it, joined by a line
/// on the left: a dot at the pickup, a ring at each stop, a square at the drop.
class LabeledRoute extends StatelessWidget {
  final String pickup;
  final List<String> stops;
  final String drop;
  const LabeledRoute({super.key, required this.pickup, this.stops = const [], required this.drop});

  @override
  Widget build(BuildContext context) {
    final entries = <(String, String, Widget, Key)>[
      ('Pick-up'.tr, pickup, const RouteDot(), const ValueKey('route-pickup')),
      for (var i = 0; i < stops.length; i++)
        (
          'Stop {n}'.trf({'n': i + 1}),
          stops[i],
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: RideUi.ink(context), width: 2)),
          ),
          ValueKey('route-stop-$i'),
        ),
      ('Drop-off'.tr, drop, const RouteSquare(), const ValueKey('route-drop')),
    ];
    final line = RideUi.muted(context).withValues(alpha: 0.5);
    Widget stroke() => Center(child: Container(width: 2, color: line));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      for (var i = 0; i < entries.length; i++)
        IntrinsicHeight(
          key: entries[i].$4,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              width: 14,
              child: Column(children: [
                // The marker sits level with the place's name, under its label.
                SizedBox(height: 25, child: i == 0 ? null : stroke()),
                entries[i].$3,
                Expanded(child: i == entries.length - 1 ? const SizedBox.shrink() : stroke()),
              ]),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: i == entries.length - 1 ? 0 : 14),
                child: Builder(builder: (context) {
                  final (main, rest) = splitPlace(entries[i].$2);
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(entries[i].$1, style: RideUi.caption(context, size: 12.5)),
                    const SizedBox(height: 2),
                    Text(main, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: RideUi.body(context, size: 16, weight: FontWeight.w600)),
                    if (rest.isNotEmpty)
                      Text(rest, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 13.5)),
                  ]);
                }),
              ),
            ),
          ]),
        ),
    ]);
  }
}

/// One plain row with an icon on the left: when the trip leaves or returns
/// ("Leave now", "Return 9 Dec, 6:00 PM"), a line under it if given.
class ScheduleLine extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  const ScheduleLine(this.icon, this.title, {super.key, this.subtitle = ''});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          SizedBox(width: 28, child: Icon(icon, size: 20, color: RideUi.ink(context))),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, style: RideUi.body(context, size: 15, weight: FontWeight.w600)),
              if (subtitle.isNotEmpty) Text(subtitle, style: RideUi.caption(context, size: 12.5)),
            ]),
          ),
        ]),
      );
}
