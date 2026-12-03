// The background heads-up alert shows the same money as the request card:
// the driver's own part and "+ ₹tip" — never the rider's total price.
import 'package:flutter_test/flutter_test.dart';
import 'package:gora_driver/services/ride_alert_service.dart';

Map<String, dynamic> ride([Map<String, dynamic> extra = const {}]) => {
      'id': 'r1', 'service': 'taxi', 'riderName': 'Rahul', 'vehicleType': 'Cab',
      'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar',
      'fare': 200, 'tip': 0, 'totalFare': 200, 'paymentMode': 'cash', 'status': 'pending',
      ...extra,
    };

void main() {
  test('with the server estimate: the driver part, not the rider price', () {
    // Rider pays 200 + 20 tip; the driver keeps 180 + 20 tip = 200.
    final r = ride({'tip': 20, 'totalFare': 220, 'estDriverEarning': 200});
    expect(alertMoneyText(r), '₹180 + ₹20 tip');
    final t = incomingAlertText([r]);
    expect(t.title, 'New Ride Request  ₹180 + ₹20 tip');
    expect(t.title.contains('220'), isFalse, reason: "the rider's total is not shown");
  });

  test('no tip: just the figure', () {
    expect(alertMoneyText(ride({'estDriverEarning': 170})), '₹170');
  });

  test('toll stays out of the headline', () {
    expect(alertMoneyText(ride({'autoToll': 35, 'estDriverEarning': 205})), '₹170');
  });

  test('older server without an estimate: the ride fare, tip apart', () {
    expect(alertMoneyText(ride({'tip': 30, 'totalFare': 230})), '₹200 + ₹30 tip');
  });

  test('several requests: the nearest one, same figure', () {
    final t = incomingAlertText([ride({'estDriverEarning': 150}), ride(), ride()]);
    expect(t.title, '3 new ride requests');
    expect(t.body, startsWith('Nearest ₹150'));
  });
}
