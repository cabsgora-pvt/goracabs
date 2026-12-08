import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/geo.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/booking_for.dart';
import 'package:customer_app/widgets/payment_coupon_bar.dart';
import 'package:customer_app/widgets/ride_fare_sheet.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 14 — after "Choose", ONE confirm step (Rapido's "Confirm pickup"): the
// map with the draggable pickup, the ride and its fare, payment, coupon, who
// it is for, tip and options, and one "Book <vehicle>" button. It used to be
// "Confirm pickup" and then a separate "Confirm your ride" sheet. Nothing the
// booking sends changes.
//
// Also: pickup and drop at the same place are refused, and "Switch to
// Outstation" carries the trip over instead of opening a blank screen.
// ─────────────────────────────────────────────────────────────────────────────

const _pickup = LatLng(23.0225, 72.5714);
const _drop = LatLng(23.0732, 72.6208);

class TaxiServer {
  final requests = <http.Request>[];
  num wallet = 1000;
  bool outOfZone = false;
  // Where /places/details puts the picked drop.
  LatLng placeAt = _drop;
  // Autocomplete finds nothing.
  bool noPlaces = false;
  // The admin uploaded a picture for Auto (the test client cannot load it).
  bool autoImage = false;

  List<Map<String, dynamic>> bodies(String suffix) => requests
      .where((r) => r.url.path.endsWith(suffix))
      .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
      .toList();
  int count(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).length;

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        http.Response json(Object o, [int s = 200]) => http.Response(jsonEncode(o), s);
        if (p.endsWith('/fare/estimate')) {
          if (outOfZone) return json({'outOfZone': true, 'zone': {'name': 'Ahmedabad'}});
          return json({
            'available': true,
            'distance': 8.1,
            'duration': 22,
            'vehicles': [
              {'name': 'Bike', 'fare': 120, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q-bike', 'models': ['Activa', 'Splendor', ' ']},
              {'name': 'Auto', 'fare': 160, 'etaMin': 4, 'capacity': 3, 'quoteToken': 'q-auto',
                if (autoImage) 'imageUrl': '/uploads/vehicles/v2/auto.webp'},
            ],
          });
        }
        if (p.endsWith('/payment/config')) {
          return json({'razorpay': {'enabled': true}, 'cashEnabled': true, 'walletEnabled': true});
        }
        if (p.endsWith('/wallet')) return json({'balance': wallet});
        if (p.endsWith('/promos/preview')) {
          return json({'valid': true, 'discount': 20, 'payable': 100, 'code': 'GORA10'});
        }
        if (p.endsWith('/rides/book')) return json({'ride': {'id': 'r-book', 'otp': '4821'}});
        if (p.endsWith('/rides/r-book')) {
          return json({'_id': 'r-book', 'status': 'pending', 'uiPhase': 'finding', 'service': 'taxi',
              'vehicleType': 'Bike', 'fare': 120, 'pickupLat': _pickup.latitude, 'pickupLng': _pickup.longitude});
        }
        if (p.endsWith('/rides/nearby-drivers')) return json({'drivers': []});
        if (p.endsWith('/places/autocomplete')) {
          if (noPlaces) return json({'predictions': []});
          return json({'predictions': [
            {'placeId': 'p1', 'description': 'Gate 2, Navrangpura', 'mainText': 'Gate 2', 'secondaryText': 'Navrangpura'},
          ]});
        }
        if (p.endsWith('/places/details')) {
          return json({'lat': placeAt.latitude, 'lng': placeAt.longitude, 'address': 'Gate 2, Navrangpura'});
        }
        if (p.endsWith('/places/reverse')) return json({'address': 'Navrangpura, Ahmedabad'});
        if (p.endsWith('/directions')) return json({'polyline': '_p~iF~ps|U_ulLnnqC', 'durationMin': 20, 'distanceKm': 8});
        return json({});
      });
}

late TaxiServer server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

