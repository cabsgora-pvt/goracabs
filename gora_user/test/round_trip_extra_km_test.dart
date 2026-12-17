import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/utils/receipt.dart';

// Batch C3: an outstation round trip bills each km above what its fare
// covered at the end (server lib/round-trip roundTripExtra). The rider's
// receipt carries it as its own line ("Extra km (52 km × ₹10)").
void main() {
  Map<String, dynamic> trip(Map<String, dynamic> extra) => {
        '_id': 'rt1', 'status': 'completed', 'service': 'outstation', 'tripType': 'round_trip',
        'fare': 8100, 'tip': 0, 'rtIncludedKm': 900, 'rtExtraKmRate': 10,
        ...extra,
      };

  test('the extra km charge, km and rate come from the record', () {
    final r = TripReceipt.from(trip({'rtExtraKm': 52, 'rtExtraKmCharge': 520, 'totalFare': 8620}));
    expect(r.extraKmCharge, 520);
    expect(r.extraKm, 52);
    expect(r.extraKmRate, 10);
    expect(r.extraKmLabel(english: true), 'Extra km (52 km × ₹10)');
    expect(r.gross, 8620);
  });

  test('without totalFare the parts still include the extra km', () {
    final r = TripReceipt.from(trip({'rtExtraKm': 12, 'rtExtraKmCharge': 120}));
    expect(r.gross, 8220);
  });

  test('no extra km on a trip within its included km', () {
    final r = TripReceipt.from(trip({'totalFare': 8100}));
    expect(r.extraKmCharge, 0);
  });

  test('Hindi for the new line', () {
    expect(hiRide['Extra km ({km} km × ₹{rate})'], isNotNull);
  });
}
