import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_ui.dart';

/// An airport / railway station parking area this trip starts or ends in
/// (server lib/parking: /fare/estimate `parkingAreas`), with its border — drawn
/// on the booking map the way other ride apps outline a station or airport.
class ParkingArea {
  final String name;
  final String kind;  // airport | railway | bus | other
  final String side;  // pickup | drop | both
  final List<LatLng> path;
  const ParkingArea({required this.name, required this.kind, required this.side, required this.path});

  /// The areas of an estimate answer that charge on this trip: listed in
  /// `parkingAreas` and named in some vehicle's `parkingLines` with a fee.
  /// An area that charges nothing here (a free drop at a station) is left
  /// off, so the rider is not shown a border with no reason for it.
  static List<ParkingArea> fromEstimate(Map? res) {
    if (res == null) return const [];
    final charged = <String>{};
    final vehicles = res['vehicles'];
    if (vehicles is List) {
      for (final v in vehicles) {
        final lines = v is Map ? v['parkingLines'] : null;
        if (lines is! List) continue;
        for (final l in lines) {
          if (l is Map && l['fee'] is num && (l['fee'] as num) > 0 && l['name'] != null) charged.add('${l['name']}');
        }
      }
    }
    final raw = res['parkingAreas'];
    if (raw is! List) return const [];
    final out = <ParkingArea>[];
    for (final a in raw) {
      if (a is! Map) continue;
      final name = (a['name'] ?? '').toString();
      if (name.isEmpty || !charged.contains(name)) continue;
      final path = <LatLng>[];
      final p = a['path'];
      if (p is List) {
        for (final q in p) {
          if (q is Map && q['lat'] is num && q['lng'] is num) {
            path.add(LatLng((q['lat'] as num).toDouble(), (q['lng'] as num).toDouble()));
          }
        }
      }
      if (path.length < 3) continue;
      final side = a['side'] == 'drop' || a['side'] == 'both' ? a['side'] as String : 'pickup';
      out.add(ParkingArea(name: name, kind: (a['kind'] ?? 'other').toString(), side: side, path: path));
    }
    return out;
  }

  /// "Pickup inside Jodhpur Airport" / "Drop inside …" / "Trip inside …".
  String get title => switch (side) {
        'drop' => 'Drop inside {place}'.trf({'place': name}),
        'both' => 'Trip inside {place}'.trf({'place': name}),
        _ => 'Pickup inside {place}'.trf({'place': name}),
      };
}

/// ₹ this area adds in [lines] (a vehicle's `parkingLines`); 0 when none.
num parkingFeeIn(String area, dynamic lines) {
  if (lines is! List) return 0;
  num n = 0;
  for (final l in lines) {
    if (l is Map && l['name'] == area && l['fee'] is num) n += l['fee'] as num;
  }
  return n;
}

const kParkingAreaColor = Color(0xFF0A3CC8);

/// The areas' borders for a GoogleMap's `polygons`.
Set<Polygon> parkingPolygons(List<ParkingArea> areas) => {
      for (var i = 0; i < areas.length; i++)
        Polygon(
          polygonId: PolygonId('parking-$i-${areas[i].name}'),
          points: areas[i].path,
          strokeColor: kParkingAreaColor,
          strokeWidth: 2,
          fillColor: kParkingAreaColor.withValues(alpha: 0.10),
          consumeTapEvents: false,
          zIndex: 1,
        ),
    };

/// The note with the border on the map: which place, and the parking charge
/// already in the fare ([lines]: the chosen vehicle's `parkingLines`).
class ParkingAreaNote extends StatelessWidget {
  final List<ParkingArea> areas;
  final dynamic lines;
  const ParkingAreaNote({super.key, required this.areas, this.lines});

  @override
  Widget build(BuildContext context) {
    if (areas.isEmpty) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFF93B4FF) : kParkingAreaColor;
    return Container(
      key: const ValueKey('parking-area-note'),
      padding: const EdgeInsets.fromLTRB(10, 8, 12, 8),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? 0.14 : 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: fg.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final a in areas)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(children: [
                Container(
                  width: 26, height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: fg, borderRadius: BorderRadius.circular(7)),
                  child: Icon(Icons.local_parking_rounded, size: 18, color: dark ? Colors.black : Colors.white),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: RideUi.body(context, size: 13.5, weight: FontWeight.w800)),
                    Text(
                      parkingFeeIn(a.name, lines) > 0
                          ? '₹{n} parking charge included in the fare'.trf({'n': parkingFeeIn(a.name, lines).round()})
                          : 'Airport / station parking area'.tr,
                      maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: RideUi.caption(context, size: 12),
                    ),
                  ]),
                ),
              ]),
            ),
        ],
      ),
    );
  }
}
