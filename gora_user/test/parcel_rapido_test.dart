import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/parcel_sizes.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

import 'active_ride_screen_test.dart' as live;

// ─────────────────────────────────────────────────────────────────────────────
// Parcel, Rapido style.
//
//  * The package sizes are the admin's (app-config parcel.sizes); an older
//    server without them gets Small 5 kg / Medium 10 kg. The first is chosen.
//  * The estimate and the booking carry the chosen size's maxKg (the quote is
//    signed over the weight); the booking adds the size key — and no receiver,
//    COD, item type or stops.
//  * The photo is optional: booked without one, and with the ones added.
//  * 320 px, dark mode, Hindi.
//  * Live: the rider is shown the drop OTP to share with whoever takes it.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

const _rajkot = 'Guruprasad Appartment, Sadar, Rajkot, Gujarat 360001, India';
const _ahmedabad = 'Ahmedabad, Gujarat, India';
const _surat = 'Surat, Gujarat, India';

const _adminSizes = {
  'sizes': [
    {'key': 'envelope', 'label': 'Envelope', 'maxKg': 2, 'note': 'Letters and papers'},
    {'key': 'small', 'label': 'Small', 'maxKg': 5, 'note': 'Documents, keys, phone'},
    {'key': 'big_box', 'label': 'Big box', 'maxKg': 20, 'note': ''},
  ],
};

/// The mocked server: app-config (with [parcel] when set), places, the
/// estimate (Bike priced by weight), uploads and the booking.
class _Server {
  Map<String, dynamic>? parcel;
  final estimates = <Map<String, dynamic>>[];
  Map<String, dynamic>? booked;
  int uploads = 0;
  /// While set, /fare/estimate answers only once it completes.
  Completer<void>? hold;
  /// Merged into the Bike row of every estimate: the part of its fare that is
  /// toll / parking, its models …
  Map<String, dynamic> bikeExtras = const {};
  /// /directions answers this encoded polyline when set.
  String? polyline;
  final directions = <Uri>[];

  late final MockClient client = MockClient((req) async {
    final p = req.url.path;
    if (p.endsWith('/app-config')) {
      return _json({'config': {'services': [], 'parcel': ?parcel}});
    }
    if (p.endsWith('/places/reverse')) return _json({'address': _rajkot});
    if (p.endsWith('/places/autocomplete')) {
      // "Sur…" finds Surat; anything else Ahmedabad.
      if ((req.url.queryParameters['q'] ?? '').startsWith('Sur')) {
        return _json({'predictions': [
          {'placeId': 'srt', 'description': _surat, 'mainText': 'Surat', 'secondaryText': 'Gujarat, India'},
        ]});
      }
      return _json({'predictions': [
        {'placeId': 'amd', 'description': _ahmedabad, 'mainText': 'Ahmedabad', 'secondaryText': 'Gujarat, India'},
      ]});
    }
    if (p.endsWith('/places/details')) {
      if (req.url.queryParameters['placeId'] == 'srt') return _json({'lat': 21.1702, 'lng': 72.8311, 'address': _surat});
      return _json({'lat': 23.0225, 'lng': 72.5714, 'address': _ahmedabad});
    }
    if (p.endsWith('/directions')) {
      directions.add(req.url);
      return _json({'polyline': ?polyline, 'distanceKm': 214, 'durationMin': 230});
    }
    if (p.endsWith('/fare/estimate')) {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      estimates.add(b);
      final h = hold;
      if (h != null) await h.future;
      final kg = (b['weightKg'] as num?) ?? 0;
      return _json({'available': true, 'distance': 12.4, 'duration': 31, 'vehicles': [
        {'name': 'Bike', 'fare': 80 + 3 * kg, 'etaMin': 4, 'imageUrl': '', 'quoteToken': 'q-Bike-$kg', ...bikeExtras},
        {'name': 'Tempo', 'fare': 300, 'etaMin': 9, 'imageUrl': '', 'quoteToken': 'q-Tempo-$kg'},
      ]});
    }
    if (p.endsWith('/upload')) {
      uploads++;
      return _json({'url': '/uploads/parcel-$uploads.jpg'});
    }
    if (p.endsWith('/rides/book')) {
      booked = jsonDecode(req.body) as Map<String, dynamic>;
      return _json({'error': 'stop here'});
    }
    return _json({});
  });
}

UserProvider _rider() => UserProvider()..setUser({'name': 'Yash Kathiriya', 'phone': '+91 98765 00000'});

Widget _app(Widget home, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => _rider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: home,
      ),
    );

Future<void> _wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _wait(tester, 1000);
  while (tester.takeException() != null) {}
}

/// Runs [body] while collecting layout overflows (and only those).
Future<List<String>> _overflows(Future<void> Function() body) async {
  final found = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed') || t.contains('RenderFlex')) {
      found.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
  return found;
}

Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  if (f.evaluate().isEmpty) {
    await tester.scrollUntilVisible(f, 150, scrollable: find.byType(Scrollable).first, maxScrolls: 30);
  }
  await tester.ensureVisible(f);
  await _wait(tester, 200);
  await tester.tap(f);
  await _wait(tester, 400);
}

Future<void> _setDrop(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).at(1), 'Ahmedabad');
  await _wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Ahmedabad'));
  await _wait(tester, 1000);
}

Finder _size$(String key) => find.byKey(ValueKey('parcel-size-$key'));

bool _chosen(String key) => find
    .descendant(of: _size$(key), matching: find.byIcon(Icons.check_circle_rounded))
    .evaluate()
    .isNotEmpty;

