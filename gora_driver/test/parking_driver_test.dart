import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/history/ride_fare_lines.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/l10n/hi_account.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/services/ride_alert_service.dart';

import 'ride_shell_test.dart' as shell;

// Airport / station parking (server lib/parking): in the rider's price, kept
// apart from the fare, no commission on it, all of it the driver's — like the
// admin's toll per km.
void main() {
  Map<String, dynamic> feed(Map<String, dynamic> extra) => {
        'id': 'p1', 'service': 'taxi', 'fare': 200, 'tip': 0, 'autoToll': 0,
        'parkingCharge': 70, 'totalFare': 270, 'estDriverEarning': 230,
        'parkingLines': [
          {'name': 'Jaipur Airport', 'side': 'pickup', 'fee': 50},
          {'name': 'Jaipur Junction', 'side': 'drop', 'fee': 20},
        ],
        ...extra,
      };

  group('request card money', () {
    test('parking taken out of the estimate and shown beside it', () {
      // Server: 200 − 40 commission + 70 parking = 230.
      final m = requestMoney(RideRequestModel.fromJson(feed({})));
      expect(m.headline, 160);
      expect(m.parking, 70);
      expect(m.estimated, isTrue);
      expect(plusParkingText(m.parking), '+ ₹70 parking');
    });

    test('with tip and toll too: each its own figure', () {
      final m = requestMoney(RideRequestModel.fromJson(feed({'tip': 20, 'autoToll': 35, 'totalFare': 325, 'estDriverEarning': 285})));
      expect((m.headline, m.tip, m.toll, m.parking), (160, 20, 35, 70));
    });

    test('older server without an estimate: the ride fare, parking beside', () {
      final m = requestMoney(RideRequestModel.fromJson(feed({'estDriverEarning': null})));
      expect((m.headline, m.estimated, m.parking), (200, false, 70));
    });

    test('no parking: unchanged', () {
      final m = requestMoney(RideRequestModel.fromJson(feed({'parkingCharge': null, 'parkingLines': null, 'totalFare': 200, 'estDriverEarning': 160})));
      expect((m.headline, m.parking), (160, 0));
    });

    test('heads-up alert says the same headline as the card', () {
      expect(alertMoneyText(feed({})), '₹160');
    });

    test('area names read once each, in order', () {
      final r = RideRequestModel.fromJson(feed({}));
      expect(r.parkingPlaces, ['Jaipur Airport', 'Jaipur Junction']);
      expect(parkingPlacesOf([{'name': 'A'}, {'name': 'A'}, {'name': ''}, 'x']), ['A']);
      expect(parkingPlacesOf(null), isEmpty);
    });
  });

  group('ride history bill', () {
    Map<String, dynamic> done(Map<String, dynamic> extra) => {
          '_id': 't1', 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab',
          'fare': 200, 'tip': 0, 'commissionAmount': 40, 'commissionPercent': 20, 'paymentMode': 'cash',
          ...extra,
        };
    num sum(List<FareLine> l, FareLineKind k) => l.where((x) => x.kind == k).fold<num>(0, (s, x) => s + x.amount);

    test('a parking charge line inside the total; commission on the fare only', () {
      final l = fareLinesOf(RideRecord(done({'parkingCharge': 70, 'totalFare': 270, 'driverEarning': 230})), english: true);
      final pk = l.where((x) => x.label == 'Parking charges (all yours, no commission)').toList();
      expect(pk, hasLength(1));
      expect(pk.single.amount, 70);
      expect(pk.single.kind, FareLineKind.charge);
      expect(sum(l, FareLineKind.charge), 270);
      expect(sum(l, FareLineKind.total), 270);
      expect(sum(l, FareLineKind.total) - sum(l, FareLineKind.deduction), sum(l, FareLineKind.earning));
    });

    test('an old record without totalFare still adds toll and parking', () {
      expect(RideRecord(done({'autoToll': 30, 'parkingCharge': 70})).totalFare, 300);
    });

    test('no parking → no line', () {
      final l = fareLinesOf(RideRecord(done({'totalFare': 200, 'driverEarning': 160})), english: true);
      expect(l.any((x) => x.label.startsWith('Parking')), isFalse);
    });
  });

  group('on the ride', () {
    setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
    tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);
    setUp(() {
      SharedPreferences.setMockInitialValues({'driver_token': 't'});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
      );
    });

    testWidgets('a note says the parking is in the fare and is all theirs', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(parkingCharge: 70, parkingPlaces: const ['Jaipur Airport']));
      await shell.showDetails(tester);
      expect(find.byKey(const ValueKey('parking_included_note')), findsOneWidget);
      expect(find.textContaining('Parking ₹70 (Jaipur Airport)'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('no parking → no note', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride());
      await shell.showDetails(tester);
      expect(find.byKey(const ValueKey('parking_included_note')), findsNothing);
      await shell.teardown(tester);
    });
  });

  test('Hindi for every parking string', () {
    for (final k in [
      '+ ₹{n} parking',
      'Parking ₹{n} is included in this fare — all yours, no commission.',
      'Parking ₹{n} ({place}) is included in this fare — all yours, no commission.',
    ]) {
      expect(hiRide[k], isNotEmpty, reason: k);
    }
    expect(hiAccount['Parking charges (all yours, no commission)'], isNotEmpty);
  });
}