Future<void> advance(WidgetTester tester, Duration d) async {
  for (var i = 0; i < d.inMilliseconds ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A point [m] metres north of [p].
LatLng north(LatLng p, double m) => LatLng(p.latitude + m / 111320, p.longitude);

Widget _app(Widget home, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme, home: home),
    );

TaxiBookingScreen _trip({LatLng drop = _drop, String? vehicle = 'Bike'}) => TaxiBookingScreen(
      fromLocation: 'Shop 14, Navrangpura, Ahmedabad', toLocation: 'Silver Oak Residency, Bodakdev',
      initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude,
      initialDropLat: drop.latitude, initialDropLng: drop.longitude,
      preselectedVehicle: vehicle,
    );

/// Pumps [home] at [size], capturing layout overflows.
Future<List<String>> open(WidgetTester tester, Widget home,
    {Size size = const Size(400, 860), bool dark = false}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  final overflows = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed')) {
      overflows.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  addTearDown(() => FlutterError.onError = previous);
  await act(() async {
    await tester.pumpWidget(_app(home, dark: dark));
    await advance(tester, const Duration(seconds: 1));
  });
  return overflows;
}

Future<void> toConfirm(WidgetTester tester, {String vehicle = 'Bike'}) => act(() async {
      await tester.tap(find.text('Choose $vehicle'.replaceFirst('Choose ', 'Choose ')));
      await advance(tester, const Duration(milliseconds: 600));
    });

/// The sheet up, to reach tip and options.
Future<void> expandSheet(WidgetTester tester) async {
  await tester.drag(find.text('Confirm pickup'.tr), const Offset(0, -600));
  await advance(tester, const Duration(milliseconds: 400));
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
  while (tester.takeException() != null) {}
}

void main() {
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);
  setUp(() {
    server = TaxiServer();
    SharedPreferences.setMockInitialValues({'token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });

  group('one confirm step', () {
    testWidgets("an admin picture that does not load: Gora's own auto in its place (row, sheet)", (tester) async {
      server.autoImage = true;
      await open(tester, _trip(vehicle: 'Auto'));
      await toConfirm(tester, vehicle: 'Auto');
      final row = find.byKey(const ValueKey('confirm-vehicle'));
      List<String> assetsIn(Finder f) => tester
          .widgetList<Image>(find.descendant(of: f, matching: find.byType(Image)))
          .map((i) => i.image)
          .whereType<AssetImage>()
          .map((a) => a.assetName)
          .toList();
      Future<void> settleImages(Finder f) async {
        for (var i = 0; i < 10 && assetsIn(f).where((a) => a.endsWith('auto.webp')).isEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump();
        }
      }
      expect(find.descendant(of: row, matching: find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage)),
          findsOneWidget, reason: "the admin's picture is asked for first");
      await settleImages(row);
      expect(assetsIn(row), ['assets/images/vehicles/auto.webp']);
      await act(() async {
        await tester.tap(find.descendant(of: row, matching: find.text('Auto')));
        await advance(tester, const Duration(milliseconds: 600));
      });
      final hero = find.byType(VehicleHeroTile);
      await settleImages(hero);
      expect(assetsIn(hero), ['assets/images/vehicles/backdrop.webp', 'assets/images/vehicles/auto.webp']);
      expect(assetsIn(find.byKey(const ValueKey('ride-fleet'))), ['assets/images/vehicles/fleet_auto.webp']);
      await teardown(tester);
    });

    testWidgets('pickup, the ride and its fare, payment, coupon, who for and Book — on one screen', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      expect(find.text('Confirm pickup'), findsOneWidget);
      expect(find.textContaining('green pin'), findsOneWidget);
      // The ride and its fare.
      expect(find.descendant(of: find.byKey(const ValueKey('confirm-vehicle')), matching: find.text('₹120')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('confirm-route')), matching: find.text('Shop 14, Navrangpura, Ahmedabad')),
          findsOneWidget);
      // Payment and coupon above the one Book button.
      final cta = find.byKey(const ValueKey('confirm-cta'));
      expect(find.descendant(of: cta, matching: find.byType(PaymentCouponBar)), findsOneWidget);
      expect(find.descendant(of: cta, matching: find.text('Cash')), findsOneWidget);
      expect(find.descendant(of: cta, matching: find.text('Coupon')), findsOneWidget);
      expect(find.descendant(of: cta, matching: find.byType(BookingForChip)), findsOneWidget);
      expect(find.descendant(of: cta, matching: find.text('Book Bike')), findsOneWidget);
      // No second step.
      expect(find.text('Confirm Pickup'), findsNothing);
      expect(find.text('Confirm your ride'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      // The pickup pin is still the draggable green one, on the same map.
      final pin = tester.widget<GoogleMap>(find.byType(GoogleMap)).markers.firstWhere((m) => m.markerId.value == 'pickup');
      expect(pin.draggable, isTrue);
      expect(pin.icon.toJson(), ['defaultMarker', BitmapDescriptor.hueGreen]);
      // Tip and options further down the same sheet.
      await expandSheet(tester);
      expect(find.text('Add Tip'), findsOneWidget);
      expect(find.text('Prefer a female driver'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('the booking is sent exactly as before: quote token, payment mode, coupon code, tip', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      await act(() async {
        // Wallet, from the payment pill.
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('confirm-cta')), matching: find.text('Cash')));
        await advance(tester, const Duration(milliseconds: 500));
        await tester.tap(find.text('Gora Wallet'));
        await advance(tester, const Duration(milliseconds: 500));
        // A coupon the server previews.
        await tester.tap(find.text('Coupon'));
        await advance(tester, const Duration(milliseconds: 400));
        await tester.enterText(find.byType(TextField), 'gora10');
        await tester.tap(find.byKey(const ValueKey('coupon-apply')));
        await advance(tester, const Duration(milliseconds: 800));
        // A ₹20 tip.
        await expandSheet(tester);
        await tester.tap(find.text('₹20'));
        await advance(tester, const Duration(milliseconds: 300));
        expect(find.text('(₹20 tip added)'), findsOneWidget);
        await tester.tap(find.text('Book Bike'));
        await advance(tester, const Duration(seconds: 1));
      });
      final body = server.bodies('/rides/book').single;
      expect(body.keys.toSet(), {
        'clientRequestId', 'pickupAddress', 'dropAddress', 'pickupLat', 'pickupLng', 'dropLat', 'dropLng',
        'service', 'vehicleType', 'fare', 'tip', 'distance', 'duration', 'stops', 'paymentMode', 'couponCode',
        'quoteToken', 'preferFemaleDriver', 'bookingFor',
      });
      expect(body['quoteToken'], 'q-bike');
      expect(body['paymentMode'], 'wallet');
      expect(body['couponCode'], 'GORA10');
      expect(body['fare'], 120, reason: 'the quoted fare in full; the server takes the coupon off');
      expect(body['tip'], 20);
      expect(body['vehicleType'], 'Bike');
      expect(body['bookingFor'], 'self');
      expect(body['pickupLat'], _pickup.latitude);
      expect(body['dropLat'], _drop.latitude);
      expect(body['pickupAddress'], 'Shop 14, Navrangpura, Ahmedabad');
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('a wallet short of the fare says so, with Add money, right there', (tester) async {
      server.wallet = 50;
      await open(tester, _trip());
      await toConfirm(tester);
      await act(() async {
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('confirm-cta')), matching: find.text('Cash')));
        await advance(tester, const Duration(milliseconds: 500));
        expect(find.byKey(const ValueKey('picker-wallet-add-money')), findsOneWidget);
        await tester.tap(find.text('Gora Wallet'));
        await advance(tester, const Duration(milliseconds: 500));
      });
      expect(find.byKey(const ValueKey('wallet-short-notice')), findsOneWidget);
      expect(find.text('Wallet ₹50 · ₹70 short of the fare'), findsOneWidget);
      expect(find.byKey(const ValueKey('wallet-short-add-money')), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('fares keep refreshing on the confirm step', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      final before = server.count('/fare/estimate');
      await act(() => advance(tester, const Duration(seconds: 21)));
      expect(server.count('/fare/estimate'), greaterThan(before));
      expect(find.text('Book Bike'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('Back (and Change) on the confirm step return to the vehicle list', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      await act(() async {
        await tester.tap(find.byTooltip('Back'));
        await advance(tester, const Duration(milliseconds: 500));
      });
      expect(find.text('Choose a ride'), findsOneWidget);
      expect(find.byType(TaxiBookingScreen), findsOneWidget, reason: 'not out of the booking');
      await toConfirm(tester);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('confirm-change-vehicle')));
        await advance(tester, const Duration(milliseconds: 500));
      });
      expect(find.text('Choose a ride'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('a tap on the ride opens its sheet, Ola-style: the vehicle, features, fare card, fleet, Done', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      await act(() async {
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('confirm-vehicle')), matching: find.text('Bike')));
        await advance(tester, const Duration(milliseconds: 600));
      });
      final sheet = find.byType(RideFareSheet);
      expect(sheet, findsOneWidget);
      // The vehicle and its tagline (no admin tagline here: the app's default).
      final header = find.byKey(const ValueKey('ride-sheet-header'));
      expect(find.descendant(of: header, matching: find.text('Bike')), findsOneWidget);
      expect(find.descendant(of: header, matching: find.text('Quick Rides')), findsOneWidget);
      // Its picture stands in front of a few buildings (Ola's tile); no admin
      // picture here, so Gora's own bike.
      final hero = find.descendant(of: header, matching: find.byType(VehicleHeroTile));
      expect(hero, findsOneWidget);
      expect(
          tester.widgetList<Image>(find.descendant(of: hero, matching: find.byType(Image)))
              .map((i) => i.image).whereType<AssetImage>().map((a) => a.assetName),
          containsAll(['assets/images/vehicles/backdrop.webp', 'assets/images/vehicles/bike.webp']));
      for (final p in ['Doorstep\npickup', 'Live\ntracking', 'OTP\nride start']) {
        expect(find.descendant(of: find.byKey(const ValueKey('ride-perks')), matching: find.text(p)), findsOneWidget, reason: p);
      }
      expect(find.text('Fare Breakdown'), findsNothing, reason: 'the vehicle heads the sheet now');
      final card = find.byKey(const ValueKey('fare-card'));
      expect(find.descendant(of: card, matching: find.text('Total fare')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('ride-fare-total'))).data, '₹120', reason: "the row's own figure");
      // No toll or parking on this trip: the whole fare is the trip.
      expect(tester.widget<Text>(find.byKey(const ValueKey('ride-fare-trip'))).data, '₹120');
      expect(find.descendant(of: card, matching: find.textContaining(RegExp(r'^Your trip \(\d+\.\d km · \d+ min\)$'))), findsOneWidget);
      expect(find.byKey(const ValueKey('ride-fare-toll')), findsNothing);
      expect(find.byKey(const ValueKey('ride-fare-parking')), findsNothing);
      // Our fleet: three bikes, then the admin's models for Bike.
      expect(
          (tester.widget<Image>(find.descendant(of: find.byKey(const ValueKey('ride-fleet')), matching: find.byKey(const ValueKey('fleet-picture'))))
                  .image as AssetImage)
              .assetName,
          'assets/images/vehicles/fleet_bike.webp');
      expect(find.descendant(of: find.byKey(const ValueKey('ride-fleet')), matching: find.text('Activa, Splendor or similar')),
          findsOneWidget);
      final note = find.descendant(of: card, matching: find.byKey(const ValueKey('fare-note')));
      expect(note, findsOneWidget, reason: 'the fine print is inside the fare card');
      final text = tester.widget<Text>(note).data!;
      expect(text, FareNote.sentences().join(' '));
      for (final s in [
        'This fare, with any coupon, is fixed when you book.',
        'distance and time of your route',
        'already includes any toll and parking',
        'A cancellation fee may apply once a driver has accepted.',
        'The invoice is in Your trips after the trip.',
      ]) {
        expect(text, contains(s));
      }
      expect(text, isNot(contains('stop')), reason: 'no stops on this trip: no waiting charge to mention');
      expect(find.textContaining('confirmed by Gora'), findsNothing, reason: 'the old one-liner is replaced');
      // Done (black on light, like the reference) closes it, back on the confirm step.
      final done = find.byKey(const ValueKey('ride-sheet-done'));
      expect(tester.widget<PrimaryRideButton>(done).color, kBlackCta);
      expect(find.descendant(of: done, matching: find.text('Done')), findsOneWidget);
      await act(() async {
        await tester.ensureVisible(done);
        await tester.pump();
        await tester.tap(done);
        await advance(tester, const Duration(milliseconds: 600));
      });
      expect(sheet, findsNothing);
      expect(find.text('Confirm pickup'), findsOneWidget);
      // Nothing about the booking changed: Book still sends the same quote.
      await act(() async {
        await tester.tap(find.text('Book Bike'));
        await advance(tester, const Duration(seconds: 1));
      });
      final book = server.bodies('/rides/book').single;
      expect(book['quoteToken'], 'q-bike');
      expect(book['vehicleType'], 'Bike');
      await teardown(tester);
    });

    testWidgets('booking for someone else is on the confirm step and booked', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('booking-for-chip')));
        await advance(tester, const Duration(milliseconds: 500));
        await tester.tap(find.byKey(const ValueKey('booking-for-other')));
        await advance(tester, const Duration(milliseconds: 300));
        await tester.enterText(find.byKey(const ValueKey('passenger-name')), 'Asha Patel');
        await tester.enterText(find.byKey(const ValueKey('passenger-phone')), '98250 12345');
        await tester.tap(find.byKey(const ValueKey('booking-for-done')));
        await advance(tester, const Duration(milliseconds: 500));
        await tester.tap(find.text('Book Bike'));
        await advance(tester, const Duration(seconds: 1));
      });
      final body = server.bodies('/rides/book').single;
      expect(body['bookingFor'], 'other');
      expect(body['passengerName'], 'Asha Patel');
      expect(body['passengerPhone'], '9825012345');
      await teardown(tester);
    });
  });

  group('pickup and drop at the same place', () {
    test('within 100 m is the same place', () {
      expect(isSamePlace(_pickup, north(_pickup, 60)), isTrue);
      expect(isSamePlace(_pickup, north(_pickup, 150)), isFalse);
      expect(haversineMeters(_pickup.latitude, _pickup.longitude, north(_pickup, 60).latitude, _pickup.longitude),
          closeTo(60, 1));
    });

    testWidgets('a trip that starts and ends at one spot is refused before the confirm step', (tester) async {
      await open(tester, _trip(drop: north(_pickup, 40)));
      expect(find.byKey(const ValueKey('same-place-warning')), findsOneWidget);
      expect(find.text(kSamePlaceMessage), findsWidgets);
      await act(() async {
        await tester.tap(find.text('Choose Bike'));
        await advance(tester, const Duration(milliseconds: 600));
      });
      expect(find.byKey(const ValueKey('same-place-snack')), findsOneWidget);
      expect(find.text('Confirm pickup'), findsNothing);
      expect(server.count('/rides/book'), 0);
      // "Change drop" goes back to choose another one.
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('same-place-change')));
        await advance(tester, const Duration(milliseconds: 400));
      });
      expect(find.text('Plan your ride'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('dragging the pickup pin onto the drop blocks Book', (tester) async {
      await open(tester, _trip());
      await toConfirm(tester);
      final pin = tester.widget<GoogleMap>(find.byType(GoogleMap)).markers.firstWhere((m) => m.markerId.value == 'pickup');
      await act(() async {
        pin.onDragEnd!(north(_drop, 30));
        await advance(tester, const Duration(milliseconds: 500));
      });
      expect(find.byKey(const ValueKey('same-place-warning')), findsOneWidget);
      await act(() async {
        await tester.tap(find.text('Book Bike'));
        await advance(tester, const Duration(seconds: 1));
      });
      expect(find.byKey(const ValueKey('same-place-snack')), findsOneWidget);
      expect(server.count('/rides/book'), 0);
      expect(find.byType(ActiveRideScreen), findsNothing);
      await teardown(tester);
    });

    testWidgets('a drop picked at the pickup is taken off again, with the reason', (tester) async {
      server.placeAt = north(_pickup, 25);
      await open(tester, TaxiBookingScreen(
          fromLocation: 'Current Location', initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude));
      await act(() async {
        await tester.enterText(find.widgetWithText(TextField, 'Where to?'), 'Gate');
        await advance(tester, const Duration(milliseconds: 700));
        await tester.tap(find.text('Gate 2'));
        await advance(tester, const Duration(milliseconds: 700));
      });
      expect(find.byKey(const ValueKey('same-place-snack')), findsOneWidget);
      expect(find.text('Plan your ride'), findsOneWidget, reason: 'not on to the vehicles');
      expect(find.text('Gate 2, Navrangpura'), findsNothing, reason: 'the same-place drop is removed');
      await teardown(tester);
    });

    testWidgets('the map pin left on the pickup is not a drop', (tester) async {
      await open(tester, TaxiBookingScreen(
          fromLocation: 'Current Location', initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude));
      await act(() async {
        await tester.tap(find.text('Set location on map'));
        await advance(tester, const Duration(milliseconds: 500));
        await tester.tap(find.text('Confirm Location'));
        await advance(tester, const Duration(milliseconds: 500));
      });
      expect(find.byKey(const ValueKey('same-place-snack')), findsOneWidget);
      expect(find.text('Choose a ride'), findsNothing);
      await teardown(tester);
    });
  });

  group('out of the city', () {
    testWidgets('"Switch to Outstation" opens Outstation with this pickup and drop', (tester) async {
      server.outOfZone = true;
      await open(tester, _trip());
      expect(find.text('Out of City'), findsOneWidget);
      await act(() async {
        await tester.tap(find.text('Switch to Outstation'));
        await advance(tester, const Duration(seconds: 1));
      });
      final out = tester.widget<OutstationScreen>(find.byType(OutstationScreen));
      expect(out.initialPickupLat, _pickup.latitude);
      expect(out.initialPickupLng, _pickup.longitude);
      expect(out.initialPickupAddress, 'Shop 14, Navrangpura, Ahmedabad');
      expect(out.initialTo, 'Silver Oak Residency, Bodakdev');
      expect(out.initialToLat, _drop.latitude);
      expect(out.initialToLng, _drop.longitude);
      expect(find.byType(TaxiBookingScreen), findsNothing, reason: 'replaced');
      await teardown(tester);
    });

    test('a placeholder pickup is looked up there; a drop never picked is left out', () {
      final o = outstationForTrip(pickupText: 'Current Location', pickup: _pickup, dropText: 'Bodakdev', drop: null);
      expect(o.initialPickupAddress, isNull);
      expect(o.initialPickupLat, _pickup.latitude);
      expect(o.initialTo, isNull);
      expect(o.initialToLat, isNull);
      final none = outstationForTrip(pickupText: 'Navrangpura', pickup: null, dropText: '', drop: _drop);
      expect(none.initialPickupLat, isNull);
      expect(none.initialPickupAddress, isNull);
      expect(none.initialTo, isNull);
    });
  });

  group('320 px, dark, Hindi', () {
    tearDown(() => L10n.debugSet('en'));

    test('the new strings have Hindi', () {
      for (final k in ['Book {vehicle}', kSamePlaceMessage, 'Change drop', 'Confirm pickup', 'Total Fare',
          '(₹{n} tip added)', 'Add Tip', 'Prefer a female driver',
          // Every sentence the fare card's fine print can show (ride, ride with stops, parcel).
          ...FareNote.sentences(withStops: true), ...FareNote.sentences(parcel: true)]) {
        expect(hiStrings[k], isNotNull, reason: k);
        expect(RegExp('[ऀ-ॿ]').hasMatch(hiStrings[k]!), isTrue, reason: k);
      }
    });

    for (final dark in [false, true]) {
      testWidgets('the confirm step fits 320 px in Hindi (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        final overflows = await open(tester, _trip(), size: const Size(320, 568), dark: dark);
        await act(() async {
          await tester.tap(find.text('Choose {vehicle}'.trf({'vehicle': 'Bike'.tr})));
          await advance(tester, const Duration(milliseconds: 600));
        });
        expect(find.text('Confirm pickup'.tr), findsOneWidget);
        expect(find.text('Book {vehicle}'.trf({'vehicle': 'Bike'.tr})), findsOneWidget);
        expect(find.text('Book Bike'), findsNothing, reason: 'no English left on the button');
        await expandSheet(tester);
        // The fare card and its fine print fit too, all in Hindi.
        await act(() async {
          await tester.ensureVisible(find.byKey(const ValueKey('confirm-vehicle'), skipOffstage: false));
          await tester.pump();
          await tester.tap(find.descendant(of: find.byKey(const ValueKey('confirm-vehicle')), matching: find.text('Bike'.tr)));
          await advance(tester, const Duration(milliseconds: 600));
        });
        final note = tester.widget<Text>(find.byKey(const ValueKey('fare-note'))).data!;
        expect(note, FareNote.sentences().map((s) => hiStrings[s]!).join(' '));
        expect(RegExp('[A-Za-z]{3,}').hasMatch(note), isFalse, reason: 'no English left: $note');
        // The whole sheet in Hindi: the vehicle, its tagline, features, fare card, fleet, Done.
        final sheetTexts = tester.widgetList<Text>(find.descendant(of: find.byType(RideFareSheet), matching: find.byType(Text)))
            .map((t) => t.data ?? '').where((s) => s.isNotEmpty).toList();
        for (final t in [hiStrings['Bike']!, hiStrings['Quick Rides']!, hiStrings['Doorstep\npickup']!,
            hiStrings['Live\ntracking']!, hiStrings['OTP\nride start']!, hiStrings['Total fare']!, hiStrings['Our fleet']!,
            hiStrings['Done']!]) {
          expect(sheetTexts.contains(t), isTrue, reason: '"$t" missing in $sheetTexts');
        }
        for (final s in sheetTexts) {
          // Only figures, model names and "OTP" may stay in Latin letters.
          final latin = s.replaceAll('OTP', '').replaceAll(RegExp('Activa|Splendor'), '');
          expect(RegExp('[A-Za-z]{3,}').hasMatch(latin), isFalse, reason: 'English left: "$s"');
        }
        if (dark) {
          final ctx = tester.element(find.byKey(const ValueKey('fare-card')));
          final card = tester.widget<Container>(find.byKey(const ValueKey('fare-card')));
          expect((card.decoration as BoxDecoration).color, isNot(Colors.white), reason: 'the dark card colour');
          expect(tester.widget<Text>(find.byKey(const ValueKey('fare-note'))).style!.color, RideUi.muted(ctx));
          // Dark keeps the brand orange button, not the black one.
          expect(tester.widget<PrimaryRideButton>(find.byKey(const ValueKey('ride-sheet-done'))).color, isNull);
        }
        // Done is reachable on a 568 px phone (the sheet scrolls).
        await act(() async {
          await tester.ensureVisible(find.byKey(const ValueKey('ride-sheet-done')));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('ride-sheet-done')));
          await advance(tester, const Duration(milliseconds: 600));
        });
        expect(find.byKey(const ValueKey('fare-card')), findsNothing, reason: 'OK closed it');
        // The pickup dragged onto the drop: the warning fits too.
        final pin = tester.widget<GoogleMap>(find.byType(GoogleMap)).markers.firstWhere((m) => m.markerId.value == 'pickup');
        await act(() async {
          pin.onDragEnd!(_drop);
          await advance(tester, const Duration(milliseconds: 500));
        });
        expect(find.text(kSamePlaceMessage.tr, skipOffstage: false), findsWidgets);
        if (dark) {
          // The sheet and the bar are the dark card colour, not white.
          final ctx = tester.element(find.byKey(const ValueKey('confirm-cta')));
          expect(Theme.of(ctx).brightness, Brightness.dark);
          final bar = tester.widget<Container>(find.descendant(
              of: find.byKey(const ValueKey('confirm-cta')), matching: find.byType(Container)).first);
          expect((bar.decoration as BoxDecoration).color, isNot(Colors.white));
        }
        expect(overflows, isEmpty);
        await teardown(tester);
      });
    }
  });

  group('a drop handed over as text only', () {
    testWidgets('is looked up, then quoted and booked at its real point, not the pickup', (tester) async {
      server.placeAt = _drop;
      await open(tester, TaxiBookingScreen(
        fromLocation: 'Shop 14, Navrangpura, Ahmedabad', toLocation: 'Silver Oak Residency, Bodakdev',
        initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude, preselectedVehicle: 'Bike',
      ));
      await act(() => advance(tester, const Duration(seconds: 2)));
      expect(server.count('/places/details'), greaterThan(0), reason: 'the text was looked up');
      final est = server.bodies('/fare/estimate').last;
      expect(est['dropLat'], _drop.latitude);
      expect(est['dropLng'], _drop.longitude);
      await teardown(tester);
    });

    testWidgets('not found: the drop is cleared and the rider asked to choose it again', (tester) async {
      server.noPlaces = true;
      await open(tester, TaxiBookingScreen(
        fromLocation: 'Shop 14, Navrangpura, Ahmedabad', toLocation: 'Nowhere Lane',
        initialPickupLat: _pickup.latitude, initialPickupLng: _pickup.longitude, preselectedVehicle: 'Bike',
      ));
      await act(() => advance(tester, const Duration(seconds: 2)));
      expect(find.byKey(const ValueKey('drop-not-found-snack')), findsOneWidget);
      expect(server.count('/rides/book'), 0);
      await teardown(tester);
    });
  });
}
