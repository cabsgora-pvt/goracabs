import 'package:flutter_test/flutter_test.dart';

import 'package:gora_driver/features/history/ride_fare_lines.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/l10n/hi_ride.dart';

// Batch C3: an outstation round trip bills each km above what its fare covered
// at the end (server lib/round-trip roundTripExtra). The ride detail / invoice
// PDF lines show it as its own charge, and the lines still add up to the total.
void main() {
  Map<String, dynamic> trip(Map<String, dynamic> extra) => {
        '_id': 'rt1', 'status': 'completed', 'service': 'outstation', 'tripType': 'round_trip',
        'fare': 8100, 'tip': 0, 'rtIncludedKm': 900, 'rtExtraKmRate': 10,
        'commissionAmount': 0, 'driverEarning': 0,
        ...extra,
      };

  test('extra km is its own charge line and the charges add up to the total', () {
    final r = RideRecord(trip({'rtGpsKm': 952.7, 'rtExtraKm': 52, 'rtExtraKmCharge': 520, 'totalFare': 8620}));
    final lines = fareLinesOf(r, english: true);
    final extra = lines.where((l) => l.label.startsWith('Extra km')).toList();
    expect(extra, hasLength(1));
    expect(extra.single.label, 'Extra km (52 km × ₹10)');
    expect(extra.single.amount, 520);
    expect(extra.single.kind, FareLineKind.charge);
    final charges = lines.where((l) => l.kind == FareLineKind.charge).fold<num>(0, (s, l) => s + l.amount);
    final total = lines.singleWhere((l) => l.kind == FareLineKind.total).amount;
    expect(charges, total);
  });

  test('no extra km line when the trip stayed within its included km', () {
    final r = RideRecord(trip({'rtGpsKm': 640, 'totalFare': 8100}));
    expect(fareLinesOf(r, english: true).any((l) => l.label.startsWith('Extra km')), isFalse);
  });

  test('an older reply without totalFare still totals the extra km', () {
    final r = RideRecord(trip({'rtExtraKm': 12, 'rtExtraKmCharge': 120}));
    expect(r.totalFare, 8220);
  });

  test('Hindi for the new line', () {
    expect(hiRide['Extra km ({km} km × ₹{rate})'], isNotNull);
  });
}
