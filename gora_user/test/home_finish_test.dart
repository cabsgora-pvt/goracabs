import 'dart:convert';
import 'dart:io';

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
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/split_requests_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/home_services.dart';
import 'package:customer_app/utils/map_styles.dart';
import 'package:customer_app/utils/recent_places.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/home_ending.dart';
import 'package:customer_app/widgets/popular_places.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Rider home, client list (Dec 2026):
//  3  popular places: two rows, "View more" for the rest; a tap books a ride to
//     the place's own pin with its NAME as the drop.
//  6/8 service tiles: one soft blue (or the admin's bgColor), image centred.
//  9  the end of home: designed ad cards (even text-only), a bold two-tone
//     #GoGora with a skyline, and the sheet scrolls all the way to it.
//  10 recents: one row per place, removable (kept hidden on the phone), and
//     not the place the rider is standing at.
//  12 no Split Requests on the profile.
//  13 dark mode keeps the light ("white") map.
// ─────────────────────────────────────────────────────────────────────────────

const _gps = LatLng(26.2389, 73.0243);
const _gpsAddr = 'Ratanada, Jodhpur';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

Map<String, dynamic> _place(int i, {String? name, String address = 'Jodhpur, Rajasthan'}) => {
      'id': 'p$i', 'name': name ?? 'Place $i', 'category': 'Tourist place', 'type': 'tourist_attraction',
      'address': address, 'lat': 26.29 + i * 0.001, 'lng': 73.01 + i * 0.001, 'rating': 4.6, 'ratings': 900,
      'distanceKm': 3.2, 'photoUrl': null,
    };

Map<String, dynamic> _ride(String drop, double lat, double lng) => {
      '_id': '$drop$lat', 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Bike',
      'pickupAddress': 'Somewhere, Jodhpur', 'pickupLat': 26.2, 'pickupLng': 73.0,
      'dropAddress': drop, 'dropLat': lat, 'dropLng': lng,
    };

class FakeHomeServer {
  Map<String, dynamic> config = {};
  List<Map<String, dynamic>> pageBanners = [];
  List<Map<String, dynamic>> rides = [];
  List<Map<String, dynamic>> popular = [];
  final requests = <http.Request>[];

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/app-config')) return _json({'config': config});
        if (p.endsWith('/banners/active')) return _json({'banners': pageBanners});
        if (p.endsWith('/rides/user')) return _json({'rides': rides});
        if (p.endsWith('/rides/active')) return _json({'ride': null});
        if (p.endsWith('/places/popular')) return _json({'places': popular});
        if (p.endsWith('/places/reverse')) return _json({'address': _gpsAddr});
        if (p.endsWith('/fare/estimate')) {
          return _json({
            'available': true, 'distance': 4.1, 'duration': 12,
            'vehicles': [{'name': 'Bike', 'fare': 60, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q1'}],
          });
        }
        if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
        return _json({});
      });

  List<Map<String, dynamic>> bodies(String suffix) => requests
      .where((r) => r.url.path.endsWith(suffix) && r.body.isNotEmpty)
      .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
      .toList();
}

late FakeHomeServer server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

void _gpsOn() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled':
        return true;
      case 'checkPermission':
      case 'requestPermission':
        return 3;
      case 'getCurrentPosition':
      case 'getLastKnownPosition':
        return <String, dynamic>{
          'latitude': _gps.latitude, 'longitude': _gps.longitude, 'accuracy': 5.0, 'altitude': 0.0,
          'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

Future<void> advance(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens [home] at [size] (light theme unless [theme]); fails on any layout
/// overflow, naming it.
Future<void> open(WidgetTester tester,
    {Widget home = const HomeScreen(), Size size = const Size(400, 860), ThemeData? theme}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.exceptionAsString();
    if (text.contains('overflowed')) _overflows.add('${text.split('\n').first} at ${size.width.toInt()} px');
    previous?.call(details);
  };
  addTearDown(() => FlutterError.onError = previous);
  await act(() async {
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: home),
    ));
    await advance(tester, 1200);
  });
}

final _overflows = <String>[];

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
  while (tester.takeException() != null) {}
  expect(_overflows, isEmpty, reason: 'layout overflow');
}

Future<void> tap(WidgetTester tester, Finder f, {int ms = 800}) => act(() async {
      await tester.ensureVisible(f);
      await tester.pump();
      await tester.tap(f);
      await advance(tester, ms);
    });

