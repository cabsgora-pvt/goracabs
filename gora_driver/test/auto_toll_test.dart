import 'package:flutter_test/flutter_test.dart';
import 'package:gora_driver/features/history/ride_fare_lines.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/l10n/hi_account.dart';

// Toll per km set by the admin (server lib/toll): part of the rider's total,
// no commission on it, all of it in the driver's earning.
void main() {
  Map<String, dynamic> ride(Map<String, dynamic> extra) => {
        '_id': 't1', 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab',
        'fare': 200, 'tip': 0, 'commissionAmount': 40, 'commissionPercent': 20, 'paymentMode': 'cash',
        ...extra,
      };
  num sum(List<FareLine> l, FareLineKind k) => l.where((x) => x.kind == k).fold<num>(0, (s, x) => s + x.amount);

  test('a toll is a charge line inside the total; commission is on the fare only', () {
    // Server figures: total 200 + 40 toll, commission 20% of 200, earning 160 + 40.
    final l = fareLinesOf(RideRecord(ride({'autoToll': 40, 'totalFare': 240, 'driverEarning': 200})), english: true);
    final toll = l.where((x) => x.label == 'Toll charges (all yours, no commission)').toList();
    expect(toll, hasLength(1));
    expect(toll.single.amount, 40);
    expect(toll.single.kind, FareLineKind.charge);
    expect(sum(l, FareLineKind.charge), 240);
    expect(sum(l, FareLineKind.total), 240);
    expect(sum(l, FareLineKind.total) - sum(l, FareLineKind.deduction), sum(l, FareLineKind.earning));
  });

  test('no toll → no toll line (older rides unchanged)', () {
    final l = fareLinesOf(RideRecord(ride({'totalFare': 200, 'driverEarning': 160})), english: true);
    expect(l.any((x) => x.label.startsWith('Toll charges')), isFalse);
  });

  test('the toll line has Hindi', () {
    expect(hiAccount['Toll charges (all yours, no commission)'], isNotEmpty);
  });
}
