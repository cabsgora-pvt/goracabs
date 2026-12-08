import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_art.dart';
import 'package:customer_app/widgets/ride_fare_sheet.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// RideFareSheet — a ride's details before booking, laid out like the Ola Bike
// sheet the client sent: the vehicle, three features, the fare card, our fleet
// and Done. Display only: the lines are the estimate's fare split as quoted.
// ─────────────────────────────────────────────────────────────────────────────

Future<List<String>> _pump(WidgetTester tester, RideFareSheet sheet,
    {bool dark = false, Size size = const Size(400, 1400)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
  await tester.pumpWidget(MaterialApp(
    theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
    home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: sheet)),
  ));
  await tester.pump();
  FlutterError.onError = previous;
  return overflows;
}

String _text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(ValueKey(key))).data!;

/// The bundled pictures shown under [within].
List<String> _assets(WidgetTester tester, Finder within) => tester
    .widgetList<Image>(find.descendant(of: within, matching: find.byType(Image)))
    .map((i) => i.image)
    .whereType<AssetImage>()
    .map((a) => a.assetName)
    .toList();

String? _fleetPicture(WidgetTester tester) {
  final f = find.descendant(of: find.byKey(const ValueKey('ride-fleet')), matching: find.byKey(const ValueKey('fleet-picture')));
  return f.evaluate().isEmpty ? null : (tester.widget<Image>(f).image as AssetImage).assetName;
}

RideFareSheet _bike({num? fare = 95, num toll = 0, num parking = 0, dynamic lines, List<dynamic>? models,
        double km = 6.4, int min = 17, bool stops = false, VoidCallback? onDone}) =>
    RideFareSheet(
      name: 'Bike',
      tagline: 'Quick Rides',
      fare: fare,
      toll: toll,
      parking: parking,
      parkingLines: lines,
      models: models,
      distanceKm: km,
      tripMin: min,
      withStops: stops,
      fallbackIcon: Icons.two_wheeler,
      onDone: onDone ?? () {},
    );

