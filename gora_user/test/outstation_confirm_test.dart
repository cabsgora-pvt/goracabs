import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/outstation_confirm.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The outstation booking sheet, laid out like the Uber intercity screen the
// client sent: when, pick-up → drop-off, the price breakdown and "Things to
// keep in mind" — every note true to how the trip is billed (tolls the driver
// adds are paid to him directly; toll per km and airport / station parking are
// in the fare). What is booked and paid does not change.
// ─────────────────────────────────────────────────────────────────────────────

const _pickup = 'DLF Cyber City, Sector 24, Gurugram, Haryana 122002';
const _drop = 'Hawa Mahal Road, Badi Choupad, Jaipur, Rajasthan 302002';

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

/// SUV: toll per km and a station's parking in its fare. Sedan: neither.
Map<String, dynamic> _suv(bool rt) => {
      'name': 'SUV', 'capacity': 6, 'fare': rt ? 9800 : 5400, 'etaMin': 6, 'imageUrl': '',
      'quoteToken': rt ? 'q-SUV-rt' : 'q-SUV', 'driverAllowance': 300, 'kmLimitPerDay': 300,
      'parking': 30, 'parkingLines': [{'name': 'Jaipur Junction', 'side': 'drop', 'fee': 30}, {'name': 'Free Lot', 'side': 'pickup', 'fee': 0}],
      'breakdown': {'base': rt ? 9320 : 4920, 'toll': 450, 'tollPerKm': 1.5, 'parking': 30, 'extraKmRate': 13, 'days': 1},
    };
Map<String, dynamic> _sedan(bool rt) => {
      'name': 'Sedan', 'capacity': 4, 'fare': rt ? 8200 : 4600, 'etaMin': 6, 'imageUrl': '',
      'quoteToken': rt ? 'q-Sedan-rt' : 'q-Sedan', 'nightHaltCharge': rt ? 250 : 0, 'models': ['Dzire', ' ', 'Aura'],
      'breakdown': {'base': rt ? 8200 : 4600, 'days': 1, if (rt) 'perKm': 15},
    };

MockClient _server(List<http.Request> booked, List<Map<String, dynamic>> previews) => MockClient((req) async {
      final p = req.url.path;
      if (p.endsWith('/places/reverse')) return _json({'address': _pickup});
      if (p.endsWith('/places/autocomplete')) {
        return _json({'predictions': [
          {'placeId': 'hawa', 'description': _drop, 'mainText': 'Hawa Mahal', 'secondaryText': 'Badi Choupad, Jaipur, Rajasthan'},
        ]});
      }
      if (p.endsWith('/places/details')) return _json({'lat': 26.9239, 'lng': 75.8267, 'address': _drop});
      if (p.endsWith('/payment/config')) return _json({'razorpay': {'enabled': false}, 'walletEnabled': true});
      if (p.endsWith('/fare/estimate')) {
        final rt = (jsonDecode(req.body) as Map)['tripType'] == 'round_trip';
        return _json({'available': true, 'oneWayKm': 268, 'oneWayMin': 310, 'vehicles': [_sedan(rt), _suv(rt)]});
      }
      if (p.endsWith('/promos/preview')) {
        final b = jsonDecode(req.body) as Map<String, dynamic>;
        previews.add(b);
        return _json({'valid': true, 'discount': 400, 'payable': (b['fare'] as num) - 400});
      }
      if (p.endsWith('/rides/book')) {
        booked.add(req);
        return _json({'ride': {'id': 'r-out-9', 'otp': '4821'}});
      }
      if (p.endsWith('/rides/r-out-9')) {
        return _json({'_id': 'r-out-9', 'service': 'outstation', 'status': 'pending', 'uiPhase': 'finding',
          'pickupAddress': _pickup, 'dropAddress': _drop, 'fare': 5400, 'paymentMode': 'cash',
          'pickupLat': 28.4950, 'pickupLng': 77.0895, 'dropLat': 26.9239, 'dropLng': 75.8267});
      }
      return _json({});
    });

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The bundled pictures shown under [within].
List<String> _assets(WidgetTester tester, Finder within) => tester
    .widgetList<Image>(find.descendant(of: within, matching: find.byType(Image)))
    .map((i) => i.image)
    .whereType<AssetImage>()
    .map((a) => a.assetName)
    .toList();

