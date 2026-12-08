import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_art.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Gora's own vehicle pictures (assets/images/vehicles/): which one a vehicle
// type gets by its name, that every one is in the app, and the order a
// picture is chosen in — the admin's upload, else ours, else an icon.
// ─────────────────────────────────────────────────────────────────────────────

List<String> _assets(WidgetTester tester) => tester
    .widgetList<Image>(find.byType(Image))
    .map((i) => i.image)
    .whereType<AssetImage>()
    .map((a) => a.assetName)
    .toList();

Future<void> _pump(WidgetTester tester, Widget child, {bool dark = false}) async {
  await tester.pumpWidget(MaterialApp(
    theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
    home: Scaffold(body: Center(child: child)),
  ));
  await tester.pump();
}

void main() {
  group('a type gets the picture of its kind', () {
    test("the live types (the admin's names)", () {
      expect({
        for (final n in ['Bike', 'Auto', 'Cab Ride', 'Prime Sedan', 'Prime SUV', 'Mini Truck']) n: vehicleArtFor(n),
      }, {
        'Bike': VehicleArt.bike,
        'Auto': VehicleArt.auto,
        'Cab Ride': VehicleArt.cab,
        'Prime Sedan': VehicleArt.sedan,
        'Prime SUV': VehicleArt.suv,
        'Mini Truck': VehicleArt.truck,
      });
    });

    test('other names the admin may use', () {
      final cases = <String?, VehicleArt?>{
        'Bike Taxi': VehicleArt.bike,
        'Moto': null, // too short to be sure
        'Motorcycle': VehicleArt.bike,
        'Scooty': VehicleArt.scooter,
        'EV Scooter': VehicleArt.scooter,
        'E-Rickshaw': VehicleArt.auto,
        'Auto Rickshaw': VehicleArt.auto,
        'Cab Economy': VehicleArt.cab,
        'Mini': VehicleArt.cab,
        'Car': VehicleArt.cab,
        'Taxi': VehicleArt.cab,
        'Hatchback': VehicleArt.cab,
        'Sedan': VehicleArt.sedan,
        'Premium': VehicleArt.sedan,
        'Luxury': VehicleArt.sedan,
        'SUV': VehicleArt.suv,
        'Cab XL': VehicleArt.suv,
        'Innova Crysta': VehicleArt.suv,
        '7 Seater': VehicleArt.suv,
        'Tempo': VehicleArt.truck,
        'Pickup': VehicleArt.truck,
        'Tata Ace': VehicleArt.truck,
        'Shuttle': null,
        'Cargo': null, // "car" inside a word is not a car
        'Minibus': null, // nor "mini"
        '': null,
        null: null,
      };
      cases.forEach((name, art) => expect(vehicleArtFor(name), art, reason: '"$name"'));
    });

    test('a truck before "mini", an SUV before "prime", a scooter before a bike', () {
      expect(vehicleArtFor('Mini Truck'), VehicleArt.truck);
      expect(vehicleArtFor('Prime SUV'), VehicleArt.suv);
      expect(vehicleArtFor('Scooter Bike'), VehicleArt.scooter);
    });

    test('the paths: a side view each, the fleet of three (scooters with the bikes)', () {
      expect(vehicleArtAsset('Prime Sedan'), 'assets/images/vehicles/sedan.webp');
      expect(vehicleFleetAsset('Prime Sedan'), 'assets/images/vehicles/fleet_sedan.webp');
      expect(vehicleArtAsset('Scooty'), 'assets/images/vehicles/scooter.webp');
      expect(vehicleFleetAsset('Scooty'), 'assets/images/vehicles/fleet_bike.webp');
      expect(vehicleArtAsset('Shuttle'), isNull);
      expect(vehicleFleetAsset('Shuttle'), isNull);
      expect(vehicleBackdropAsset(), 'assets/images/vehicles/backdrop.webp');
      expect(vehicleBackdropAsset(dark: true), 'assets/images/vehicles/backdrop_dark.webp');
    });

    test('every picture is in the app, and the folder is bundled', () {
      final paths = <String>{
        for (final a in VehicleArt.values) ...[vehicleArtAsset(a.name)!, vehicleFleetAsset(a.name)!],
        vehicleBackdropAsset(),
        vehicleBackdropAsset(dark: true),
      };
      for (final p in paths) {
        expect(File(p).existsSync(), isTrue, reason: '$p missing');
        expect(File(p).lengthSync(), greaterThan(1000), reason: '$p empty');
      }
      expect(File('pubspec.yaml').readAsStringSync(), contains('    - assets/images/vehicles/\n'));
    });
  });

  group('which picture shows', () {
    testWidgets("no admin picture: Gora's", (tester) async {
      await _pump(tester, const VehicleThumb(asset: 'assets/images/vehicles/cab.webp'));
      expect(_assets(tester), ['assets/images/vehicles/cab.webp']);
      expect(find.byType(Icon), findsNothing);
    });

    testWidgets("the admin's picture first; when it does not load, Gora's", (tester) async {
      await _pump(tester, const VehicleThumb(networkUrl: 'https://cdn.example.com/cab.png', asset: 'assets/images/vehicles/cab.webp'));
      expect(find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage), findsOneWidget,
          reason: "the admin's picture is asked for first");
      // The test client answers every request with an error.
      for (var i = 0; i < 5 && _assets(tester).isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(_assets(tester), ['assets/images/vehicles/cab.webp']);
    });

    testWidgets('neither: the icon', (tester) async {
      await _pump(tester, const VehicleThumb(fallbackIcon: Icons.two_wheeler));
      expect(find.byIcon(Icons.two_wheeler), findsOneWidget);
      await _pump(tester, const VehicleThumb(asset: 'assets/images/vehicles/nothing.webp', fallbackIcon: Icons.two_wheeler));
      for (var i = 0; i < 5 && find.byIcon(Icons.two_wheeler).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(find.byIcon(Icons.two_wheeler), findsOneWidget, reason: 'a picture that is not there');
    });
  });

  group('the pieces', () {
    testWidgets('the sheet tile: the buildings behind, the vehicle at the bottom; the night backdrop on dark', (tester) async {
      await _pump(tester, const VehicleHeroTile(asset: 'assets/images/vehicles/auto.webp', size: 84));
      expect(_assets(tester), ['assets/images/vehicles/backdrop.webp', 'assets/images/vehicles/auto.webp']);
      final tile = tester.getRect(find.byType(VehicleHeroTile));
      expect(tile.size, const Size(84, 84));
      final car = tester.getRect(find.byWidgetPredicate((w) => w is Image && w.image is AssetImage &&
          (w.image as AssetImage).assetName.endsWith('auto.webp')));
      expect(car.bottom, closeTo(tile.bottom - 84 * 0.07, 0.5), reason: 'standing on the road');
      expect(car.width, closeTo(84 * 0.9, 0.5));
      await _pump(tester, const VehicleHeroTile(asset: 'assets/images/vehicles/auto.webp'), dark: true);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_assets(tester).first, 'assets/images/vehicles/backdrop_dark.webp');
    });

    testWidgets("our fleet: the heading, the picture of three, the models under it (Ola's layout)", (tester) async {
      await _pump(tester, const SizedBox(width: 360, child: FleetCard(tileKey: ValueKey('f'), name: 'Auto', models: ['Bajaj RE', 'TVS King'])));
      expect(find.text('Our fleet'), findsOneWidget);
      expect(_assets(tester), ['assets/images/vehicles/fleet_auto.webp']);
      final pic = tester.getRect(find.byKey(const ValueKey('fleet-picture')));
      expect(pic.width, closeTo(FleetCard.pictureWidth, 0.01));
      expect(pic.height, FleetCard.pictureHeight);
      expect(pic.left, tester.getRect(find.text('Our fleet')).left, reason: 'left-aligned under the heading');
      expect(tester.getTopLeft(find.text('Bajaj RE, TVS King or similar')).dy, greaterThan(pic.bottom));
      expect(find.text('Auto'), findsNothing, reason: 'the heading says what it is; no name line');
    });

    testWidgets('our fleet for a kind with no art: its own picture', (tester) async {
      await _pump(tester, const SizedBox(width: 360, child: FleetCard(name: 'Shuttle', asset: 'assets/images/vehicles/cab.webp')));
      expect(find.byKey(const ValueKey('fleet-picture')), findsNothing);
      expect(find.byType(VehicleThumb), findsOneWidget);
      expect(_assets(tester), ['assets/images/vehicles/cab.webp']);
    });
  });
}