void main() {
  tearDown(() => L10n.debugSet('en'));

  testWidgets('the fare split: trip + toll + parking make the total, the paid area named', (tester) async {
    await _pump(tester, _bike(fare: 95, toll: 5, parking: 20,
        lines: [{'name': 'Rajkot Junction', 'side': 'pickup', 'fee': 20}, {'name': 'Free Gate', 'fee': 0}]));
    expect(_text(tester, 'ride-fare-total'), '₹95');
    expect(_text(tester, 'ride-fare-trip'), '₹70');
    expect(_text(tester, 'ride-fare-toll'), '₹5');
    expect(_text(tester, 'ride-fare-parking'), '₹20');
    expect(find.text('Parking charges (Rajkot Junction)'), findsOneWidget, reason: 'a free area is not named');
    expect(find.text('Your trip (6.4 km · 17 min)'), findsOneWidget);
    expect(find.textContaining('convenience'), findsNothing, reason: 'there is no such fee');
    expect(find.textContaining('tax'), findsNothing, reason: 'no "includes taxes" claim');
  });

  testWidgets('parking with no name: the plain label; no toll: no toll line', (tester) async {
    await _pump(tester, _bike(fare: 80, parking: 30));
    expect(find.text('Parking charges'), findsOneWidget);
    expect(_text(tester, 'ride-fare-trip'), '₹50');
    expect(find.byKey(const ValueKey('ride-fare-toll')), findsNothing);
  });

  testWidgets('no fare yet: a dash, no split', (tester) async {
    await _pump(tester, _bike(fare: null, toll: 5, parking: 20));
    expect(_text(tester, 'ride-fare-total'), '—');
    for (final k in ['ride-fare-trip', 'ride-fare-toll', 'ride-fare-parking']) {
      expect(find.byKey(ValueKey(k)), findsNothing, reason: k);
    }
  });

  testWidgets('no route yet: "Your trip" alone', (tester) async {
    await _pump(tester, _bike(km: 0, min: 0));
    expect(find.text('Your trip'), findsOneWidget);
  });

  testWidgets('the header, the features, the fleet with the admin models, the fine print', (tester) async {
    await _pump(tester, _bike(models: ['Activa', ' ', 'Splendor']));
    final header = find.byKey(const ValueKey('ride-sheet-header'));
    expect(find.descendant(of: header, matching: find.text('Bike')), findsOneWidget);
    expect(find.descendant(of: header, matching: find.text('Quick Rides')), findsOneWidget);
    expect(find.descendant(of: header, matching: find.byType(VehicleHeroTile)), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('ride-fleet')), matching: find.text('Activa, Splendor or similar')),
        findsOneWidget, reason: 'blanks left out');
    expect(_fleetPicture(tester), 'assets/images/vehicles/fleet_bike.webp');
    // Ola's order: the picture, then the models under it.
    expect(tester.getTopLeft(find.byKey(const ValueKey('fleet-picture'))).dy,
        lessThan(tester.getTopLeft(find.text('Activa, Splendor or similar')).dy));
    expect(_text(tester, 'fare-note'), FareNote.sentences().join(' '));
    expect(find.descendant(of: find.byKey(const ValueKey('fare-card')), matching: find.byKey(const ValueKey('fare-note'))),
        findsOneWidget);
  });

  testWidgets('no admin models: the fleet picture alone, no "or similar" line', (tester) async {
    await _pump(tester, _bike());
    expect(find.textContaining('or similar'), findsNothing);
    expect(find.descendant(of: find.byKey(const ValueKey('ride-fleet')), matching: find.byType(Text)), findsNothing);
    expect(_fleetPicture(tester), 'assets/images/vehicles/fleet_bike.webp');
  });

  testWidgets("the pictures follow the type's name: Prime Sedan, Prime SUV; a kind with no art shows its own", (tester) async {
    await _pump(tester, RideFareSheet(name: 'Prime Sedan', fare: 200, asset: vehicleArtAsset('Prime Sedan'), onDone: () {}));
    expect(_fleetPicture(tester), 'assets/images/vehicles/fleet_sedan.webp');
    expect(_assets(tester, find.byType(VehicleHeroTile)),
        ['assets/images/vehicles/backdrop.webp', 'assets/images/vehicles/sedan.webp']);
    await _pump(tester, RideFareSheet(name: 'Prime SUV', fare: 300, asset: vehicleArtAsset('Prime SUV'), onDone: () {}));
    expect(_fleetPicture(tester), 'assets/images/vehicles/fleet_suv.webp');
    expect(_assets(tester, find.byType(VehicleHeroTile)).last, 'assets/images/vehicles/suv.webp');
    await _pump(tester, RideFareSheet(name: 'Shuttle', fare: 300, onDone: () {}));
    expect(_fleetPicture(tester), isNull);
    expect(find.descendant(of: find.byKey(const ValueKey('ride-fleet')), matching: find.byType(VehicleThumb)), findsOneWidget,
        reason: 'no fleet art for it: its own picture');
  });

  testWidgets('Hindi: the translated name still finds the pictures', (tester) async {
    L10n.debugSet('hi');
    await _pump(tester, _bike());
    expect(_fleetPicture(tester), 'assets/images/vehicles/fleet_bike.webp');
  });

  testWidgets('a trip with stops: the waiting charge is in the fine print', (tester) async {
    await _pump(tester, _bike(stops: true));
    expect(_text(tester, 'fare-note'), contains('Waiting at a stop beyond 5 free minutes is charged extra.'));
  });

  testWidgets('Done calls back; black on light, the brand orange on dark', (tester) async {
    var done = 0;
    await _pump(tester, _bike(onDone: () => done++));
    expect(tester.widget<PrimaryRideButton>(find.byKey(const ValueKey('ride-sheet-done'))).color, kBlackCta);
    await tester.tap(find.byKey(const ValueKey('ride-sheet-done')));
    expect(done, 1);
    await _pump(tester, _bike(), dark: true);
    await tester.pump(const Duration(milliseconds: 400)); // the theme animates over to dark
    expect(tester.widget<PrimaryRideButton>(find.byKey(const ValueKey('ride-sheet-done'))).color, isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('Hindi at 320 px (${dark ? 'dark' : 'light'}): every line, no overflow, no English', (tester) async {
      L10n.debugSet('hi');
      final overflows = await _pump(
          tester,
          _bike(fare: 95, toll: 5, parking: 20, lines: [{'name': 'Rajkot Junction', 'fee': 20}],
              models: ['Activa', 'Splendor'], stops: true),
          dark: dark,
          size: const Size(320, 1600));
      expect(overflows, isEmpty);
      final texts = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').where((s) => s.isNotEmpty).toList();
      for (final t in [hiStrings['Bike']!, hiStrings['Quick Rides']!, hiStrings['Doorstep\npickup']!,
          hiStrings['OTP\nride start']!, hiStrings['Total fare']!, hiStrings['Toll charges']!, hiStrings['Our fleet']!,
          hiStrings['Done']!, FareNote.sentences(withStops: true).map((s) => hiStrings[s]!).join(' ')]) {
        expect(texts.contains(t), isTrue, reason: '"$t" missing');
      }
      for (final s in texts) {
        final latin = s.replaceAll('OTP', '').replaceAll(RegExp('Activa|Splendor|Rajkot Junction'), '');
        expect(RegExp('[A-Za-z]{3,}').hasMatch(latin), isFalse, reason: 'English left: "$s"');
      }
      if (dark) {
        // No light surfaces or dark text on the dark sheet.
        final card = tester.widget<Container>(find.byKey(const ValueKey('fare-card')));
        expect((card.decoration as BoxDecoration).color, isNot(Colors.white));
        final ctx = tester.element(find.byKey(const ValueKey('ride-fare-total')));
        expect(tester.widget<Text>(find.byKey(const ValueKey('ride-fare-total'))).style!.color, RideUi.ink(ctx));
        expect(RideUi.ink(ctx), Colors.white);
        expect(_assets(tester, find.byType(VehicleHeroTile)).first, 'assets/images/vehicles/backdrop_dark.webp',
            reason: 'the night backdrop on the dark sheet');
      } else {
        expect(_assets(tester, find.byType(VehicleHeroTile)).first, 'assets/images/vehicles/backdrop.webp');
      }
    });
  }
}