/// The fine print under the estimated fare, line by line.
List<String> _fine(WidgetTester tester) => tester
    .widgetList<Text>(find.descendant(of: find.byKey(const ValueKey('os-fine-print')), matching: find.byType(Text)))
    .map((t) => t.data ?? '')
    .toList();

/// ⓘ on the vehicle row named [name]: its details sheet.
Future<void> _openDetails(WidgetTester tester, String name) async {
  final row = find.byWidgetPredicate((w) => w is VehicleOptionRow && w.name == name);
  await tester.tap(find.descendant(of: row, matching: find.byIcon(Icons.info_outline)));
  await wait(tester, 800);
}

Finder _inSheet(Finder f) => find.descendant(of: find.byKey(const ValueKey('keep-in-mind')), matching: f);

String _text(WidgetTester tester, Finder row) =>
    tester.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text))).map((t) => t.data).join(' | ');

/// From the where-to form to the vehicle list, the vehicle priced [price]
/// picked ([roundTrip]: the round trip, its date drawer closed; [withStop]: a
/// stop added on the way).
Future<void> _toVehicle(WidgetTester tester, String price, {bool roundTrip = false, bool withStop = false}) async {
  await tester.enterText(find.byType(TextField).at(1), 'Hawa Mahal');
  await wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal'));
  await wait(tester, 400);
  await tester.tap(find.text('Confirm Location'.tr));
  await wait(tester, 1500);
  if (withStop) {
    await tester.tap(find.text('Add city / stop'.tr));
    await wait(tester, 500);
    await tester.enterText(find.byType(TextField).last, 'Hawa Mahal');
    await wait(tester, 800);
    await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal').last);
    await wait(tester, 1500);
  }
  final sheet = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
  await tester.drag(sheet, const Offset(0, -600), warnIfMissed: false);
  await wait(tester, 400);
  if (roundTrip) {
    await tester.tap(find.text('Round trip'.tr));
    await wait(tester, 600);
    // Choosing the trip type opens the schedule drawer; close it.
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await wait(tester, 600);
  }
  await tester.scrollUntilVisible(find.text(price), 150, scrollable: sheet);
  await wait(tester, 300);
  await tester.tap(find.text(price).first);
  await wait(tester, 500);
}