ElevatedButton _cta(WidgetTester tester, String label) =>
    tester.widget<ElevatedButton>(find.ancestor(of: find.text(label), matching: find.byType(ElevatedButton)));

String _fare(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('parcel-fare'))).data!;

/// Every text on screen, built or not yet scrolled to.
List<String> _texts(WidgetTester tester) => [
      for (final e in find.byType(RichText, skipOffstage: false).evaluate())
        (e.widget as RichText).text.toPlainText(),
    ];

/// Scrolls the page to its end so every lazily built row is laid out.
Future<void> _scrollThrough(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -300), warnIfMissed: false);
    await _wait(tester, 200);
  }
}

bool _isWhite(Color? c) => c != null && c.toARGB32() == 0xFFFFFFFF;

/// Surfaces painted pure white under [root] (as in hindi_ride_test).
List<String> _whiteSurfaces(Finder root) {
  final hits = <String>[];
  for (final e in find.descendant(of: root, matching: find.byWidgetPredicate((_) => true)).evaluate()) {
    final w = e.widget;
    Color? c;
    if (w is Container) {
      c = w.color ?? (w.decoration is BoxDecoration ? (w.decoration as BoxDecoration).color : null);
    } else if (w is DecoratedBox && w.decoration is BoxDecoration) {
      c = (w.decoration as BoxDecoration).color;
    } else if (w is Material) {
      c = w.color;
    } else if (w is ColoredBox) {
      c = w.color;
    } else if (w is Scaffold) {
      c = w.backgroundColor;
    }
    if (_isWhite(c)) hits.add('${w.runtimeType} ${w.key ?? ''}');
  }
  return hits;
}

/// Text drawn in a dark colour under [root] (unreadable on the dark theme).
List<String> _darkTexts(Finder root) {
  final hits = <String>[];
  for (final e in find.descendant(of: root, matching: find.byType(RichText)).evaluate()) {
    final rt = e.widget as RichText;
    void visit(InlineSpan span, Color? inherited) {
      final color = span.style?.color ?? inherited;
      if (span is TextSpan) {
        final text = span.text ?? '';
        if (text.trim().isNotEmpty && color != null && color.a > 0.5 && color.computeLuminance() < 0.12) {
          hits.add('"$text" $color');
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child, color);
        }
      }
    }
    visit(rt.text, null);
  }
  return hits;
}

