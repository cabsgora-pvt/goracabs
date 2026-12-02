import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/screens/live_trip_details_screen.dart';
import 'package:customer_app/utils/receipt.dart';
import 'package:customer_app/utils/ride_payable.dart';

// The admin's toll per km (server lib/toll): inside the price the rider sees,
// kept apart from the fare (ride.fare excludes it, ride.autoToll holds it,
// totalFare includes it), shown on every bill as "Toll charges".
void main() {
  Map<String, dynamic> ride(Map<String, dynamic> extra) => {
        'service': 'taxi', 'status': 'ongoing', 'paymentMode': 'cash', 'paymentStatus': 'pending',
        'fare': 124, 'tip': 0, 'autoToll': 9, 'totalFare': 133,
        ...extra,
      };

  test('before the server states amountDue, the rider owes fare + toll', () {
    expect(rideAmountDue(ride({})), 133);
    expect(rideAmountDue(ride({'autoToll': 0, 'totalFare': 124})), 124, reason: 'no toll, unchanged');
    expect(rideAmountDue(ride({'couponDiscount': 20})), 113, reason: 'coupon off the fare, toll still owed');
  });

  test('the server\'s amountDue wins (it already includes the toll)', () {
    expect(rideAmountDue(ride({'amountDue': 133})), 133);
  });

  test('receipt: total includes the toll; it is its own figure', () {
    final r = TripReceipt.from(ride({'status': 'completed', 'paymentStatus': 'paid'}));
    expect(r.autoToll, 9);
    expect(r.total, 133);
    expect(r.billable, 124);
    // An old record with no totalFare still adds it up.
    final r2 = TripReceipt.from(ride({'status': 'completed', 'totalFare': null}));
    expect(r2.gross, 133);
  });

  test('live trip details: a "Toll charges" line, and the lines add up to what is owed', () {
    final lines = liveFareLines(ride({}));
    final toll = lines.where((l) => l.label == 'Toll charges').toList();
    expect(toll, hasLength(1));
    expect(toll.single.amount, 9);
    expect(lines.fold<num>(0, (a, l) => a + l.amount), liveFareTotal(ride({})));
    expect(lines.any((l) => l.label == 'Other charges'), isFalse, reason: 'nothing unexplained');
  });

  test('no toll → no toll line', () {
    expect(liveFareLines(ride({'autoToll': 0, 'totalFare': 124})).any((l) => l.label.startsWith('Toll')), isFalse);
  });

  test('Hindi for every toll string', () {
    for (final k in ['Toll charges', 'Toll charges: ₹{n}', 'incl. ₹{n} toll', 'Toll charges ₹{n} (₹{r}/km)', 'Toll charges ₹{n}', 'Parking & state permit charges']) {
      expect(hiRide[k], isNotEmpty, reason: k);
    }
  });
}
