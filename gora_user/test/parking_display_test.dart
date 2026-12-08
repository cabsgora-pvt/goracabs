import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/screens/live_trip_details_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/fare_lines.dart';
import 'package:customer_app/utils/receipt.dart';
import 'package:customer_app/utils/ride_payable.dart';
import 'package:customer_app/widgets/ride_service_panels.dart';

// Airport / station parking (server lib/parking): inside the price the rider
// sees, kept apart from the fare (ride.fare excludes it, ride.parkingCharge
// holds it, totalFare includes it), shown on every bill as "Parking charges".
void main() {
  Map<String, dynamic> ride(Map<String, dynamic> extra) => {
        'service': 'taxi', 'status': 'ongoing', 'paymentMode': 'cash', 'paymentStatus': 'pending',
        'fare': 124, 'tip': 0, 'autoToll': 0, 'parkingCharge': 70, 'totalFare': 194,
        'parkingLines': [
          {'name': 'Jaipur Airport', 'side': 'pickup', 'fee': 50},
          {'name': 'Jaipur Junction', 'side': 'drop', 'fee': 20},
        ],
        ...extra,
      };

  test('before the server states amountDue, the rider owes fare + parking (and toll)', () {
    expect(rideAmountDue(ride({})), 194);
    expect(rideAmountDue(ride({'autoToll': 9, 'totalFare': 203})), 203);
    expect(rideAmountDue(ride({'parkingCharge': 0, 'totalFare': 124})), 124, reason: 'no parking, unchanged');
    expect(rideAmountDue(ride({'couponDiscount': 20})), 174, reason: 'coupon off the fare, parking still owed');
    expect(rideAmountDue(ride({'amountDue': 194})), 194, reason: 'the server\'s figure wins');
  });

  test('receipt: its own figure, the area names, and the total holds it', () {
    final r = TripReceipt.from(ride({'status': 'completed', 'paymentStatus': 'paid'}));
    expect(r.parking, 70);
    expect(r.parkingPlaces, ['Jaipur Airport', 'Jaipur Junction']);
    expect(r.parkingLabel(english: true), 'Parking charges (Jaipur Airport, Jaipur Junction)');
    expect(r.total, 194);
    expect(r.billable, 124);
    // An old record with no totalFare still adds it up.
    expect(TripReceipt.from(ride({'status': 'completed', 'totalFare': null})).gross, 194);
    // No lines on the record: the plain label.
    final bare = TripReceipt.from(ride({'parkingLines': null}));
    expect(bare.parkingLabel(english: true), 'Parking charges');
    // Same area twice → named once.
    expect(TripReceipt.parkingPlacesOf({'parkingLines': [{'name': 'A'}, {'name': 'A'}, {'name': ' '}, 'x']}), ['A']);
  });

  test('live trip details: a parking line, and the lines add up to what is owed', () {
    final r = ride({'autoToll': 9, 'totalFare': 203});
    final lines = liveFareLines(r);
    final pk = lines.where((l) => l.label.startsWith('Parking charges')).toList();
    expect(pk, hasLength(1));
    expect(pk.single.amount, 70);
    expect(lines.where((l) => l.label == 'Toll charges').single.amount, 9);
    expect(lines.fold<num>(0, (a, l) => a + l.amount), liveFareTotal(r));
    expect(lines.any((l) => l.label == 'Other charges'), isFalse, reason: 'nothing unexplained');
    expect(liveFareLines(ride({'parkingCharge': 0, 'totalFare': 124})).any((l) => l.label.startsWith('Parking')), isFalse);
  });

  test('outstation fare breakup: toll per km and parking itemised after GST, nothing unexplained', () {
    final bk = {'base': 500, 'perKm': 12, 'kmCharge': 600, 'gst': 55, 'gstPercent': 5, 'toll': 30, 'parking': 70};
    final lines = outstationFareLines(bk, 500 + 600 + 55 + 30 + 70);
    expect(lines.map((l) => l.label).toList(),
        ['Base fare', 'Fare for 0 km @ ₹12/km', 'GST (5%)', 'Toll charges', 'Parking charges']);
    expect(lines.any((l) => l.label == 'Other charges'), isFalse);
  });

  test('vehicle card note: toll, parking, both, neither', () {
    expect(includedExtrasNote(9, 0), 'incl. ₹9 toll');
    expect(includedExtrasNote(0, 70), 'incl. ₹70 parking');
    expect(includedExtrasNote(9, 70), 'incl. ₹9 toll + ₹70 parking');
    expect(includedExtrasNote(0, 0), isNull);
    expect(includedExtrasNote(0.4, 0.2), isNull);
  });

  test('history rows carry toll per km and parking to the trip detail', () {
    final src = File('lib/screens/ride_history_screen.dart').readAsStringSync();
    for (final k in ["'autoToll'", "'parkingCharge'", "'parkingLines'"]) {
      expect(src.contains(k), isTrue, reason: k);
    }
  });

  testWidgets('outstation trip bill: fare, toll and parking rows add up to the total', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final trip = ride({
      '_id': 'r1', 'service': 'outstation', 'status': 'completed', 'fare': 1200, 'autoToll': 30,
      'totalFare': 1300, 'amountDue': 1300, 'tollCharge': 0, 'tolls': [],
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
          onPressed: () => showRideBill(c, trip), child: const Text('open'))))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    List<String> row(String label) {
      final r = find.ancestor(of: find.text(label), matching: find.byType(Row)).first;
      return tester.widgetList<Text>(find.descendant(of: r, matching: find.byType(Text))).map((t) => t.data ?? '').toList();
    }
    expect(row('Fare'), ['Fare', '₹1200']);
    expect(row('Toll charges'), ['Toll charges', '₹30']);
    expect(row('Parking charges (Jaipur Airport, Jaipur Junction)'), ['Parking charges (Jaipur Airport, Jaipur Junction)', '₹70']);
    expect(row('Total'), ['Total', '₹1300']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('outstation paid at booking with no prepaidAmount on record: total still holds toll + parking', (tester) async {
    final trip = ride({
      '_id': 'r2', 'service': 'outstation', 'status': 'completed', 'paymentMode': 'online', 'fare': 1200,
      'autoToll': 30, 'totalFare': 1300, 'amountDue': 0, 'tollCharge': 0, 'tolls': [],
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
          onPressed: () => showRideBill(c, trip), child: const Text('open'))))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('₹1300'), findsOneWidget);
  });

  test('Hindi for every parking string', () {
    for (final k in [
      'Parking charges', 'Parking charges ({place})', 'Parking charges: ₹{n}', 'incl. ₹{n} parking',
      'incl. ₹{t} toll + ₹{p} parking', 'Airport / station parking ₹{n}',
      'Other parking & state permit charges', 'Toll, other parking & state permit charges',
    ]) {
      expect(hiRide[k], isNotEmpty, reason: k);
    }
  });
}