Future<XFile?> _fakePhoto() async => XFile.fromData(Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]), name: 'parcel.jpg');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    L10n.debugSet('en');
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
            'latitude': 22.3039, 'longitude': 70.8022, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
            'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
          };
      }
      return null;
    });
  });
  tearDown(() => L10n.debugSet('en'));

  // ── The sizes, from the app config ──
  group('parcelSizesFrom', () {
    test("reads the admin's sizes, in the admin's order", () {
      final s = parcelSizesFrom({'parcel': _adminSizes});
      expect(s.map((e) => e.key), ['envelope', 'small', 'big_box']);
      expect(s.map((e) => e.label), ['Envelope', 'Small', 'Big box']);
      expect(s.map((e) => e.maxKg), [2, 5, 20]);
      expect(s.map((e) => e.note), ['Letters and papers', 'Documents, keys, phone', '']);
    });

    test('an older server (no parcel sizes) gets Small 5 kg and Medium 10 kg', () {
      expect(kDefaultParcelSizes.map((e) => (e.key, e.label, e.maxKg, e.note)), [
        ('small', 'Small', 5, 'Documents, keys, phone'),
        ('medium', 'Medium', 10, 'Shoebox, laptop, bag'),
      ]);
      for (final cfg in <Map?>[
        null, {}, {'parcel': null}, {'parcel': {}}, {'parcel': {'sizes': []}}, {'parcel': {'sizes': 'small'}},
        {'parcel': {'sizes': [{'key': '', 'maxKg': 5}, {'key': 'x', 'maxKg': 0}]}},
      ]) {
        expect(parcelSizesFrom(cfg), kDefaultParcelSizes, reason: '$cfg');
      }
    });

    test('skips broken entries and repeats, and keeps at most 6', () {
      final s = parcelSizesFrom({'parcel': {'sizes': [
        {'key': 'a', 'label': '', 'maxKg': '3'},       // label falls back to the key; "3" is read
        {'key': 'b', 'label': 'B', 'maxKg': -1},       // no
        {'key': 'c', 'label': 'C', 'maxKg': 'heavy'},  // no
        {'label': 'No key', 'maxKg': 4},               // no
        {'key': 'a', 'label': 'Again', 'maxKg': 9},    // repeat
        'not a map',
        for (var i = 1; i <= 8; i++) {'key': 'k$i', 'label': 'K$i', 'maxKg': 5 + i},
      ]}});
      expect(s, hasLength(kMaxParcelSizes));
      expect(s.first, const ParcelSize(key: 'a', label: 'a', maxKg: 3));
      expect(s.map((e) => e.key), ['a', 'k1', 'k2', 'k3', 'k4', 'k5']);
    });

    test('built-in names and notes in Hindi; what the admin typed, as typed', () {
      L10n.debugSet('hi');
      const small = ParcelSize(key: 'small', label: 'Small', maxKg: 5, note: 'Documents, keys, phone');
      const mine = ParcelSize(key: 'envelope', label: 'Envelope', maxKg: 2.5, note: 'Letters only');
      expect(small.shownLabel, 'छोटा');
      expect(small.shownNote, hiRide['Documents, keys, phone']);
      expect(small.limitText, '5 किलो तक');
      expect(mine.shownLabel, 'Envelope');
      expect(mine.shownNote, 'Letters only');
      expect(mine.limitText, '2.5 किलो तक');
      for (final k in ['Small', 'Medium', 'Large', 'Up to {n} kg', 'Documents, keys, phone', 'Shoebox, laptop, bag']) {
        expect(hiRide[k], isNotNull, reason: k);
      }
      L10n.debugSet('en');
      expect(small.limitText, 'Up to 5 kg');
      expect(kgText(10.0), '10');
    });
  });

  // ── The screen ──
  group('parcel screen', () {
    testWidgets("the size cards are the admin's, and the first is chosen", (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server()..parcel = _adminSizes;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
      }, () => server.client);
      for (final t in ['Envelope', 'Up to 2 kg', 'Letters and papers', 'Small', 'Up to 5 kg', 'Big box', 'Up to 20 kg']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.text('Medium'), findsNothing, reason: 'the defaults are not added to the admin list');
      expect(_chosen('envelope'), isTrue);
      expect(_chosen('small'), isFalse);
      expect(_chosen('big_box'), isFalse);
      expect(server.estimates, isNotEmpty);
      expect(server.estimates.last['weightKg'], 2, reason: 'priced at the first size');
      await _teardown(tester);
    });

    testWidgets('an older server without sizes: Small 5 kg and Medium 10 kg, Small chosen', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
      }, () => server.client);
      for (final t in ['Small', 'Up to 5 kg', 'Documents, keys, phone', 'Medium', 'Up to 10 kg', 'Shoebox, laptop, bag']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(_chosen('small'), isTrue);
      expect(_chosen('medium'), isFalse);
      expect(server.estimates.last['weightKg'], 5);
      await _teardown(tester);
    });

    testWidgets('choosing a size asks the estimate again with its maxKg; the fare and button follow', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        expect(_cta(tester, 'Add drop location').onPressed, isNull);
        await _setDrop(tester);
        expect(server.estimates.last['weightKg'], 5);
        expect(server.estimates.last['dropLat'], 23.0225);
        expect(_fare(tester), '₹95', reason: 'Bike at 5 kg, chosen for the rider');
        expect(_cta(tester, 'Book Bike').onPressed, isNotNull);

        await _tapVisible(tester, _size$('medium'));
        expect(_chosen('medium'), isTrue);
        expect(_chosen('small'), isFalse);
        expect(server.estimates.last['weightKg'], 10);
        expect(_fare(tester), '₹110');

        await _tapVisible(tester, find.text('Tempo'));
        expect(_fare(tester), '₹300');
        expect(_cta(tester, 'Book Tempo').onPressed, isNotNull);
      }, () => server.client);
      expect(server.estimates.every((e) => e['service'] == 'delivery'), isTrue);
      await _teardown(tester);
    });

    testWidgets("a vehicle's parcel limit: shown on its row; a heavier size greys it out and picks one that fits", (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server()..bikeExtras = const {'parcelMaxKg': 5};
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        await _setDrop(tester);
        expect(find.text('Up to 5 kg · Pickup in ~4 min'), findsOneWidget, reason: 'Small (5 kg) fits the Bike');
        expect(_cta(tester, 'Book Bike').onPressed, isNotNull);

        await _tapVisible(tester, _size$('medium'));
        expect(server.estimates.last['weightKg'], 10);
        expect(find.text('Up to 5 kg · too small for this parcel'), findsOneWidget);
        expect(_cta(tester, 'Book Tempo').onPressed, isNotNull, reason: 'the first vehicle that fits is chosen');
        expect(_fare(tester), '₹300');

        await _tapVisible(tester, find.text('Bike'));
        expect(_cta(tester, 'Book Tempo').onPressed, isNotNull, reason: 'a vehicle too small cannot be chosen');

        // Back up to the sizes (the list scrolled down to the Bike row).
        if (_size$('small').evaluate().isEmpty) {
          await tester.scrollUntilVisible(_size$('small'), -150, scrollable: find.byType(Scrollable).first, maxScrolls: 30);
        }
        await _tapVisible(tester, _size$('small'));
        expect(server.estimates.last['weightKg'], 5);
        expect(_cta(tester, 'Book Tempo').onPressed, isNotNull, reason: "the rider's choice stays while it fits");
      }, () => server.client);
      await _teardown(tester);
    });

    testWidgets('no vehicle takes the size: said so, nothing to book', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server()..bikeExtras = const {'overWeight': true};
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        await _setDrop(tester);
        expect(find.text('Tempo'), findsOneWidget);
      }, () => server.client);
      await _teardown(tester);
    });

    test('parcelVehicleFits / parcelLimitLine', () {
      expect(parcelVehicleFits({'name': 'Bike'}, 50), isTrue, reason: 'no limit of its own');
      expect(parcelVehicleFits({'parcelMaxKg': 0}, 50), isTrue);
      expect(parcelVehicleFits({'parcelMaxKg': 10}, 10), isTrue);
      expect(parcelVehicleFits({'parcelMaxKg': 10}, 11), isFalse);
      expect(parcelVehicleFits({'parcelMaxKg': 0, 'overWeight': true}, 1), isFalse, reason: "the server's word wins");
      expect(parcelLimitLine({'name': 'Bike'}, 5), isNull);
      expect(parcelLimitLine({'parcelMaxKg': 20}, 5), 'Up to 20 kg');
      expect(parcelLimitLine({'parcelMaxKg': 5}, 10), 'Up to 5 kg · too small for this parcel');
    });

    testWidgets('the button waits for the price of the size on show', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        await _setDrop(tester);
        expect(_cta(tester, 'Book Bike').onPressed, isNotNull);
        server.hold = Completer<void>();
        await _tapVisible(tester, _size$('medium'));
        expect(_cta(tester, 'Getting prices…').onPressed, isNull, reason: 'the 5 kg quote must not book a 10 kg parcel');
        server.hold!.complete();
        server.hold = null;
        await _wait(tester, 600);
        expect(_cta(tester, 'Book Bike').onPressed, isNotNull);
        expect(_fare(tester), '₹110');
      }, () => server.client);
      await _teardown(tester);
    });

    testWidgets('booking: the size key and its maxKg, the rider as sender — no receiver, COD, item type or stops', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        await _setDrop(tester);
        await _tapVisible(tester, _size$('medium'));
        await tester.tap(find.text('Book Bike'));
        await _wait(tester, 1000);
      }, () => server.client);
      final b = server.booked;
      expect(b, isNotNull, reason: 'one tap books: no second confirm step');
      expect(find.text('Confirm & Find Driver'), findsNothing);
      expect(b!['service'], 'delivery');
      expect(b['packageSize'], 'medium');
      expect(b['weightKg'], 10);
      expect(b['vehicleType'], 'Bike');
      expect(b['fare'], 110);
      expect(b['quoteToken'], 'q-Bike-10');
      expect(b['senderName'], 'Yash Kathiriya');
      expect(b['senderPhone'], '9876500000');
      expect(b['paymentMode'], 'cash');
      expect(b['pickupAddress'], _rajkot);
      expect(b['dropAddress'], _ahmedabad);
      expect(b['clientRequestId'], isA<String>());
      for (final k in ['receiverName', 'receiverPhone', 'itemType', 'codAmount', 'deliveryStops', 'stops',
          'isFragile', 'itemValue', 'scheduledAt', 'parcelPhotos', 'couponDiscount']) {
        expect(b.containsKey(k), isFalse, reason: '$k must not be sent');
      }
      // Signed over the weight: the replayed quote was asked for exactly this.
      final q = server.estimates.last;
      expect(q['weightKg'], b['weightKg']);
      expect(q['dropLat'], b['dropLat']);
      expect(q['dropLng'], b['dropLng']);
      expect(q['pickupLat'], b['pickupLat']);
      await _teardown(tester);
    });

    testWidgets('the photo is optional: added photos are booked, a removed one is not', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen(pickPhoto: _fakePhoto)));
        await _wait(tester, 1200);
        expect(find.text('Optional'), findsOneWidget);
        await _setDrop(tester);
        await _tapVisible(tester, find.byKey(const ValueKey('parcel-add-photo')));
        await _wait(tester, 600);
        await _tapVisible(tester, find.byKey(const ValueKey('parcel-add-photo')));
        await _wait(tester, 600);
        expect(server.uploads, 2);
        expect(find.byKey(const ValueKey('parcel-photo-1')), findsOneWidget);
        await tester.tap(find.byTooltip('Remove photo').first);
        await _wait(tester, 300);
        expect(find.byKey(const ValueKey('parcel-photo-1')), findsNothing);
        await tester.tap(find.text('Book Bike'));
        await _wait(tester, 1000);
      }, () => server.client);
      expect(server.booked!['parcelPhotos'], ['/uploads/parcel-2.jpg']);
      await _teardown(tester);
    });

    testWidgets('nothing about a receiver, an item type, COD or more options', (tester) async {
      _size(tester, const Size(412, 1400));
      final server = _Server();
      final seen = <String>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        await _setDrop(tester);
        // The route view: its sheet, top to bottom.
        expect(find.byType(TextField), findsNothing, reason: 'nothing is typed on the route view');
        for (final t in ['Package size', 'Vehicle & fare']) {
          expect(find.text(t), findsOneWidget, reason: t);
        }
        seen.addAll(_texts(tester));
        await _scrollThrough(tester);
        seen.addAll(_texts(tester));
        expect(find.text('Parcel photo'), findsOneWidget);
        // "Change": the fields again — the only things typed are pickup and drop.
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000), warnIfMissed: false);
        await _wait(tester, 300);
        await tester.tap(find.byKey(const ValueKey('parcel-route-change')));
        await _wait(tester, 300);
        expect(find.byType(TextField), findsNWidgets(2), reason: 'only pickup and drop are typed');
        for (final t in ['Pickup & drop', 'Package size', 'Parcel photo', 'Vehicle & fare']) {
          expect(find.text(t), findsOneWidget, reason: t);
        }
        seen.addAll(_texts(tester));
        await _scrollThrough(tester);
        seen.addAll(_texts(tester));
      }, () => server.client);
      final all = seen.join(' | ');
      for (final word in ['receiver', 'recipient', 'cod', 'fragile', 'more options', 'what are you sending',
          'receive parcel', 'schedule', 'item value', 'item type']) {
        expect(RegExp(r'\b' '$word' r'\b', caseSensitive: false).hasMatch(all), isFalse, reason: '"$word" in: $all');
      }
      await _teardown(tester);
    });

    for (final dark in [false, true]) {
      testWidgets('320 px ${dark ? 'dark' : 'light'}: six long admin sizes, a photo, the fare — nothing overflows', (tester) async {
        _size(tester, const Size(320, 568));
        final server = _Server()..parcel = {'sizes': [
          for (var i = 1; i <= 6; i++)
            {'key': 's$i', 'label': 'Extra large box $i'.padRight(20, 'x'), 'maxKg': 5 * i,
             'note': 'Suitcase, microwave oven, two big cartons of books and files $i'.substring(0, 60)},
        ]};
        final o = await _overflows(() => http.runWithClient(() async {
          await tester.pumpWidget(_app(const ParcelBookingScreen(pickPhoto: _fakePhoto), dark: dark));
          await _wait(tester, 1200);
          await _setDrop(tester);
          await _tapVisible(tester, _size$('s6'));
          await _tapVisible(tester, find.byKey(const ValueKey('parcel-add-photo')));
          await _wait(tester, 600);
          await _scrollThrough(tester);
        }, () => server.client));
        expect(o, isEmpty, reason: 'overflowed at 320 px');
        expect(_fare(tester), '₹170');
        if (dark) {
          final page = find.byType(ParcelBookingScreen);
          expect(_whiteSurfaces(page), isEmpty, reason: 'white surfaces on the dark theme');
          expect(_darkTexts(page), isEmpty, reason: 'dark text on the dark theme');
        }
        await _teardown(tester);
      });
    }

    testWidgets('Hindi: the steps, built-in sizes and button in Hindi, admin names as typed; fits 320 px', (tester) async {
      L10n.debugSet('hi');
      _size(tester, const Size(320, 568));
      final server = _Server()..parcel = _adminSizes;
      final seen = <String>[];
      final o = await _overflows(() => http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await _wait(tester, 1200);
        // The fields, before a drop: the steps.
        seen.addAll(_texts(tester));
        await _scrollThrough(tester);
        seen.addAll(_texts(tester));
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000), warnIfMissed: false);
        await _wait(tester, 300);
        await _setDrop(tester);
        // The route view's sheet. The list is lazy: the top scrolls out of the
        // tree on the way down.
        seen.addAll(_texts(tester));
        await _scrollThrough(tester);
        seen.addAll(_texts(tester));
      }, () => server.client));
      expect(o, isEmpty);
      final all = seen.join(' | ');
      for (final t in [
        hiRide['Send a parcel']!, hiRide['Pickup & drop']!, hiRide['Package size']!, 'छोटा', '5 किलो तक',
        hiRide['Documents, keys, phone']!, 'Envelope', 'Big box', 'Letters and papers', hiRide['Parcel photo']!,
        hiRide['Optional']!, hiRide['Vehicle & fare']!, '{vehicle} बुक करें'.replaceAll('{vehicle}', 'Bike'),
        // The route view
        hiRide['Parcel']!, hiRide['Door-to-door delivery within the city']!, 'बदलें',
        hiRide['Doorstep\nDelivery']!, hiRide['Live\ntracking']!, hiRide['OTP\nhandover']!,
        hiRide['Total bill']!, hiRide['Delivery charge']!, hiRide['Our fleet']!,
        // The fare card's fine print, every sentence in Hindi.
        FareNote.sentences(parcel: true).map((s) => hiRide[s]!).join(' '),
      ]) {
        expect(all.contains(t), isTrue, reason: '"$t" missing in: $all');
      }
      await _teardown(tester);
    });
  });

  // ── Live: the rider holds the drop OTP ──
  // ── The route view: both points chosen ──
  group('route view', () {
    // Rajkot → Ahmedabad in three points: (22.3039, 70.8022), (22.66, 71.6),
    // (23.0225, 72.5714).
    const poly = 'kfcgCwpcoLspdAgyzCsxeAgv|D';
    const extras = {
      'toll': 5, 'parking': 20,
      'parkingLines': [{'name': 'Rajkot Junction', 'side': 'pickup', 'fee': 20}],
      'models': ['Activa', 'Splendor', ' '],
    };

    String textOf(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(ValueKey(key), skipOffstage: false)).data!;

    /// Scrolls the route view's sheet until [f] is on screen.
    Future<void> showInSheet(WidgetTester tester, Finder f, {bool up = false}) async {
      await tester.scrollUntilVisible(f, up ? -150 : 150, maxScrolls: 40,
          scrollable: find.descendant(of: find.byKey(const ValueKey('parcel-sheet')), matching: find.byType(Scrollable)).first);
      await _wait(tester, 300);
    }

    Future<void> openWithDrop(WidgetTester tester, _Server server) async {
      await tester.pumpWidget(_app(const ParcelBookingScreen()));
      await _wait(tester, 1200);
      await _setDrop(tester);
    }

    testWidgets('the map with the route and both markers on top, the sheet below — nothing typed', (tester) async {
      _size(tester, const Size(412, 900));
      final server = _Server()..polyline = poly;
      await http.runWithClient(() => openWithDrop(tester, server), () => server.client);
      final map = tester.widget<GoogleMap>(find.byKey(const ValueKey('parcel-route-map')));
      expect(map.markers.map((m) => m.position).toSet(),
          {const LatLng(22.3039, 70.8022), const LatLng(23.0225, 72.5714)}, reason: 'the pickup and the drop');
      expect(map.polylines.single.points, hasLength(3), reason: 'the road route from /directions');
      // Built already framing the trip, above the sheet: no fit waits on the map.
      final cam = map.initialCameraPosition;
      expect(cam.zoom, greaterThan(5), reason: 'not the world view');
      final lat = [22.3039, 23.0225], lng = [70.8022, 72.5714];
      expect(cam.target.longitude, closeTo((lng[0] + lng[1]) / 2, 0.01));
      expect(cam.target.latitude, lessThan(lat[0]),
          reason: 'the camera looks south of the trip, so the trip sits above the sheet');
      // Both markers land in the strip the sheet leaves open: below the back
      // button's row (56 px), above the sheet (60% of the map from the bottom).
      final mapBox = tester.getSize(find.byKey(const ValueKey('parcel-route-map')));
      double y(double la) {
        final s = math.sin(la * math.pi / 180);
        return 0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi);
      }
      final scale = 256 * math.pow(2, cam.zoom);
      for (final m in map.markers) {
        final px = mapBox.width / 2 + (m.position.longitude - cam.target.longitude) / 360 * scale;
        final py = mapBox.height / 2 + (y(m.position.latitude) - y(cam.target.latitude)) * scale;
        expect(px, inInclusiveRange(0, mapBox.width), reason: '${m.markerId.value} x');
        expect(py, inInclusiveRange(56, mapBox.height * 0.4), reason: '${m.markerId.value} y');
      }
      final d = server.directions.single.queryParameters;
      expect([d['originLat'], d['originLng'], d['destLat'], d['destLng']], ['22.3039', '70.8022', '23.0225', '72.5714']);
      expect(find.byType(TextField), findsNothing);
      final route = find.byKey(const ValueKey('parcel-route'));
      // 12.4 km is shown whole from 10 km up.
      for (final t in [_rajkot, _ahmedabad, '12 km · 31 min', 'Change']) {
        expect(find.descendant(of: route, matching: find.text(t)), findsOneWidget, reason: t);
      }
      for (final t in ['Parcel', 'Door-to-door delivery within the city', 'Doorstep\nDelivery', 'Live\ntracking', 'OTP\nhandover']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.byKey(const ValueKey('parcel-art')), findsOneWidget);
      expect(find.byTooltip('Back'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets("the bill is the chosen vehicle's fare as quoted, split into its parts; the fleet follows the vehicle", (tester) async {
      _size(tester, const Size(412, 900));
      final server = _Server()..bikeExtras = extras;
      await http.runWithClient(() async {
        await openWithDrop(tester, server);
        await showInSheet(tester, find.byKey(const ValueKey('parcel-fleet')));
        // Bike at 5 kg: ₹95, of which ₹5 toll and ₹20 parking.
        expect(textOf(tester, 'parcel-bill-total'), '₹95');
        expect(textOf(tester, 'parcel-bill-total'), _fare(tester), reason: 'the bill and the button agree');
        expect(textOf(tester, 'parcel-bill-delivery'), '₹70');
        expect(textOf(tester, 'parcel-bill-toll'), '₹5');
        expect(textOf(tester, 'parcel-bill-parking'), '₹20');
        expect(find.text('Parking charges (Rajkot Junction)'), findsOneWidget);
        expect(find.byKey(const ValueKey('parcel-bill-coupon')), findsNothing);
        // The fine print inside the bill card (Ola's fare card has one).
        final note = find.descendant(of: find.byKey(const ValueKey('parcel-bill')), matching: find.byKey(const ValueKey('fare-note')));
        expect(textOf(tester, 'fare-note'), FareNote.sentences(parcel: true).join(' '));
        expect(note, findsOneWidget);
        for (final s in [
          'This price is fixed when you book.',
          'already includes any toll and parking',
          'A cancellation fee may apply once a driver has accepted.',
          'The invoice is in Your trips after delivery.',
        ]) {
          expect(textOf(tester, 'fare-note'), contains(s));
        }
        expect(textOf(tester, 'fare-note'), isNot(contains('stop')), reason: 'a parcel has no stops to wait at');
        expect(find.textContaining('convenience'), findsNothing, reason: 'there is no convenience fee');
        final fleet = find.byKey(const ValueKey('parcel-fleet'));
        String fleetPicture() => (tester
                .widget<Image>(find.descendant(of: find.byKey(const ValueKey('parcel-fleet'), skipOffstage: false),
                    matching: find.byKey(const ValueKey('fleet-picture'), skipOffstage: false)))
                .image as AssetImage)
            .assetName;
        expect(fleetPicture(), 'assets/images/vehicles/fleet_bike.webp', reason: 'three bikes, as Ola shows its fleet');
        expect(find.descendant(of: fleet, matching: find.text('Bike')), findsNothing, reason: 'the picture, then the models');
        expect(find.descendant(of: fleet, matching: find.text('Activa, Splendor or similar')), findsOneWidget);

        // Another size: the bill waits for its price, then follows it.
        server.hold = Completer<void>();
        await showInSheet(tester, _size$('medium'), up: true);
        await tester.tap(_size$('medium'));
        await _wait(tester, 400);
        expect(find.byKey(const ValueKey('parcel-bill'), skipOffstage: false), findsNothing, reason: 'no bill for a size not priced yet');
        server.hold!.complete();
        server.hold = null;
        await _wait(tester, 600);
        expect(textOf(tester, 'parcel-bill-total'), '₹110');
        expect(textOf(tester, 'parcel-bill-delivery'), '₹85');
        expect(server.directions, hasLength(1), reason: 'a new size is a new price, not a new route');

        // Another vehicle: its own bill and fleet.
        await _tapVisible(tester, find.text('Tempo'));
        expect(textOf(tester, 'parcel-bill-total'), '₹300');
        expect(textOf(tester, 'parcel-bill-delivery'), '₹300');
        expect(find.byKey(const ValueKey('parcel-bill-toll'), skipOffstage: false), findsNothing);
        expect(find.byKey(const ValueKey('parcel-bill-parking'), skipOffstage: false), findsNothing);
        expect(fleetPicture(), 'assets/images/vehicles/fleet_truck.webp', reason: 'a tempo: the trucks');
        expect(find.textContaining('or similar', skipOffstage: false), findsNothing, reason: 'Tempo has no models');
        expect(_fare(tester), '₹300');
      }, () => server.client);
      await _teardown(tester);
    });

    testWidgets('"Change": the fields with both places; "See route on map" goes back as it was; a new drop, a new route and price', (tester) async {
      _size(tester, const Size(412, 900));
      final server = _Server()..polyline = poly;
      await http.runWithClient(() async {
        await openWithDrop(tester, server);
        final asked = server.estimates.length;
        await tester.tap(find.byKey(const ValueKey('parcel-route-change')));
        await _wait(tester, 300);
        final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
        expect(fields.map((f) => f.controller!.text), [_rajkot, _ahmedabad]);
        expect(find.byKey(const ValueKey('parcel-route-map')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('parcel-route-done')));
        await _wait(tester, 300);
        expect(find.byKey(const ValueKey('parcel-route-map')), findsOneWidget);
        expect(server.estimates, hasLength(asked), reason: 'nothing changed: no new price');
        expect(server.directions, hasLength(1), reason: 'nor a new route');
        expect(_cta(tester, 'Book Bike').onPressed, isNotNull);

        await tester.tap(find.byKey(const ValueKey('parcel-route-change')));
        await _wait(tester, 300);
        await tester.enterText(find.byType(TextField).at(1), 'Surat');
        await _wait(tester, 800);
        await tester.tap(find.widgetWithText(ListTile, 'Surat'));
        await _wait(tester, 1000);
        expect(find.byKey(const ValueKey('parcel-route-map')), findsOneWidget, reason: 'a place chosen: the route view');
        expect(server.estimates.last['dropLat'], 21.1702);
        expect(server.directions, hasLength(2));
        expect(server.directions.last.queryParameters['destLat'], '21.1702');
        expect(find.descendant(of: find.byKey(const ValueKey('parcel-route')), matching: find.text(_surat)), findsOneWidget);
        final map = tester.widget<GoogleMap>(find.byKey(const ValueKey('parcel-route-map')));
        expect(map.markers.map((m) => m.position), contains(const LatLng(21.1702, 72.8311)));
      }, () => server.client);
      await _teardown(tester);
    });

    testWidgets('a new drop: the old bill is not shown while its price loads', (tester) async {
      // Tall enough for the whole sheet to be built at rest.
      _size(tester, const Size(412, 2400));
      final server = _Server()..bikeExtras = extras;
      await http.runWithClient(() async {
        await openWithDrop(tester, server);
        expect(find.byKey(const ValueKey('parcel-bill')), findsOneWidget, reason: 'the bill is on show');
        await tester.tap(find.byKey(const ValueKey('parcel-route-change')));
        await _wait(tester, 300);
        await tester.enterText(find.byType(TextField).at(1), 'Surat');
        await _wait(tester, 800);
        server.hold = Completer<void>();
        await tester.tap(find.widgetWithText(ListTile, 'Surat'));
        await _wait(tester, 600);
        expect(find.byKey(const ValueKey('parcel-route-map')), findsOneWidget);
        expect(find.byKey(const ValueKey('parcel-bill'), skipOffstage: false), findsNothing,
            reason: "Ahmedabad's bill must not stand for Surat");
        server.hold!.complete();
        server.hold = null;
        await _wait(tester, 600);
        expect(find.byKey(const ValueKey('parcel-bill')), findsOneWidget);
      }, () => server.client);
      await _teardown(tester);
    });

    testWidgets('back on the route view (the map arrow or the phone) returns to the fields; back again leaves', (tester) async {
      _size(tester, const Size(412, 900));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Builder(builder: (ctx) => Scaffold(body: Center(child: TextButton(
          onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => const ParcelBookingScreen())),
          child: const Text('open'),
        ))))));
        await tester.tap(find.text('open'));
        await _wait(tester, 1200);
        await _setDrop(tester);
        expect(find.byKey(const ValueKey('parcel-route-map')), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await _wait(tester, 300);
        expect(find.byType(TextField), findsNWidgets(2), reason: 'the map arrow: the fields');

        await tester.tap(find.byKey(const ValueKey('parcel-route-done')));
        await _wait(tester, 300);
        await tester.binding.handlePopRoute();
        await _wait(tester, 600);
        expect(find.byType(ParcelBookingScreen), findsOneWidget, reason: 'the phone back stays on the screen');
        expect(find.byType(TextField), findsNWidgets(2), reason: 'the phone back: the fields');

        await tester.binding.handlePopRoute();
        await _wait(tester, 600);
        expect(find.byType(ParcelBookingScreen), findsNothing, reason: 'back on the fields leaves');
        expect(find.text('open'), findsOneWidget);
      }, () => server.client);
      await _teardown(tester);
    });

    testWidgets('the big button is near-black on the light theme, the light logo blue on the dark', (tester) async {
      for (final dark in [false, true]) {
        _size(tester, const Size(412, 900));
        final server = _Server();
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const ParcelBookingScreen(), dark: dark));
          await _wait(tester, 1200);
          await _setDrop(tester);
        }, () => server.client);
        final bg = _cta(tester, 'Book Bike').style!.backgroundColor!.resolve(<WidgetState>{});
        expect(bg, dark ? AppTheme.darkPrimary : kParcelCtaColor, reason: dark ? 'dark' : 'light');
        await _teardown(tester);
      }
    });

    for (final dark in [false, true]) {
      testWidgets('320 px, Hindi, ${dark ? 'dark' : 'light'}: the whole sheet fits${dark ? ', nothing white or dark-on-dark' : ''}', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 568));
        final server = _Server()
          ..polyline = poly
          ..bikeExtras = {
            ...extras,
            'parkingLines': [{'name': 'Rajkot Junction Railway Station Main Gate Parking', 'side': 'pickup', 'fee': 20}],
            'models': ['Honda Activa 6G', 'Hero Splendor Plus', 'TVS Jupiter Classic', 'Bajaj Pulsar 150'],
            'tagline': 'Two-wheelers for small parcels and documents across the city',
          };
        final seen = <String>[];
        final o = await _overflows(() => http.runWithClient(() async {
          await tester.pumpWidget(_app(const ParcelBookingScreen(), dark: dark));
          await _wait(tester, 1200);
          await _setDrop(tester);
          final page = find.byType(ParcelBookingScreen);
          for (var i = 0; i < 8; i++) {
            seen.addAll(_texts(tester));
            if (dark) {
              // The route's pickup dot and drop square are ink-coloured on
              // purpose (white on the dark tile), as on every route block.
              final markers = [..._whiteSurfaces(find.byType(RouteDot)), ..._whiteSurfaces(find.byType(RouteSquare))];
              final white = [..._whiteSurfaces(page)];
              for (final m in markers) {
                white.remove(m);
              }
              expect(white, isEmpty, reason: 'white surfaces on the dark theme');
              expect(_darkTexts(page), isEmpty, reason: 'dark text on the dark theme');
            }
            await tester.drag(find.byKey(const ValueKey('parcel-sheet')), const Offset(0, -250), warnIfMissed: false);
            await _wait(tester, 200);
          }
        }, () => server.client));
        expect(o, isEmpty, reason: 'overflowed at 320 px');
        final all = seen.join(' | ');
        for (final t in [
          hiRide['Parcel']!, hiRide['Doorstep\nDelivery']!, hiRide['Live\ntracking']!, hiRide['OTP\nhandover']!,
          hiRide['Total bill']!, hiRide['Delivery charge']!, hiRide['Toll charges']!, hiRide['Our fleet']!,
          'पार्किंग शुल्क (Rajkot Junction Railway Station Main Gate Parking)',
          '12 किमी · 31 मिनट',
        ]) {
          expect(all.contains(t), isTrue, reason: '"$t" missing in: $all');
        }
        await _teardown(tester);
      });
    }
  });

  group('ParcelBillCard', () {
    Future<void> pump(WidgetTester tester, Map<String, dynamic> v, {int off = 0, String code = ''}) async {
      await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme,
          home: Scaffold(body: ParcelBillCard(vehicle: v, couponDiscount: off, couponCode: code))));
    }

    String text(WidgetTester tester, String key) => tester.widget<Text>(find.byKey(ValueKey(key))).data!;

    testWidgets('a coupon: its line and the total the rider pays', (tester) async {
      await pump(tester, {'fare': 95, 'toll': 5, 'parking': 20,
        'parkingLines': [{'name': 'Rajkot Junction', 'fee': 20}, {'name': 'Free Gate', 'fee': 0}]}, off: 10, code: 'GORA10');
      expect(text(tester, 'parcel-bill-total'), '₹85');
      expect(text(tester, 'parcel-bill-delivery'), '₹70');
      expect(text(tester, 'parcel-bill-coupon'), '−₹10');
      expect(find.text('Coupon (GORA10)'), findsOneWidget);
      expect(find.text('Parking charges (Rajkot Junction)'), findsOneWidget, reason: 'a free area is not named');
    });

    testWidgets('a coupon bigger than the fare comes off only down to ₹0', (tester) async {
      await pump(tester, {'fare': 60}, off: 100);
      expect(text(tester, 'parcel-bill-total'), '₹0');
      expect(text(tester, 'parcel-bill-coupon'), '−₹60');
      expect(find.text('Coupon'), findsOneWidget, reason: 'no code: the plain label');
    });

    testWidgets('no toll, no parking: one delivery line, the whole fare', (tester) async {
      await pump(tester, {'fare': 84});
      expect(text(tester, 'parcel-bill-total'), '₹84');
      expect(text(tester, 'parcel-bill-delivery'), '₹84');
      for (final k in ['parcel-bill-toll', 'parcel-bill-parking', 'parcel-bill-coupon']) {
        expect(find.byKey(ValueKey(k)), findsNothing, reason: k);
      }
    });

    testWidgets('parking with no area named: the plain label', (tester) async {
      await pump(tester, {'fare': 120, 'parking': 30});
      expect(find.text('Parking charges'), findsOneWidget);
      expect(text(tester, 'parcel-bill-delivery'), '₹90');
    });
  });

  group('live parcel', () {
    testWidgets('the rider is shown the drop OTP to share; no receiver is assumed', (tester) async {
      await live.pumpRide(tester, live.parcel(status: 'ongoing', uiPhase: 'ongoing', deliveryPhase: 'in_transit'), live.kSmall);
      expect(find.text('Share this OTP with the person receiving the parcel'), findsOneWidget);
      expect(find.text('7390'), findsOneWidget);
      await live.scrollSheetToEnd(tester);
      final all = _texts(tester).join(' | ').toLowerCase();
      expect(all.contains('receiver'), isFalse, reason: all);
      await live.teardown(tester);
    });

    testWidgets('a returned parcel with no reason does not name a receiver', (tester) async {
      await live.pumpRide(tester,
          live.parcel(status: 'ongoing', uiPhase: 'ongoing', deliveryPhase: 'returned')..remove('failReason'), live.kSmall);
      expect(find.text('Your parcel is coming back to you'), findsOneWidget);
      expect(find.text('The parcel could not be delivered.'), findsOneWidget);
      expect(find.textContaining('receiver'), findsNothing);
      await live.teardown(tester);
    });

    testWidgets('Hindi at 320 px', (tester) async {
      L10n.debugSet('hi');
      final o = await live.pumpRide(tester,
          live.parcel(status: 'ongoing', uiPhase: 'ongoing', deliveryPhase: 'in_transit'), live.kSmall, scrollSheet: true);
      expect(o, isEmpty);
      expect(find.text(hiRide['Share this OTP with the person receiving the parcel']!, skipOffstage: false), findsOneWidget);
      await live.teardown(tester);
    });
  });
}