Widget _app({bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme, home: const OutstationScreen()),
    );

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await wait(tester, 1000);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({'token': 'test'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
      switch (call.method) {
        case 'isLocationServiceEnabled': return true;
        case 'checkPermission':
        case 'requestPermission': return 3;
        case 'getCurrentPosition':
        case 'getLastKnownPosition':
          return <String, dynamic>{
            'latitude': 28.4950, 'longitude': 77.0895, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
            'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
          };
      }
      return null;
    });
  });
  tearDown(() => L10n.debugSet('en'));

  group('the notes', () {
    List<String> lines(List<KeepInMindItem> items) => [for (final i in items) '${i.title} — ${i.subtitle}'];

    test('no toll per km, no parking: tolls are paid to the driver, paid parking is extra', () {
      expect(lines(outstationChargeNotes(bk: const {})), [
        'Tolls are extra — Your driver adds each toll in the app as it is paid. Pay the driver directly at the end of the trip.',
        'State permit and state tax are extra — If your route needs them, pay the driver directly.',
        'Parking charges — Extra charges apply for paid parking. Pay the driver directly.',
      ]);
    });

    test('toll per km in the fare: tolls are not paid again', () {
      final n = lines(outstationChargeNotes(bk: const {'toll': 450, 'tollPerKm': 1.5}));
      expect(n.first,
          "Tolls are in the fare — ₹450 for tolls (₹1.5/km) is already in your fare. You don't pay tolls separately.");
      expect(n.where((l) => l.startsWith('Tolls are extra')), isEmpty);
      expect(lines(outstationChargeNotes(bk: const {'toll': 300})).first,
          "Tolls are in the fare — ₹300 for tolls is already in your fare. You don't pay tolls separately.");
      expect(lines(outstationChargeNotes(bk: const {'toll': 0, 'tollPerKm': 2})).first, startsWith('Tolls are extra'),
          reason: 'a rate with no toll on this route charges nothing');
    });

    test('station parking in the fare is named; a free area is not', () {
      final lines0 = [{'name': 'Jaipur Junction', 'fee': 30}, {'name': 'Free Lot', 'fee': 0}, {'name': ' ', 'fee': 20}];
      expect(outstationChargeNotes(bk: const {'parking': 30}, parkingLines: lines0).last.subtitle,
          '₹30 parking at Jaipur Junction is in your fare. Other paid parking is extra.');
      expect(outstationChargeNotes(bk: const {'parking': 30}).last.subtitle,
          '₹30 airport / station parking is in your fare. Other paid parking is extra.');
      expect(outstationChargeNotes(bk: const {'parking': 0}, parkingLines: lines0).last.subtitle,
          'Extra charges apply for paid parking. Pay the driver directly.');
    });

    test('the trip terms: only what is set, then the drop city', () {
      expect(lines(outstationTermNotes(dropCity: 'Jaipur')), ["Extra fare may apply if you don't end trip at Jaipur — "]);
      expect(outstationTermNotes().single.title, "Extra fare may apply if you don't end trip at drop city");
      expect([for (final i in outstationTermNotes(perHour: 150, extraKmRate: 13, driverAllowancePerDay: 300, nightHaltPerNight: 250, dropCity: 'Jaipur')) i.title], [
        '₹150/hr will be charged for additional hours',
        '₹13/km will be charged for extra km',
        'Driver allowance per 24 hours - ₹300',
        'Night time allowance (11:00 PM - 06:00 AM) - ₹250/night',
        "Extra fare may apply if you don't end trip at Jaipur",
      ]);
    });

    test('a place is split into its name and the rest', () {
      expect(splitPlace(_drop), ('Hawa Mahal Road', 'Badi Choupad, Jaipur, Rajasthan 302002'));
      expect(splitPlace(' Jaipur '), ('Jaipur', ''));
    });
  });

  group('the pieces', () {
    testWidgets('the route: labels over the places, a stop in between, markers level with the names', (tester) async {
      _size(tester, const Size(400, 800));
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: LabeledRoute(pickup: _pickup, stops: ['Ajmer, Rajasthan'], drop: _drop))));
      for (final t in ['Pick-up', 'DLF Cyber City', 'Sector 24, Gurugram, Haryana 122002', 'Stop 1', 'Ajmer', 'Rajasthan',
          'Drop-off', 'Hawa Mahal Road', 'Badi Choupad, Jaipur, Rajasthan 302002']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(y('Pick-up') < y('DLF Cyber City') && y('DLF Cyber City') < y('Stop 1') && y('Stop 1') < y('Drop-off'), isTrue);
      // Each marker sits on its place's name line.
      final dot = tester.getCenter(find.byType(RouteDot)).dy;
      final square = tester.getCenter(find.byType(RouteSquare)).dy;
      expect((dot - tester.getCenter(find.text('DLF Cyber City')).dy).abs(), lessThan(6));
      expect((square - tester.getCenter(find.text('Hawa Mahal Road')).dy).abs(), lessThan(6));
    });

    testWidgets('things to keep in mind: the heading, then each note with its line under it', (tester) async {
      _size(tester, const Size(400, 900));
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(body: ThingsToKeepInMind(items: outstationChargeNotes(bk: const {})))));
      expect(find.text('Things to keep in mind'), findsOneWidget);
      expect(find.text('Tolls are extra'), findsOneWidget);
      expect(find.text('Your driver adds each toll in the app as it is paid. Pay the driver directly at the end of the trip.'),
          findsOneWidget);
      expect(find.byIcon(Icons.toll), findsOneWidget);
      expect(find.byIcon(Icons.local_parking), findsOneWidget);
    });
  });

  group('the booking sheet', () {
    testWidgets('one way: route, price breakdown, notes; the coupon comes off; the booking is as before', (tester) async {
      _size(tester, const Size(412, 2600));
      final booked = <http.Request>[];
      final previews = <Map<String, dynamic>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await wait(tester, 800);
        await _toVehicle(tester, '₹5400');

        // The trip conditions on the form say the same about tolls and parking.
        final sheet = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
        final conditions = find.text('One Way conditions');
        await tester.scrollUntilVisible(conditions, 150, scrollable: sheet);
        await tester.tap(conditions);
        await wait(tester, 400);
        expect(find.text('Tolls are in the fare'), findsOneWidget);
        expect(find.text('₹30 parking at Jaipur Junction is in your fare. Other paid parking is extra.'), findsOneWidget);
        expect(find.text('Tolls and state taxi extra pay'), findsNothing, reason: 'the old line said tolls are extra even when in the fare');

        await tester.tap(find.text('Book Trip'));
        await wait(tester, 800);

        // When and where.
        expect(find.text('Leave now'), findsOneWidget);
        expect(find.text('Pick-up'), findsOneWidget);
        expect(find.text('DLF Cyber City'), findsOneWidget);
        expect(find.text('Drop-off'), findsOneWidget);
        expect(find.text('Hawa Mahal Road'), findsOneWidget);
        expect(find.byKey(const ValueKey('os-return')), findsNothing, reason: 'one way: no return');
        expect(tester.widget<Text>(find.byKey(const ValueKey('os-distance'))).data, '268 km · 5h 10m');

        // The price: each part of the quote, then the total.
        expect(find.text('Price breakdown'), findsOneWidget);
        expect(find.text('Your charges explained'), findsOneWidget);
        expect(_text(tester, find.widgetWithText(SummaryRow, 'Toll charges')), contains('₹450'));
        expect(_text(tester, find.widgetWithText(SummaryRow, 'Parking charges')), contains('₹30'));
        expect(_text(tester, find.byKey(const ValueKey('price-total'))), 'Total price | ₹5400');
        expect(find.byKey(const ValueKey('price-coupon')), findsNothing);

        // Things to keep in mind, true to the SUV's quote.
        expect(_inSheet(find.text('Tolls are in the fare')), findsOneWidget);
        expect(_inSheet(find.text("₹450 for tolls (₹1.5/km) is already in your fare. You don't pay tolls separately.")), findsOneWidget);
        expect(_inSheet(find.text('Tolls are extra')), findsNothing);
        expect(_inSheet(find.text('State permit and state tax are extra')), findsOneWidget);
        expect(_inSheet(find.text('₹30 parking at Jaipur Junction is in your fare. Other paid parking is extra.')), findsOneWidget);
        expect(_inSheet(find.text('₹13/km will be charged for extra km')), findsOneWidget);
        expect(_inSheet(find.text('Driver allowance per 24 hours - ₹300')), findsOneWidget);
        expect(_inSheet(find.text("Extra fare may apply if you don't end trip at Jaipur")), findsOneWidget);
        // The old boxes are gone (the same rules used to be listed twice).
        for (final old in ['Rules & Restrictions', 'Terms and Conditions', 'Trip Summary', 'Estimated fare',
            'Excludes toll costs, parking, permits and state tax']) {
          expect(find.text(old), findsNothing, reason: old);
        }

        // Uber's black button on light.
        final btn = tester.widget<PrimaryRideButton>(
            find.descendant(of: find.byKey(const ValueKey('os-book')), matching: find.byType(PrimaryRideButton)));
        expect(btn.color, kBlackCta);
        expect(btn.label, 'Confirm Booking');

        // "Your charges explained" opens the inclusions & exclusions.
        await tester.tap(find.byKey(const ValueKey('charges-explained')));
        await wait(tester, 600);
        expect(find.text('Fare Inclusions'), findsOneWidget);
        expect(find.text('Toll charges ₹450 (₹1.5/km)'), findsOneWidget);
        await tester.tap(find.text('Got it'));
        await wait(tester, 600);
        expect(find.text('Fare Inclusions'), findsNothing);
        expect(find.text('Price breakdown'), findsOneWidget, reason: 'back on the booking sheet');

        // A coupon: its line in the breakdown, the total is what is paid.
        await tester.tap(find.descendant(of: find.byType(RidePillChip), matching: find.text('Coupon')));
        await wait(tester, 400);
        await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'flat400');
        await tester.tap(find.text('Apply'));
        await wait(tester, 800);
        // The coupon is checked on the fare /rides/book books: the quote less
        // its toll per km (450) and parking (30). The total adds them back.
        expect(previews.single['fare'], 4920);
        expect(_text(tester, find.byKey(const ValueKey('price-coupon'))), 'Coupon | −₹400');
        expect(_text(tester, find.byKey(const ValueKey('price-total'))), 'Total price | ₹5000');

        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 1500);
        expect(booked, hasLength(1));
        final body = jsonDecode(booked.single.body) as Map<String, dynamic>;
        expect(body['vehicleType'], 'SUV');
        expect(body['fare'], 5400, reason: 'the quoted fare; the server takes the coupon off');
        expect(body['quoteToken'], 'q-SUV');
        expect(body['couponCode'], 'FLAT400');
        expect(body['paymentMode'], 'cash');
        expect(body['tripType'], 'one_way');
        expect(find.byType(ActiveRideScreen), findsOneWidget);
        await _teardown(tester);
      }, () => _server(booked, previews));
      while (tester.takeException() != null) {}
    });

    testWidgets('round trip with a stop, nothing in the fare: tolls and parking are paid to the driver; the return and the stop are listed', (tester) async {
      _size(tester, const Size(412, 2600));
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await wait(tester, 800);
        await _toVehicle(tester, '₹15/km', roundTrip: true, withStop: true);
        await tester.tap(find.text('Book Trip'));
        await wait(tester, 800);
        // The stop between pick-up and drop-off.
        final route = find.byType(LabeledRoute);
        expect(find.descendant(of: route, matching: find.text('Stop 1')), findsOneWidget);
        expect(find.descendant(of: route, matching: find.text('Hawa Mahal Road')), findsNWidgets(2), reason: 'the stop and the drop');
        double y(String t) => tester.getTopLeft(find.descendant(of: route, matching: find.text(t))).dy;
        expect(y('Pick-up') < y('Stop 1') && y('Stop 1') < y('Drop-off'), isTrue);
        expect(tester.widget<Text>(find.descendant(of: find.byKey(const ValueKey('os-return')), matching: find.byType(Text)).first).data,
            'Return · Select date');
        expect(_inSheet(find.text('Tolls are extra')), findsOneWidget);
        expect(_inSheet(find.text('Your driver adds each toll in the app as it is paid. Pay the driver directly at the end of the trip.')),
            findsOneWidget);
        expect(_inSheet(find.text('Tolls are in the fare')), findsNothing);
        expect(_inSheet(find.text('Extra charges apply for paid parking. Pay the driver directly.')), findsOneWidget);
        expect(_inSheet(find.text('Night time allowance (11:00 PM - 06:00 AM) - ₹250/night')), findsOneWidget,
            reason: "the round trip's night allowance");
        expect(_text(tester, find.byKey(const ValueKey('price-total'))), 'Total price | ₹8200');
        await _teardown(tester);
      }, () => _server([], []));
      while (tester.takeException() != null) {}
    });

    for (final dark in [false, true]) {
      testWidgets('Hindi at 320 px (${dark ? 'dark' : 'light'}): the whole sheet, no overflow, no English', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 3000));
        final overflows = <String>[];
        var texts = <String>[];
        Color? btnColor;
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(dark: dark));
          await wait(tester, 800);
          await _toVehicle(tester, '₹5400');
          final previous = FlutterError.onError;
          FlutterError.onError = (d) {
            final t = d.exceptionAsString();
            if (t.contains('overflowed')) return overflows.add(t.split('\n').first);
            previous?.call(d);
          };
          await tester.tap(find.text('Book Trip'.tr));
          await wait(tester, 800);
          FlutterError.onError = previous;
          final sheet = find.ancestor(of: find.byKey(const ValueKey('keep-in-mind')), matching: find.byType(SingleChildScrollView));
          texts = tester
              .widgetList<Text>(find.descendant(of: sheet, matching: find.byType(Text)))
              .map((t) => t.data ?? '')
              .where((s) => s.isNotEmpty)
              .toList();
          btnColor = tester
              .widget<PrimaryRideButton>(
                  find.descendant(of: find.byKey(const ValueKey('os-book')), matching: find.byType(PrimaryRideButton)))
              .color;
          await _teardown(tester);
        }, () => _server([], []));
        while (tester.takeException() != null) {}
        expect(overflows, isEmpty);
        for (final t in ['Leave now', 'Pick-up', 'Drop-off', 'Price breakdown', 'Your charges explained', 'Total price',
            'Things to keep in mind', 'Tolls are in the fare', 'State permit and state tax are extra',
            'If your route needs them, pay the driver directly.', 'Parking charges']) {
          expect(texts.contains(t.tr), isTrue, reason: '"$t" missing in Hindi');
        }
        expect(texts, contains('₹450 टोल (₹1.5/किमी) आपके किराये में पहले से शामिल है। टोल अलग से नहीं देना है।'));
        expect(texts, contains('Jaipur Junction की ₹30 पार्किंग आपके किराये में शामिल है। बाकी पेड पार्किंग अलग से।'));
        for (final s in texts) {
          // Place and vehicle names stay as they are.
          final latin = s.replaceAll(RegExp('DLF Cyber City|Sector 24, Gurugram, Haryana 122002|Hawa Mahal Road|'
              'Badi Choupad, Jaipur, Rajasthan 302002|Jaipur Junction|Jaipur|SUV|GST'), '');
          expect(RegExp('[A-Za-z]{3,}').hasMatch(latin), isFalse, reason: 'English left: "$s"');
        }
        expect(btnColor, dark ? isNull : kBlackCta, reason: 'black on light, the brand orange on dark');
      });
    }
  });
  group('the vehicle sheet (ⓘ)', () {
    test("the fine print's first line says what this fare leaves out", () {
      expect(outstationExclusionsLine(const {}), 'Excludes toll costs, parking, permits and state tax');
      expect(outstationExclusionsLine(const {'toll': 450}), 'Excludes parking, permits and state tax');
      expect(outstationExclusionsLine(const {'parking': 30}), 'Excludes toll costs, other parking, permits and state tax');
      expect(outstationExclusionsLine(const {'toll': 450, 'parking': 30}), 'Excludes other parking, permits and state tax');
      expect(outstationExclusionsLine(const {'toll': 0, 'tollPerKm': 2, 'parking': 0}),
          'Excludes toll costs, parking, permits and state tax', reason: 'a rate with no toll on the route adds nothing');
    });

    testWidgets("one way, Ola's layout: the vehicle, features, our fleet, the estimated fare and its fine print, Done", (tester) async {
      _size(tester, const Size(412, 2600));
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await wait(tester, 800);
        await _toVehicle(tester, '₹5400');
        await _openDetails(tester, 'SUV');

        // The vehicle, what it is, its picture (no admin picture: Gora's SUV).
        final header = find.byKey(const ValueKey('os-sheet-header'));
        expect(_text(tester, header), 'SUV | Spacious | 6 seats • AC • Outstation');
        expect(_assets(tester, find.descendant(of: header, matching: find.byType(VehicleHeroTile))),
            ['assets/images/vehicles/backdrop.webp', 'assets/images/vehicles/suv.webp']);
        expect(_text(tester, find.byKey(const ValueKey('os-perks'))), 'Comfy ride | Pocket-friendly | Verified driver');

        // Our fleet: three SUVs, then the models (no admin models: 6 seats).
        final fleet = find.byKey(const ValueKey('os-fleet'));
        expect(_assets(tester, fleet), ['assets/images/vehicles/fleet_suv.webp']);
        expect(_text(tester, fleet), 'Ertiga, Innova, Marazzo or similar');

        // The estimated fare: the total, the trip, each part of the quote.
        final card = find.byKey(const ValueKey('os-fare-card'));
        expect(tester.widget<Text>(find.byKey(const ValueKey('os-fare-total'))).data, '₹5400');
        expect(tester.widget<Text>(find.byKey(const ValueKey('os-fare-trip'))).data, '268 km · 5h 10m');
        final parts = _text(tester, card);
        expect(parts, startsWith('Estimated fare | ₹5400 | 268 km · 5h 10m | Base fare | ₹4920'));
        expect(parts, contains('Toll charges | ₹450'));
        expect(parts, contains('Parking charges | ₹30'));
        // The fine print, in the card, under the fare: what the fare leaves
        // out (tolls and the station's parking are in it), then the terms.
        expect(_fine(tester), [
          'Excludes other parking, permits and state tax',
          '₹13/km will be charged for extra km',
          'Driver allowance per 24 hours - ₹300',
          "Extra fare may apply if you don't end trip at Jaipur",
        ]);
        expect(find.descendant(of: card, matching: find.byKey(const ValueKey('os-fine-print'))), findsOneWidget);
        // Ola's outstation order: features, fleet, fare, Done.
        double y(Finder f) => tester.getTopLeft(f).dy;
        expect(y(find.byKey(const ValueKey('os-perks'))) < y(fleet), isTrue);
        expect(y(fleet) < y(card), isTrue);
        expect(y(find.byKey(const ValueKey('os-fine-0'))) > y(find.text('Parking charges')), isTrue);
        expect(y(card) < y(find.byKey(const ValueKey('os-sheet-done'))), isTrue);
        for (final old in ['Fare breakup', 'Estimated total']) {
          expect(find.text(old), findsNothing, reason: old);
        }

        // Ola's black Done on light; it closes the sheet.
        expect(tester.widget<PrimaryRideButton>(find.byKey(const ValueKey('os-sheet-done'))).color, kBlackCta);
        await tester.tap(find.byKey(const ValueKey('os-sheet-done')));
        await wait(tester, 600);
        expect(find.byKey(const ValueKey('os-sheet-header')), findsNothing);

        // Inclusions & exclusions are still a tap away.
        await _openDetails(tester, 'SUV');
        await tester.tap(find.byKey(const ValueKey('os-inclusions')));
        await wait(tester, 800);
        expect(find.text('Fare Inclusions'), findsOneWidget);
        await _teardown(tester);
      }, () => _server([], []));
      while (tester.takeException() != null) {}
    });

    testWidgets("round trip, nothing in the fare: Ola's own first line, the night allowance, the admin's models", (tester) async {
      _size(tester, const Size(412, 2600));
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await wait(tester, 800);
        await _toVehicle(tester, '₹15/km', roundTrip: true);
        await _openDetails(tester, 'Sedan');
        expect(_assets(tester, find.byKey(const ValueKey('os-fleet'))), ['assets/images/vehicles/fleet_sedan.webp']);
        expect(_text(tester, find.byKey(const ValueKey('os-fleet'))), 'Dzire, Aura or similar', reason: "the admin's, blanks left out");
        expect(tester.widget<Text>(find.byKey(const ValueKey('os-fare-total'))).data, '₹8200');
        expect(find.byKey(const ValueKey('os-fare-trip')), findsNothing,
            reason: 'a round trip shows its whole distance only when the quote gives it');
        expect(_fine(tester), [
          'Excludes toll costs, parking, permits and state tax',
          'Night time allowance (11:00 PM - 06:00 AM) - ₹250/night',
          "Extra fare may apply if you don't end trip at Jaipur",
        ]);
        await _teardown(tester);
      }, () => _server([], []));
      while (tester.takeException() != null) {}
    });

    for (final dark in [false, true]) {
      testWidgets('Hindi at 320 px (${dark ? 'dark' : 'light'}): the whole sheet, no overflow, no English', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 3000));
        final overflows = <String>[];
        var texts = <String>[];
        Color? doneColor;
        var backdrop = '';
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(dark: dark));
          await wait(tester, 800);
          await _toVehicle(tester, '₹5400');
          final previous = FlutterError.onError;
          FlutterError.onError = (d) {
            final t = d.exceptionAsString();
            if (t.contains('overflowed')) return overflows.add(t.split('\n').first);
            previous?.call(d);
          };
          await _openDetails(tester, 'SUV');
          FlutterError.onError = previous;
          final sheet = find.ancestor(of: find.byKey(const ValueKey('os-sheet-header')), matching: find.byType(ListView));
          texts = tester
              .widgetList<Text>(find.descendant(of: sheet, matching: find.byType(Text)))
              .map((t) => t.data ?? '')
              .where((s) => s.isNotEmpty)
              .toList();
          doneColor = tester.widget<PrimaryRideButton>(find.byKey(const ValueKey('os-sheet-done'))).color;
          backdrop = _assets(tester, find.byType(VehicleHeroTile)).first;
          await _teardown(tester);
        }, () => _server([], []));
        while (tester.takeException() != null) {}
        expect(overflows, isEmpty);
        for (final t in ['Comfy ride', 'Pocket-friendly', 'Verified driver', 'Our fleet', 'Estimated fare', 'Toll charges',
            'Excludes other parking, permits and state tax', 'View inclusions & exclusions', 'Done']) {
          expect(texts.contains(t.tr), isTrue, reason: '"$t" missing in Hindi');
        }
        for (final s in texts) {
          // Vehicle, model and place names stay as they are.
          final latin = s.replaceAll(RegExp('SUV|AC|Ertiga|Innova|Marazzo|Jaipur'), '');
          expect(RegExp('[A-Za-z]{3,}').hasMatch(latin), isFalse, reason: 'English left: "$s"');
        }
        expect(doneColor, dark ? isNull : kBlackCta, reason: 'black on light, the brand orange on dark');
        expect(backdrop, dark ? 'assets/images/vehicles/backdrop_dark.webp' : 'assets/images/vehicles/backdrop.webp');
      });
    }
  });
}