String _hi(String en) {
  final v = hiStrings[en];
  expect(v, isNotNull, reason: 'no Hindi for "$en"');
  return v!;
}

void main() {
  setUp(() {
    server = FakeHomeServer();
    _overflows.clear();
    SharedPreferences.setMockInitialValues({'token': 't', 'user_token': 't'});
    _gpsOn();
  });

  // ── 3 · popular places ────────────────────────────────────────────────────
  group('3 · popular places', () {
    testWidgets('home shows two rows (six places) and "View more" for the rest', (tester) async {
      server.popular = [for (var i = 0; i < 9; i++) _place(i)];
      await open(tester, size: const Size(400, 2600));
      for (var i = 0; i < 6; i++) {
        expect(find.byKey(ValueKey('popular-p$i')), findsOneWidget, reason: 'p$i');
      }
      for (var i = 6; i < 9; i++) {
        expect(find.byKey(ValueKey('popular-p$i')), findsNothing, reason: 'p$i is behind View more');
      }
      Rect r(int i) => tester.getRect(find.byKey(ValueKey('popular-p$i')));
      expect(r(2).top, r(0).top, reason: 'three to a row');
      expect(r(3).top, greaterThan(r(0).bottom - 1), reason: 'row two');
      expect(r(5).top, r(3).top);
      expect(find.byKey(const ValueKey('popular-view-more')), findsOneWidget);
      expect(find.text('View more'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('six places or fewer: all of them, no "View more"', (tester) async {
      server.popular = [for (var i = 0; i < 6; i++) _place(i)];
      await open(tester, size: const Size(400, 2600));
      expect(find.byKey(const ValueKey('popular-p5')), findsOneWidget);
      expect(find.byKey(const ValueKey('popular-view-more')), findsNothing);
      await teardown(tester);
    });

    testWidgets('a tap books a ride: exact pin, the NAME as the drop, pickup from GPS', (tester) async {
      server.popular = [
        _place(0, name: 'Mehrangarh Fort', address: 'P.O. Box 165, The Fort, Jodhpur'),
        {..._place(1, name: 'Jodhpur Railway Station', address: 'Station Rd, Jodhpur'), 'lat': 26.2840123, 'lng': 73.0225456},
      ];
      await open(tester, size: const Size(400, 2600));
      // Name on the card, the address under it.
      expect(find.text('Jodhpur Railway Station'), findsOneWidget);
      expect(find.text('Station Rd, Jodhpur'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('popular-p1')), ms: 1500);

      final screen = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect(screen.toLocation, 'Jodhpur Railway Station', reason: 'the name, not "name, address" or a street');
      expect(screen.initialDropLat, 26.2840123);
      expect(screen.initialDropLng, 73.0225456);
      expect(screen.initialPickupLat, isNull, reason: 'pin not moved: booking reads GPS, as before');
      // Straight to the vehicles, the drop named, priced to the exact pin.
      expect(find.text('Choose a ride'), findsOneWidget);
      expect(find.textContaining('Jodhpur Railway Station'), findsWidgets);
      final quotes = server.bodies('/fare/estimate');
      expect(quotes, isNotEmpty);
      expect(quotes.last['dropLat'], 26.2840123);
      expect(quotes.last['dropLng'], 73.0225456);
      expect(quotes.last['pickupLat'], _gps.latitude);
      await teardown(tester);
    });

    testWidgets('"View more" lists every place; a tap there books it and back lands on home', (tester) async {
      server.popular = [for (var i = 0; i < 9; i++) _place(i)];
      await open(tester, size: const Size(400, 2600));
      await tap(tester, find.byKey(const ValueKey('popular-view-more')));
      expect(find.byType(PopularPlacesPage), findsOneWidget);
      for (var i = 0; i < 9; i++) {
        expect(find.byKey(ValueKey('popular-all-p$i')), findsOneWidget, reason: 'p$i on the full list');
      }
      // The same cards: photo/icon box on top, name under it.
      expect(find.descendant(of: find.byKey(const ValueKey('popular-all-p8')), matching: find.text('Place 8')),
          findsOneWidget);

      await tap(tester, find.byKey(const ValueKey('popular-all-p8')), ms: 1500);
      expect(find.byType(PopularPlacesPage), findsNothing, reason: 'the list closes');
      final screen = tester.widget<TaxiBookingScreen>(find.byType(TaxiBookingScreen));
      expect(screen.toLocation, 'Place 8');
      expect(screen.initialDropLat, 26.298);
      expect(screen.initialDropLng, 73.018);

      await act(() async {
        Navigator.of(tester.element(find.byType(TaxiBookingScreen))).pop();
        await advance(tester, 800);
      });
      expect(find.byType(PopularPlacesPage), findsNothing);
      expect(find.text('Where to?'), findsOneWidget, reason: 'back on home');
      await teardown(tester);
    });

    test('a place: coordinates as numbers or text; no place without a real pin; drop label is the name', () {
      final p = PopularPlace.fromJson({..._place(0, name: 'Umaid Bhawan'), 'lat': '26.2809', 'lng': ' 73.0473 '})!;
      expect((p.lat, p.lng), (26.2809, 73.0473));
      expect(p.dropLabel, 'Umaid Bhawan');
      expect(PopularPlace.fromJson({..._place(0), 'lat': 0, 'lng': 0}), isNull);
      expect(PopularPlace.fromJson({..._place(0), 'lat': 'x'}), isNull);
      expect(PopularPlace.fromJson({..._place(0), 'lat': 95}), isNull);
      // An address that only repeats the name is not shown twice.
      expect(PopularPlace.fromJson({..._place(0, name: 'Jodhpur', address: 'jodhpur')})!.subtitle, '');
    });
  });

  // ── 6 / 8 · service tiles ─────────────────────────────────────────────────
  group('6/8 · service tiles', () {
    Color tileColor(WidgetTester tester, String key) {
      final c = tester.widget<Container>(find.byKey(ValueKey('service-tile-$key')));
      return (c.decoration as BoxDecoration).color!;
    }

    test('bgColor: "#RRGGBB" (with or without #) is used; anything else is ignored', () {
      expect(serviceTileColor('#FFE8D6'), const Color(0xFFFFE8D6));
      expect(serviceTileColor('ffe8d6'), const Color(0xFFFFE8D6));
      for (final bad in [null, '', 'blue', '#FFF', '#GGGGGG', 12, '#FFE8D6AA']) {
        expect(serviceTileColor(bad), isNull, reason: '$bad');
      }
      final tiles = homeServicesFrom([
        {'key': 'cab', 'bgColor': '#FFF4CC'},
        {'key': 'bike', 'bgColor': 'nope'},
      ]);
      expect(tiles[0]['bgColor'], const Color(0xFFFFF4CC));
      expect(tiles[1].containsKey('bgColor'), isFalse);
    });

    test('every built-in tile has its own bundled artwork, Inquiry too (no stock icon)', () {
      for (final s in kHomeServices) {
        final tile = s['tile'] as String?;
        expect(tile, isNotNull, reason: '${s['key']} has no bundled tile art');
        expect(tile, startsWith('assets/images/services/'), reason: '${s['key']}');
        expect(File(tile!).existsSync(), isTrue, reason: '$tile is missing');
        expect(s.containsKey('tileIcon'), isFalse, reason: '${s['key']} still uses a stock icon');
      }
    });

    testWidgets('light theme: every tile the same soft blue; the admin bgColor wins for its tile', (tester) async {
      server.config = {'services': [{'key': 'cab', 'bgColor': '#FFF4CC'}]};
      await open(tester);
      for (final k in ['bike', 'auto', 'rental', 'outstation', 'parcel', 'hire_driver', 'inquiry']) {
        expect(tileColor(tester, k), AppTheme.blueSoft, reason: k);
      }
      expect(tileColor(tester, 'cab'), const Color(0xFFFFF4CC));
      await teardown(tester);
    });

    testWidgets('the image is centred with the same padding on every side, never cropped', (tester) async {
      await open(tester);
      for (final k in ['bike', 'cab', 'parcel']) {
        final tile = find.byKey(ValueKey('service-tile-$k'));
        final c = tester.widget<Container>(tile);
        final pad = c.padding as EdgeInsets;
        expect(pad.left, pad.top, reason: k);
        expect(pad.left, pad.right);
        expect(pad.top, pad.bottom);
        expect(pad.left, greaterThan(6));
        final img = tester.widget<Image>(find.descendant(of: tile, matching: find.byType(Image)));
        expect(img.fit, BoxFit.contain, reason: k);
        final box = tester.getRect(tile), art = tester.getRect(find.descendant(of: tile, matching: find.byType(Image)));
        expect(art.center.dx, closeTo(box.center.dx, 0.5), reason: '$k centred across');
        expect(art.center.dy, closeTo(box.center.dy, 0.5), reason: '$k centred down');
      }
      await teardown(tester);
    });

    testWidgets('dark theme: a dark tile, even with an admin bgColor', (tester) async {
      server.config = {'services': [{'key': 'cab', 'bgColor': '#FFF4CC'}]};
      await open(tester, theme: AppTheme.darkTheme);
      for (final k in ['bike', 'cab']) {
        final c = tileColor(tester, k);
        // The dark theme's own tile: a faint white over the navy sheet.
        expect(c, RideUi.tile(tester.element(find.byKey(ValueKey('service-tile-$k')))), reason: k);
        expect(c.a, lessThan(0.2), reason: k);
        expect(c, isNot(AppTheme.blueSoft));
        expect(c, isNot(const Color(0xFFFFF4CC)));
      }
      await teardown(tester);
    });
  });

  // ── 9 · the end of home ───────────────────────────────────────────────────
  group('9 · ads + footer', () {
    testWidgets('a text-only ad ("hello", no image) is a designed card: gradient, title, badge, rounded', (tester) async {
      server.pageBanners = [{'id': 'b1', 'title': 'hello'}];
      await open(tester, size: const Size(400, 2600));
      final card = find.byKey(const ValueKey('home-ad-0'));
      expect(card, findsOneWidget);
      final styled = find.descendant(of: card, matching: find.byKey(const ValueKey('home-ad-styled')));
      expect(styled, findsOneWidget);
      final deco = tester.widget<DecoratedBox>(styled).decoration as BoxDecoration;
      expect(deco.gradient, isA<LinearGradient>());
      expect((deco.gradient! as LinearGradient).colors.length, greaterThanOrEqualTo(2));
      expect(find.descendant(of: card, matching: find.text('hello')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.byIcon(Icons.campaign_rounded)), findsOneWidget,
          reason: 'the illustration badge');
      final clip = tester.widget<ClipRRect>(find.descendant(of: card, matching: find.byType(ClipRRect)).first);
      expect(clip.borderRadius, isNot(BorderRadius.zero));
      // One ad fills the width (no half-empty carousel).
      final ads = tester.getRect(find.byKey(const ValueKey('home-ads')));
      expect(tester.getRect(card).width, closeTo(ads.width, 1));
      expect(find.descendant(of: find.byKey(const ValueKey('home-ads')), matching: find.byType(PageView)), findsNothing);
      await teardown(tester);
    });

    testWidgets('several ads: a carousel with page dots; a subtitle shows; the colour tints the card', (tester) async {
      server.config = {'banners': [
        {'title': '20% off your first ride', 'subtitle': 'Use code GORA20', 'color': '#0E7C66', 'isActive': true},
      ]};
      server.pageBanners = [{'id': 'b1', 'title': 'hello'}];
      await open(tester, size: const Size(400, 2600));
      final ads = find.byKey(const ValueKey('home-ads'));
      expect(find.descendant(of: ads, matching: find.byType(PageView)), findsOneWidget);
      expect(find.descendant(of: ads, matching: find.byType(AdPageDots)), findsOneWidget);
      expect(find.text('Use code GORA20'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('home-ad-0')), matching: find.byIcon(Icons.local_offer_rounded)),
          findsOneWidget);
      final g = adGradient('#0E7C66', 0);
      final hue = HSLColor.fromColor(g.colors[1]).hue;
      expect(hue, closeTo(HSLColor.fromColor(const Color(0xFF0E7C66)).hue, 2), reason: "the admin's colour");
      await teardown(tester);
    });

    testWidgets('footer: a bold #GoGora in the logo blue and orange, the line, the skyline — last', (tester) async {
      await open(tester, size: const Size(400, 2600));
      final tag = tester.widget<Text>(find.byKey(const ValueKey('home-footer-tag')));
      expect(tag.textSpan!.toPlainText(), '#GoGora');
      expect(find.text('#GoGora'), findsOneWidget);
      final spans = (tag.textSpan! as TextSpan).children!.cast<TextSpan>();
      final colors = {for (final s in spans) s.style!.color};
      expect(colors, containsAll([AppTheme.primaryBlue, AppTheme.brandOrange]));
      expect(colors.every((c) => c!.a == 1.0), isTrue, reason: 'not faded');
      expect(tag.style!.fontWeight, FontWeight.w900);
      expect(find.text('Made for India'), findsOneWidget);
      expect(find.text('Crafted in Rajasthan'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-footer-skyline')), findsOneWidget);
      expect(tester.widget<CustomPaint>(find.byKey(const ValueKey('home-footer-skyline'))).painter,
          isA<RajasthanSkylinePainter>());
      final list = tester.widget<ListView>(
          find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(ListView)).first);
      expect((list.childrenDelegate as SliverChildListDelegate).children.last.key, const ValueKey('home-footer'));
      await teardown(tester);
    });

    testWidgets('dark theme: the tag stays two-tone and bright (lifted blue)', (tester) async {
      await open(tester, size: const Size(400, 2600), theme: AppTheme.darkTheme);
      final tag = tester.widget<Text>(find.byKey(const ValueKey('home-footer-tag')));
      final colors = {for (final s in (tag.textSpan! as TextSpan).children!.cast<TextSpan>()) s.style!.color};
      expect(colors, containsAll([AppTheme.darkPrimary, AppTheme.brandOrange]));
      await teardown(tester);
    });

    testWidgets('on a phone the sheet scrolls all the way to the footer, clear of the bottom bar', (tester) async {
      server.pageBanners = [{'id': 'b1', 'title': 'hello'}];
      server.popular = [for (var i = 0; i < 9; i++) _place(i)];
      await open(tester, size: const Size(360, 740));
      final sheetList = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
      await act(() async {
        for (var i = 0; i < 12; i++) {
          await tester.drag(sheetList, const Offset(0, -400));
          await tester.pump(const Duration(milliseconds: 300));
        }
        await advance(tester, 500);
      });
      final pos = tester.state<ScrollableState>(sheetList).position;
      expect(pos.pixels, closeTo(pos.maxScrollExtent, 0.5), reason: 'scrolled to the end');
      final sky = tester.getRect(find.byKey(const ValueKey('home-footer-skyline')));
      final tag = tester.getRect(find.byKey(const ValueKey('home-footer-tag')));
      final sheet = tester.getRect(find.byType(DraggableScrollableSheet));
      // The sheet ends where the bottom bar starts.
      final bar = tester.getRect(find.byIcon(Icons.receipt_long_rounded));
      expect(sheet.bottom, lessThanOrEqualTo(bar.top));
      expect(tag.top, greaterThan(sheet.top), reason: 'the tag is on screen');
      expect(sky.bottom, lessThanOrEqualTo(sheet.bottom - 16), reason: 'room under the skyline');
      await teardown(tester);
    });
  });

  // ── 10 · recents ──────────────────────────────────────────────────────────
  group('10 · recent places', () {
    test('one row per place: same address, same name nearby, or within 150 m', () {
      final all = recentPlacesFrom([
        _ride('Clock Tower, Sardar Market, Jodhpur', 26.2934, 73.0240),
        _ride('clock tower,  sardar market, jodhpur', 26.30, 73.05), // same address
        _ride('Clock Tower, Jodhpur', 26.2940, 73.0245), // same name, 80 m
        _ride('Ghanta Ghar Gate, Jodhpur', 26.2936, 73.0242), // another name, 30 m
        _ride('Umaid Bhawan Palace, Circuit House Rd, Jodhpur', 26.2809, 73.0473),
        _ride('Unnamed Road, Paota, Jodhpur', 26.31, 73.03),
        _ride('Unnamed Road, Basni, Jodhpur', 26.22, 73.00), // same name, 10 km away: another place
        {..._ride('Old Rental, Jodhpur', 26.25, 73.02), 'service': 'rental'},
        {..._ride('Cancelled, Jodhpur', 26.26, 73.02), 'status': 'cancelled'},
      ]);
      expect(all.map((p) => p['fullAddress']), [
        'Clock Tower, Sardar Market, Jodhpur',
        'Umaid Bhawan Palace, Circuit House Rd, Jodhpur',
        'Unnamed Road, Paota, Jodhpur',
        'Unnamed Road, Basni, Jodhpur',
      ]);
      expect(all.first['name'], 'Clock Tower');
      expect(all.first['address'], 'Sardar Market, Jodhpur');
    });

    test('shown: three at most, not removed ones, not where the rider is; the next fills in', () {
      final all = recentPlacesFrom([
        _ride('A Place, Jodhpur', 26.30, 73.00),
        _ride('B Place, Jodhpur', 26.31, 73.01),
        _ride('C Place, Jodhpur', 26.32, 73.02),
        _ride('D Place, Jodhpur', 26.33, 73.03),
        _ride('E Place, Jodhpur', 26.34, 73.04),
      ]);
      List<String?> names(List<Map<String, dynamic>> l) => [for (final p in l) p['name'] as String?];
      expect(names(visibleRecentPlaces(all)), ['A Place', 'B Place', 'C Place']);
      expect(names(visibleRecentPlaces(all, hidden: [all[1]])), ['A Place', 'C Place', 'D Place']);
      // A visit 60 m from a removed one is the same place: hidden too.
      expect(names(visibleRecentPlaces(all, hidden: [{'name': 'x', 'lat': 26.3004, 'lng': 73.0003}])),
          ['B Place', 'C Place', 'D Place']);
      expect(names(visibleRecentPlaces(all, here: (lat: 26.3201, lng: 73.0201))), ['A Place', 'B Place', 'D Place']);
    });

    testWidgets('home: a duplicate shows once; ⋮ → Remove hides it, the next one comes up, and it stays hidden',
        (tester) async {
      server.rides = [
        _ride('Clock Tower, Sardar Market, Jodhpur', 26.2934, 73.0240),
        _ride('Clock Tower, Jodhpur', 26.2936, 73.0241),
        _ride('Umaid Bhawan Palace, Circuit House Rd, Jodhpur', 26.2809, 73.0473),
        _ride('Mandore Garden, Mandore, Jodhpur', 26.3485, 73.0337),
        _ride('Kaylana Lake, Jodhpur', 26.2865, 72.9668),
        // Where the rider is standing (the GPS fix): no ride to take there.
        _ride('Ratanada Circle, Jodhpur', 26.2390, 73.0244),
      ];
      await open(tester);
      expect(find.text('Clock Tower'), findsOneWidget, reason: 'one row for the same place');
      expect(find.text('Umaid Bhawan Palace'), findsOneWidget);
      expect(find.text('Mandore Garden'), findsOneWidget);
      expect(find.text('Kaylana Lake'), findsNothing, reason: 'three at most');
      expect(find.text('Ratanada Circle'), findsNothing, reason: 'the place the rider is at');

      await tap(tester, find.byKey(const ValueKey('recent-menu-0')), ms: 600);
      expect(find.byKey(const ValueKey('recent-action-save')), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('recent-action-remove')), ms: 600);
      expect(find.text('Clock Tower'), findsNothing);
      expect(find.text('Kaylana Lake'), findsOneWidget, reason: 'the next recent place fills in');
      expect(find.text('Removed from recent places'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kHiddenRecentsKey), contains('Clock Tower, Sardar Market, Jodhpur'));
      await teardown(tester);

      // A fresh home (app restart): still hidden.
      await open(tester);
      expect(find.text('Clock Tower'), findsNothing);
      expect(find.text('Umaid Bhawan Palace'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('long press offers Remove too; Undo brings the place back', (tester) async {
      server.rides = [
        _ride('Clock Tower, Sardar Market, Jodhpur', 26.2934, 73.0240),
        _ride('Umaid Bhawan Palace, Circuit House Rd, Jodhpur', 26.2809, 73.0473),
      ];
      await open(tester);
      await act(() async {
        await tester.longPress(find.byKey(const ValueKey('recent-0')));
        await advance(tester, 600);
      });
      await tap(tester, find.byKey(const ValueKey('recent-action-remove')), ms: 600);
      expect(find.text('Clock Tower'), findsNothing);
      await tap(tester, find.text('Undo'), ms: 600);
      expect(find.text('Clock Tower'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kHiddenRecentsKey), isNot(contains('Clock Tower')));
      await teardown(tester);
    });
  });

  // ── 12 · profile ──────────────────────────────────────────────────────────
  testWidgets('12 · the profile has no Split Requests entry (the rest stay)', (tester) async {
    await open(tester);
    await tap(tester, find.byIcon(Icons.person_rounded), ms: 600);
    expect(find.text('Split Requests'), findsNothing);
    expect(find.byIcon(Icons.call_split), findsNothing);
    for (final t in ['Edit Profile', 'Wallet', 'Trip Details', 'Offers & Promos', 'Notifications',
        'Help & Support', 'Settings', 'Logout']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(find.byType(SplitRequestsScreen), findsNothing);
    await teardown(tester);
  });

  // ── 13 · maps ─────────────────────────────────────────────────────────────
  group('13 · dark mode keeps the light map', () {
    testWidgets('mapStyleFor / useNightMap: the light map in both themes', (tester) async {
      String? light, dark;
      bool? nightLight, nightDark;
      await tester.pumpWidget(MaterialApp(home: Theme(data: AppTheme.lightTheme, child: Builder(builder: (c) {
        expect(Theme.of(c).brightness, Brightness.light);
        light = mapStyleFor(c);
        nightLight = useNightMap(c);
        return const SizedBox();
      }))));
      await tester.pumpWidget(MaterialApp(home: Theme(data: AppTheme.darkTheme, child: Builder(builder: (c) {
        expect(Theme.of(c).brightness, Brightness.dark);
        dark = mapStyleFor(c);
        nightDark = useNightMap(c);
        return const SizedBox();
      }))));
      expect(dark, light, reason: 'the same (light) style in dark mode');
      expect(dark, isNot(kMapStyleNight));
      expect(dark, isNull, reason: "Google's standard light map");
      expect(nightDark, isFalse);
      expect(nightLight, isFalse);
    });

    testWidgets('the home map in the dark theme has no dark style', (tester) async {
      await open(tester, theme: AppTheme.darkTheme);
      final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
      expect(map.style, isNull);
      await teardown(tester);
    });
  });

  // ── 320 px, dark, Hindi ───────────────────────────────────────────────────
  group('320 px · dark · Hindi', () {
    setUp(() => L10n.debugSet('hi'));
    tearDown(() => L10n.debugSet('en'));

    testWidgets('home end to end: popular places + View more, ads, footer, recents menu — no overflow', (tester) async {
      server.popular = [for (var i = 0; i < 9; i++) _place(i, name: 'Place $i with a fairly long name for wrapping')];
      server.pageBanners = [
        {'id': 'b1', 'title': 'hello'},
        {'id': 'b2', 'title': 'A very long offer title that goes on and on and on', 'subtitle': 'And a long subtitle under it as well'},
      ];
      server.rides = [_ride('A place with a long, long name, Some Long Area Name, Jodhpur', 26.2934, 73.0240)];
      server.config = {'services': [{'key': 'cab', 'bgColor': '#FFF4CC'}]};
      await open(tester, size: const Size(320, 2600), theme: AppTheme.darkTheme);
      expect(find.text(_hi('View more')), findsOneWidget);
      expect(find.text(_hi('Popular places near you')), findsOneWidget);
      expect(find.text(_hi('Made for India')), findsOneWidget);
      expect(find.text(_hi('Crafted in Rajasthan')), findsOneWidget);
      expect(find.text('#GoGora'), findsOneWidget, reason: 'the hashtag stays');
      expect(find.byTooltip(_hi('More options')), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('recent-menu-0')), ms: 600);
      expect(find.text(_hi('Remove')), findsOneWidget);
      await act(() async {
        Navigator.of(tester.element(find.byKey(const ValueKey('recent-action-remove')))).pop();
        await advance(tester, 600);
      });
      await tap(tester, find.byKey(const ValueKey('popular-view-more')));
      expect(find.byType(PopularPlacesPage), findsOneWidget);
      expect(find.text(_hi('Popular places near you')), findsOneWidget);
      // The page is dark too.
      final page = tester.widget<Scaffold>(find.descendant(of: find.byType(PopularPlacesPage), matching: find.byType(Scaffold)));
      expect(page.backgroundColor!.computeLuminance(), lessThan(0.2));
      await teardown(tester);
    });

    testWidgets('the footer and a styled ad in light theme at 320 px', (tester) async {
      server.pageBanners = [{'id': 'b1', 'title': 'hello', 'subtitle': 'Gora is live in Jodhpur'}];
      await open(tester, size: const Size(320, 2600));
      expect(find.byKey(const ValueKey('home-ad-styled')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-footer-skyline')), findsOneWidget);
      expect(find.text(_hi('Offers for you')), findsOneWidget);
      await teardown(tester);
    });
  });

  test('the new home strings have Hindi', () {
    for (final k in ['View more', 'Removed from recent places', 'Undo', 'Remove', 'More options']) {
      _hi(k);
    }
  });
}
