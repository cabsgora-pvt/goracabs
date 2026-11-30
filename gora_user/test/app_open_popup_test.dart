import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/services/update_gate.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/app_open_popup.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The admin's app-open popup (GET /banners/popup?app=user).
//
//  A  What the server sends, cleaned: the image made absolute like home's ads,
//     only web links, showEvery with 'day' (the server's default) for anything
//     unknown.
//  B  How often: 'open' once per app start, 'day' once a calendar day, 'once'
//     once ever — per popup id, in SharedPreferences (popup_seen_<id>).
//  C  On home: asked once per app start after the first ride check, shown and
//     recorded as seen at once; nothing for no popup, an error, a timeout or
//     an image that does not load; never over a booking page, a dialog,
//     another tab, a ride in progress or a backgrounded app; nothing asked
//     without a token.
//  D  The link: the button (the admin's text, else "Know more") and the
//     image open it outside the app; no link, no button.
//  E  The dialog: the image at most 70% of the screen, nothing overflowing at
//     320 px or in landscape, dark on the dark theme, Hindi for the app's own
//     words; a placeholder while the image loads; closed if it cannot draw.
//
// Every call goes to a MockClient; send-otp is never requested.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

const _link = 'https://goracabs.com/offers/diwali';

Map<String, dynamic> _popup({
  String id = 'p1',
  String title = 'Diwali offer: 20% off',
  String imageUrl = '/uploads/diwali.jpg',
  String linkUrl = _link,
  String buttonText = 'Book now',
  Object? showEvery = 'day',
}) =>
    {
      'id': id, 'title': title, 'imageUrl': imageUrl, 'linkUrl': linkUrl,
      'buttonText': buttonText, 'showEvery': showEvery,
    };

/// Canned server for home and the popup.
class PopupFakeServer {
  /// What GET /banners/popup answers.
  http.Response Function() popup = () => _json({'popup': null});

  /// When set, the popup answer waits for it (never completed = no answer).
  Completer<void>? hold;

  /// GET /rides/active's ride.
  Map<String, dynamic>? activeRide;
  final requests = <http.Request>[];

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/auth/user/send-otp')) fail('send-otp must never be called from tests');
        if (p.endsWith('/banners/popup')) {
          if (hold != null) await hold!.future;
          return popup();
        }
        if (p.endsWith('/rides/active')) return _json({'ride': activeRide});
        if (p.endsWith('/rides/user')) return _json({'rides': [], 'hasMore': false});
        if (p.endsWith('/places/reverse')) return _json({'address': 'Ratanada, Jodhpur'});
        if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
        return _json({});
      });

  List<http.Request> get popupRequests => requests.where((r) => r.url.path.endsWith('/banners/popup')).toList();
}

late PopupFakeServer server;
Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => server.client);

// ── Images that need no network ─────────────────────────────────────────────

/// Loads at once from a ready ui.Image.
class _TestImage extends ImageProvider<_TestImage> {
  _TestImage(this.image);
  final ui.Image image;
  int loads = 0;

  @override
  Future<_TestImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture<_TestImage>(this);

  @override
  ImageStreamCompleter loadImage(_TestImage key, ImageDecoderCallback decode) {
    loads++;
    return OneFrameImageStreamCompleter(SynchronousFuture<ImageInfo>(ImageInfo(image: image.clone())));
  }
}

/// Fails to load (a 404, a broken file).
class _BrokenImage extends ImageProvider<_BrokenImage> {
  @override
  Future<_BrokenImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture<_BrokenImage>(this);

  @override
  ImageStreamCompleter loadImage(_BrokenImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(Future<ImageInfo>.error(StateError('404 Not Found')));
}

/// Loads when [done] is completed (never, unless a test does).
class _PendingImage extends ImageProvider<_PendingImage> {
  final done = Completer<ImageInfo>();

  @override
  Future<_PendingImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture<_PendingImage>(this);

  @override
  ImageStreamCompleter loadImage(_PendingImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(done.future);
}

late ui.Image _portrait; // 4:5
late ui.Image _tall; // 1:4
late ui.Image _wide; // 3:1

/// The URLs the image provider was asked for.
final _imageUrls = <String>[];

/// Every popup image loads (a 4:5 picture) unless a test says otherwise.
void _imagesLoad([ui.Image? img]) {
  final provider = _TestImage(img ?? _portrait);
  AppOpenPopups.imageFor = (url) {
    _imageUrls.add(url);
    return provider;
  };
}

// ── Harness ─────────────────────────────────────────────────────────────────

/// What url_launcher was asked to open (the 'launch' arguments), and its answer.
final _launched = <Map<Object?, Object?>>[];
bool _launchResult = true;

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
          'latitude': 26.2389, 'longitude': 73.0243, 'accuracy': 5.0, 'altitude': 0.0,
          'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

Widget _app(Widget home, {ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: home),
    );

Future<void> advance(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Opens home, as the app does after the splash for a signed-in rider.
Future<void> openHome(WidgetTester tester, {Size size = const Size(400, 860), ThemeData? theme}) async {
  _size(tester, size);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  await act(() async {
    await tester.pumpWidget(_app(const HomeScreen(), theme: theme));
    await advance(tester, 1200);
  });
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
  while (tester.takeException() != null) {}
}

/// The app is closed and opened again (a new process; SharedPreferences stay).
Future<void> restart(WidgetTester tester) async {
  await teardown(tester);
  AppOpenPopups.newAppStart();
}

final _dialog = find.byKey(const ValueKey('app-open-popup'));

Future<String?> seen(String id) async => (await SharedPreferences.getInstance()).getString('popup_seen_$id');

Future<List<String>> seenKeys() async =>
    (await SharedPreferences.getInstance()).getKeys().where((k) => k.startsWith('popup_seen_')).toList();

Future<void> tapIn(WidgetTester tester, Finder f, {int ms = 600}) => act(() async {
      await tester.tap(f);
      await advance(tester, ms);
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _portrait = await createTestImage(width: 400, height: 500, cache: false);
    _tall = await createTestImage(width: 200, height: 800, cache: false);
    _wide = await createTestImage(width: 900, height: 300, cache: false);
  });

  setUp(() {
    server = PopupFakeServer();
    _imageUrls.clear();
    _launched.clear();
    _launchResult = true;
    imageCache.clear();
    imageCache.clearLiveImages();
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    AppOpenPopups.now = () => DateTime(2026, 11, 30, 9, 15);
    _imagesLoad();
    _gpsOn();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      if (call.method == 'launch') _launched.add(Map<Object?, Object?>.from(call.arguments as Map));
      return _launchResult;
    });
  });

  // ── A ──────────────────────────────────────────────────────────────────────
  group('A · what the server sends', () {
    test('a full popup: the image made absolute, the link and the texts', () {
      final p = AppOpenPopup.fromJson(_popup(title: '  Diwali offer ', buttonText: ' Book now '))!;
      expect(p.id, 'p1');
      expect(p.imageUrl, 'https://goracabs.com/uploads/diwali.jpg');
      expect(p.link, Uri.parse(_link));
      expect((p.title, p.buttonText, p.buttonLabel), ('Diwali offer', 'Book now', 'Book now'));
      expect(p.showEvery, PopupFrequency.day);
    });

    test('image paths are built the way home builds its ads', () {
      expect(AppOpenPopup.imageUrlFrom('https://cdn.example.com/a.png'), 'https://cdn.example.com/a.png');
      expect(AppOpenPopup.imageUrlFrom('/uploads/x.jpg'), 'https://goracabs.com/uploads/x.jpg');
      expect(AppOpenPopup.imageUrlFrom('uploads/x.jpg'), 'https://goracabs.com/uploads/x.jpg');
      expect(AppOpenPopup.imageUrlFrom('  '), '');
    });

    test('not a popup: null, a list, no id, no image', () {
      expect(AppOpenPopup.fromJson(null), isNull);
      expect(AppOpenPopup.fromJson('popup'), isNull);
      expect(AppOpenPopup.fromJson([_popup()]), isNull);
      expect(AppOpenPopup.fromJson(<String, dynamic>{}), isNull);
      expect(AppOpenPopup.fromJson({..._popup(), 'id': null}), isNull);
      expect(AppOpenPopup.fromJson(_popup(id: ' ')), isNull);
      expect(AppOpenPopup.fromJson(_popup(imageUrl: '')), isNull);
      expect(AppOpenPopup.fromJson({..._popup(), 'imageUrl': null}), isNull);
    });

    test('only web links open: an app path, javascript:, mailto: and ftp: do not', () {
      for (final bad in ['', '   ', '/offers', 'offers', 'javascript:alert(1)', 'mailto:a@b.in', 'ftp://goracabs.com/x',
        'https://', 'tel:100']) {
        expect(AppOpenPopup.linkFrom(bad), isNull, reason: bad);
        expect(AppOpenPopup.fromJson(_popup(linkUrl: bad))!.link, isNull, reason: bad);
      }
      expect(AppOpenPopup.linkFrom(null), isNull);
      expect(AppOpenPopup.linkFrom('http://goracabs.com/a'), Uri.parse('http://goracabs.com/a'));
      expect(AppOpenPopup.linkFrom(' HTTPS://Goracabs.com/p?q=1 '), Uri.parse('HTTPS://Goracabs.com/p?q=1'));
    });

    test('showEvery: open / day / once, and day for anything else', () {
      expect(PopupFrequency.parse('open'), PopupFrequency.open);
      expect(PopupFrequency.parse('day'), PopupFrequency.day);
      expect(PopupFrequency.parse('once'), PopupFrequency.once);
      expect(PopupFrequency.parse(' ONCE '), PopupFrequency.once);
      for (final other in [null, '', 'weekly', 3, true]) {
        expect(PopupFrequency.parse(other), PopupFrequency.day, reason: '$other');
      }
    });

    test('the button: the admin\'s text as typed, else "Know more" in the app\'s language', () {
      final typed = AppOpenPopup.fromJson(_popup(buttonText: 'Book now'))!;
      final empty = AppOpenPopup.fromJson(_popup(buttonText: ''))!;
      expect(empty.buttonLabel, 'Know more');
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      expect(empty.buttonLabel, 'और जानें');
      expect(hiStrings['Know more'], 'और जानें');
      expect(typed.buttonLabel, 'Book now', reason: 'the admin\'s words are not translated');
    });
  });

  // ── B ──────────────────────────────────────────────────────────────────────
  group('B · how often (per popup id, in SharedPreferences)', () {
    late SharedPreferences prefs;
    var now = DateTime(2026, 11, 30, 9, 15);
    AppOpenPopup popup(String every, [String id = 'p1']) =>
        AppOpenPopup.fromJson(_popup(id: id, showEvery: every))!;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      now = DateTime(2026, 11, 30, 9, 15);
      AppOpenPopups.now = () => now;
    });

    test("'open': every app start, but once within one", () async {
      final p = popup('open');
      expect(AppOpenPopups.isDue(p, prefs), isTrue);
      await AppOpenPopups.markSeen(p, prefs);
      expect(AppOpenPopups.isDue(p, prefs), isFalse, reason: 'not twice in one start');
      AppOpenPopups.newAppStart();
      expect(AppOpenPopups.isDue(p, prefs), isTrue, reason: 'the next start, the same day');
      await AppOpenPopups.markSeen(p, prefs);
      AppOpenPopups.newAppStart();
      now = now.add(const Duration(minutes: 5));
      expect(AppOpenPopups.isDue(p, prefs), isTrue);
    });

    test("'day': once a calendar day — not again today, again just after midnight", () async {
      final p = popup('day');
      expect(AppOpenPopups.isDue(p, prefs), isTrue);
      await AppOpenPopups.markSeen(p, prefs);
      expect(prefs.getString('popup_seen_p1'), '2026-11-30');
      AppOpenPopups.newAppStart();
      now = DateTime(2026, 11, 30, 23, 59);
      expect(AppOpenPopups.isDue(p, prefs), isFalse, reason: 'a later start the same day');
      now = DateTime(2026, 12, 1, 0, 1);
      expect(AppOpenPopups.isDue(p, prefs), isTrue, reason: 'the next calendar day');
      await AppOpenPopups.markSeen(p, prefs);
      expect(prefs.getString('popup_seen_p1'), '2026-12-01');
      AppOpenPopups.newAppStart();
      expect(AppOpenPopups.isDue(p, prefs), isFalse);
      now = DateTime(2027, 12, 1, 10);
      expect(AppOpenPopups.isDue(p, prefs), isTrue, reason: 'the same date a year on is another day');
    });

    test("'once': once ever, whatever the day or the start", () async {
      final p = popup('once');
      expect(AppOpenPopups.isDue(p, prefs), isTrue);
      await AppOpenPopups.markSeen(p, prefs);
      expect(prefs.getString('popup_seen_p1'), 'once');
      for (final later in [DateTime(2026, 11, 30, 18), DateTime(2026, 12, 1), DateTime(2027, 6, 1)]) {
        AppOpenPopups.newAppStart();
        now = later;
        expect(AppOpenPopups.isDue(p, prefs), isFalse, reason: '$later');
      }
    });

    test('each popup id is counted on its own', () async {
      await AppOpenPopups.markSeen(popup('once', 'a'), prefs);
      await AppOpenPopups.markSeen(popup('day', 'b'), prefs);
      AppOpenPopups.newAppStart();
      expect(AppOpenPopups.isDue(popup('once', 'a'), prefs), isFalse);
      expect(AppOpenPopups.isDue(popup('day', 'b'), prefs), isFalse);
      expect(AppOpenPopups.isDue(popup('once', 'c'), prefs), isTrue, reason: 'a new popup is due');
      expect(AppOpenPopups.isDue(popup('day', 'd'), prefs), isTrue);
    });

    test('the admin changing showEvery: seen under "every open" counts for "once"; "once" → "day" shows daily', () async {
      await AppOpenPopups.markSeen(popup('open'), prefs);
      AppOpenPopups.newAppStart();
      expect(AppOpenPopups.isDue(popup('once'), prefs), isFalse);
      expect(AppOpenPopups.isDue(popup('day'), prefs), isFalse, reason: 'already shown today');

      await AppOpenPopups.markSeen(popup('once', 'x'), prefs);
      AppOpenPopups.newAppStart();
      expect(AppOpenPopups.isDue(popup('day', 'x'), prefs), isTrue);
    });
  });

  // ── C ──────────────────────────────────────────────────────────────────────
  group('C · on the home screen', () {
    testWidgets('shown on home after the ride check, recorded as seen at once, closed with X', (tester) async {
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);

      expect(_dialog, findsOneWidget);
      expect(find.text('Diwali offer: 20% off'), findsOneWidget);
      expect(find.text('Book now'), findsOneWidget);
      expect(find.byKey(const ValueKey('app-popup-image')), findsOneWidget);
      expect(_imageUrls, ['https://goracabs.com/uploads/diwali.jpg']);

      final req = server.popupRequests.single;
      expect(req.url.queryParameters, {'app': 'user'});
      expect(req.method, 'GET');
      expect(req.headers['Authorization'], 'Bearer t');
      // Asked once home knows there is no ride in progress.
      final paths = server.requests.map((r) => r.url.path).toList();
      expect(paths.indexWhere((p) => p.endsWith('/rides/active')),
          lessThan(paths.indexWhere((p) => p.endsWith('/banners/popup'))));

      // Seen the moment it is shown, not only when closed.
      expect(await seen('p1'), '2026-11-30');

      await tapIn(tester, find.byKey(const ValueKey('app-popup-close')));
      expect(_dialog, findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(_launched, isEmpty, reason: 'closing opens nothing');

      // Home made again in the same app start (a language change does that):
      // not asked again, not shown again.
      await act(() async {
        await tester.pumpWidget(_app(const HomeScreen(key: ValueKey('again'))));
        await advance(tester, 1200);
      });
      expect(server.popupRequests, hasLength(1));
      expect(_dialog, findsNothing);
      await teardown(tester);
    });

    testWidgets('tapping outside closes it too', (tester) async {
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      expect(_dialog, findsOneWidget);
      // The barrier, away from the card.
      await act(() async {
        await tester.tapAt(const Offset(6, 6));
        await advance(tester, 400);
      });
      expect(_dialog, findsNothing);
      await teardown(tester);
    });

    testWidgets("'day' across app starts: once today, not again today, again tomorrow", (tester) async {
      var now = DateTime(2026, 11, 30, 9, 15);
      AppOpenPopups.now = () => now;
      server.popup = () => _json({'popup': _popup(showEvery: 'day')});
      await openHome(tester);
      expect(_dialog, findsOneWidget);

      await restart(tester);
      now = DateTime(2026, 11, 30, 21, 40);
      await openHome(tester);
      expect(server.popupRequests, hasLength(2), reason: 'asked on every start');
      expect(_dialog, findsNothing, reason: 'already shown today');

      await restart(tester);
      now = DateTime(2026, 12, 1, 7, 0);
      await openHome(tester);
      expect(_dialog, findsOneWidget, reason: 'a new day');
      expect(await seen('p1'), '2026-12-01');
      await teardown(tester);
    });

    testWidgets("'once': the first start only", (tester) async {
      var now = DateTime(2026, 11, 30, 9, 15);
      AppOpenPopups.now = () => now;
      server.popup = () => _json({'popup': _popup(showEvery: 'once')});
      await openHome(tester);
      expect(_dialog, findsOneWidget);
      expect(await seen('p1'), 'once');
      for (final later in [DateTime(2026, 11, 30, 10), DateTime(2026, 12, 2), DateTime(2027, 3, 1)]) {
        await restart(tester);
        now = later;
        await openHome(tester);
        expect(_dialog, findsNothing, reason: '$later');
      }
      // A different popup from the admin is new.
      await restart(tester);
      server.popup = () => _json({'popup': _popup(id: 'p2', showEvery: 'once')});
      await openHome(tester);
      expect(_dialog, findsOneWidget);
      await teardown(tester);
    });

    testWidgets("'open': every app start, the same day too", (tester) async {
      server.popup = () => _json({'popup': _popup(showEvery: 'open')});
      for (var start = 0; start < 3; start++) {
        if (start > 0) await restart(tester);
        await openHome(tester);
        expect(_dialog, findsOneWidget, reason: 'start ${start + 1}');
      }
      await teardown(tester);
    });

    final nothing = <String, http.Response Function()>{
      'popup: null': () => _json({'popup': null}),
      'an empty answer': () => _json({}),
      'a 404 (an older server)': () => _json({'error': 'Not found'}, 404),
      'a 429': () => _json({'popup': null, 'error': 'Too many requests', 'code': 'RATE_LIMITED'}, 429),
      'a 502 HTML page': () => http.Response('<html><body>Bad Gateway</body></html>', 502),
      'a 500 with a popup in it': () => _json({'popup': _popup(), 'error': 'Server error'}, 500),
      'not JSON': () => http.Response('popup', 200),
      'a popup without an image': () => _json({'popup': _popup(imageUrl: '')}),
      'a popup without an id': () => _json({'popup': {..._popup(), 'id': ''}}),
      'popup is not an object': () => _json({'popup': 'p1'}),
    };
    for (final MapEntry(key: name, value: answer) in nothing.entries) {
      testWidgets('nothing shown for $name', (tester) async {
        server.popup = answer;
        await openHome(tester);
        expect(server.popupRequests, hasLength(1));
        expect(_dialog, findsNothing);
        expect(await seenKeys(), isEmpty);
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
        await teardown(tester);
      });
    }

    testWidgets('nothing when the server answers late (after 10 s) — not sprung on the rider later', (tester) async {
      server.hold = Completer<void>();
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await advance(tester, AppOpenPopups.fetchTimeout.inMilliseconds + 500);
      expect(_dialog, findsNothing);
      expect(find.text('Where to?'), findsOneWidget, reason: 'home carries on meanwhile');
      // The answer arrives at ~12 s, inside the API's own 20 s limit.
      await act(() async {
        server.hold!.complete();
        await advance(tester, 1500);
      });
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);
      await teardown(tester);
    });

    testWidgets('nothing when the server never answers', (tester) async {
      server.hold = Completer<void>(); // never completed
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await advance(tester, 21000); // past the API's 20 s limit
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);
      await teardown(tester);
    });

    testWidgets('nothing when the image fails to load from the server (the real NetworkImage)', (tester) async {
      // The default image loader: flutter_test answers every image request
      // with HTTP 400, as a missing file would.
      AppOpenPopups.reset();
      AppOpenPopups.now = () => DateTime(2026, 11, 30, 9, 15);
      final real = AppOpenPopups.imageFor;
      expect(real('https://goracabs.com/uploads/a.jpg'), isA<NetworkImage>());
      // The real loader, watched: it reports the failure (it is not merely
      // still loading).
      final failures = <Object>[];
      AppOpenPopups.imageFor = (url) {
        final img = real(url);
        img.resolve(ImageConfiguration.empty).addListener(
            ImageStreamListener((info, _) => info.dispose(), onError: (e, _) => failures.add(e)));
        return img;
      };
      server.popup = () => _json({'popup': _popup(showEvery: 'once')});
      await openHome(tester);
      await advance(tester, 1000);
      expect(server.popupRequests, hasLength(1));
      expect(failures.single, isA<NetworkImageLoadException>());
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty, reason: 'not shown, so still due next start');
      expect(tester.takeException(), isNull);
      await teardown(tester);
    });

    testWidgets('nothing when the image is broken, or still loading after 10 s', (tester) async {
      server.popup = () => _json({'popup': _popup()});
      AppOpenPopups.imageFor = (_) => _BrokenImage();
      await openHome(tester);
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);

      // An image that only arrives after 10 s is dropped, not shown late.
      await restart(tester);
      final slow = _PendingImage();
      AppOpenPopups.imageFor = (_) => slow;
      await openHome(tester);
      await advance(tester, AppOpenPopups.imageTimeout.inMilliseconds + 500);
      expect(_dialog, findsNothing);
      await act(() async {
        slow.done.complete(ImageInfo(image: _portrait.clone()));
        await advance(tester, 800);
      });
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);

      // The next start, with an image that loads, shows it.
      await restart(tester);
      _imagesLoad();
      await openHome(tester);
      expect(_dialog, findsOneWidget);
      await teardown(tester);
    });

    testWidgets('not over a booking page opened meanwhile — and still due next start', (tester) async {
      server.hold = Completer<void>();
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      expect(server.popupRequests, hasLength(1), reason: 'asked, not answered yet');
      await tapIn(tester, find.text('Where to?'), ms: 1000);
      expect(find.byType(TaxiBookingScreen), findsOneWidget);

      await act(() async {
        server.hold!.complete();
        await advance(tester, 800);
      });
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);

      // Back on home: dropped for this start, not sprung on the rider later.
      await act(() async {
        Navigator.of(tester.element(find.byType(TaxiBookingScreen))).pop();
        await advance(tester, 800);
      });
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(_dialog, findsNothing);

      server.hold = null;
      await restart(tester);
      await openHome(tester);
      expect(_dialog, findsOneWidget);
      await teardown(tester);
    });

    testWidgets('not over another dialog', (tester) async {
      server.hold = Completer<void>();
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await act(() async {
        showDialog<void>(
            context: tester.element(find.byType(HomeScreen)),
            builder: (_) => const AlertDialog(content: Text('Rate your last ride')));
        await advance(tester, 400);
        server.hold!.complete();
        await advance(tester, 800);
      });
      expect(find.text('Rate your last ride'), findsOneWidget);
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);
      await teardown(tester);
    });

    testWidgets('not on the Trips or Profile tab', (tester) async {
      server.hold = Completer<void>();
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await tapIn(tester, find.byIcon(Icons.receipt_long_rounded));
      await act(() async {
        server.hold!.complete();
        await advance(tester, 800);
      });
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);
      await teardown(tester);
    });

    testWidgets('not while a ride is in progress', (tester) async {
      server.activeRide = {
        '_id': 'r-live', 'status': 'ongoing', 'service': 'taxi', 'vehicleType': 'Bike',
        'pickupAddress': 'Ratanada, Jodhpur', 'dropAddress': 'Sardarpura, Jodhpur',
      };
      // Home would open the ride screen over itself; this test stays on home
      // (as when the rider has come back from it) to see the popup stay away.
      ActiveRideScreen.open.add('r-live');
      addTearDown(() => ActiveRideScreen.open.remove('r-live'));
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      expect(find.text('Trip in progress'), findsOneWidget);
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);
      await teardown(tester);
    });

    testWidgets('not while the app is in the background, nor under a required update', (tester) async {
      server.hold = Completer<void>();
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await act(() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        server.hold!.complete();
        await advance(tester, 800);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await advance(tester, 400);
      });
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);

      await restart(tester);
      server.hold = null;
      UpdateGate.apply(const AppVersionPolicy(minVersion: '99.0.0'));
      await openHome(tester);
      expect(_dialog, findsNothing);
      expect(await seenKeys(), isEmpty);
      await teardown(tester);
    });

    testWidgets('not asked for without a signed-in rider', (tester) async {
      SharedPreferences.setMockInitialValues({});
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      expect(server.popupRequests, isEmpty);
      expect(_dialog, findsNothing);
      await teardown(tester);
    });

    test('only home asks for it (not the splash, login, signup or onboarding)', () {
      final callers = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart') && f.readAsStringSync().contains('AppOpenPopups.maybeShow('))
          .map((f) => f.path.replaceAll(r'\', '/'))
          .toList();
      expect(callers, ['lib/screens/home_screen.dart']);
    });
  });

  // ── D ──────────────────────────────────────────────────────────────────────
  group('D · the link', () {
    testWidgets('the button opens the link outside the app and closes the popup', (tester) async {
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await tapIn(tester, find.byKey(const ValueKey('app-popup-button')));
      expect(_launched, hasLength(1));
      expect(_launched.single['url'], _link);
      expect(_launched.single['useWebView'], isFalse, reason: 'external, not an in-app web view');
      expect(_launched.single['useSafariVC'], isFalse);
      expect(_dialog, findsNothing);
      await teardown(tester);
    });

    testWidgets('tapping the image does the same', (tester) async {
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await tapIn(tester, find.byKey(const ValueKey('app-popup-image')));
      expect(_launched.map((a) => a['url']), [_link]);
      expect(_dialog, findsNothing);
      await teardown(tester);
    });

    testWidgets('"Know more" when the admin left the button text empty', (tester) async {
      server.popup = () => _json({'popup': _popup(buttonText: '')});
      await openHome(tester);
      expect(find.text('Know more'), findsOneWidget);
      await tapIn(tester, find.text('Know more'));
      expect(_launched.map((a) => a['url']), [_link]);
      await teardown(tester);
    });

    for (final noLink in ['', '/offers']) {
      testWidgets('no web link ("$noLink"): no button, the image opens nothing', (tester) async {
        server.popup = () => _json({'popup': _popup(linkUrl: noLink)});
        await openHome(tester);
        expect(_dialog, findsOneWidget);
        expect(find.byKey(const ValueKey('app-popup-button')), findsNothing);
        expect(find.text('Book now'), findsNothing);
        expect(find.byKey(const ValueKey('app-popup-image-tap')), findsNothing);
        await tapIn(tester, find.byKey(const ValueKey('app-popup-image')));
        expect(_launched, isEmpty);
        expect(_dialog, findsOneWidget, reason: 'only X (or outside) closes it');
        await teardown(tester);
      });
    }

    testWidgets('a link the phone cannot open says so', (tester) async {
      _launchResult = false;
      server.popup = () => _json({'popup': _popup()});
      await openHome(tester);
      await tapIn(tester, find.byKey(const ValueKey('app-popup-button')));
      expect(_launched, hasLength(1));
      expect(find.text('Could not open the page'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('no title: just the image, the X and the button', (tester) async {
      server.popup = () => _json({'popup': _popup(title: '')});
      await openHome(tester);
      expect(_dialog, findsOneWidget);
      expect(find.byKey(const ValueKey('app-popup-title')), findsNothing);
      expect(find.byKey(const ValueKey('app-popup-close')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-popup-button')), findsOneWidget);
      await teardown(tester);
    });
  });

  // ── E ──────────────────────────────────────────────────────────────────────
  group('E · the dialog: size, dark mode, Hindi, loading', () {
    const longTitle = 'Diwali Dhamaka: 20% off every ride this week, plus free cancellations and double '
        'referral rewards for everyone in Jodhpur';
    final popupLong = AppOpenPopup.fromJson(_popup(title: longTitle, buttonText: 'Book your Diwali ride now!!!'))!;

    /// Shows [popup] over a plain page; returns the overflow errors.
    Future<List<String>> show(WidgetTester tester, AppOpenPopup popup,
        {required ImageProvider image, double? aspect, Size size = const Size(320, 568), ThemeData? theme}) async {
      _size(tester, size);
      final errors = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (d) => errors.add(d.exceptionAsString().split('\n').first);
      addTearDown(() => FlutterError.onError = previous);
      await tester.pumpWidget(MaterialApp(
        theme: theme ?? AppTheme.lightTheme,
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Center(
              child: TextButton(
                onPressed: () => showAppOpenPopup(ctx, popup, image: image, aspectRatio: aspect),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      FlutterError.onError = previous;
      return errors;
    }

    for (final size in const [Size(320, 568), Size(360, 640), Size(412, 915), Size(640, 360)]) {
      for (final (name, img) in [('4:5', () => _portrait), ('1:4 tall', () => _tall), ('3:1 wide', () => _wide)]) {
        testWidgets('${size.width.toInt()}×${size.height.toInt()}, $name image, long title and button: '
            'fits, image ≤ 70% of the height', (tester) async {
          final image = img();
          final errors = await show(tester, popupLong,
              image: _TestImage(image), aspect: image.width / image.height, size: size);
          expect(errors, isEmpty);
          expect(_dialog, findsOneWidget);
          final box = tester.getRect(find.byKey(const ValueKey('app-popup-image-box')));
          expect(box.height, lessThanOrEqualTo(size.height * 0.7 + 0.5));
          expect(box.height, greaterThan(60), reason: 'the image is still a real size');
          final dialog = tester.getRect(find.descendant(of: _dialog, matching: find.byType(Material)).first);
          expect(Offset.zero & size, _contains(dialog));
          // The card hugs its content: no empty band above the image (only
          // the card's 10 px padding), whatever room the screen has.
          expect(box.top - dialog.top, lessThanOrEqualTo(12), reason: 'no empty space above the image');
          final last = tester.getRect(find.byKey(const ValueKey('app-popup-button')));
          expect(dialog.bottom - last.bottom, lessThanOrEqualTo(16), reason: 'no empty space under the button');
          expect(find.byKey(const ValueKey('app-popup-close')), findsOneWidget);
          expect(tester.getRect(find.byKey(const ValueKey('app-popup-close'))).overlaps(box), isTrue,
              reason: 'the X sits on the image');
          // The whole picture, at its own shape (bar the narrowest, padded out).
          final ratio = box.width / box.height;
          if (box.width > 121) expect(ratio, closeTo(image.width / image.height, 0.02));
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }

    testWidgets('dark theme: a dark card, light text, no light panels', (tester) async {
      final errors = await show(tester, popupLong,
          image: _TestImage(_portrait), aspect: 0.8, theme: AppTheme.darkTheme);
      expect(errors, isEmpty);
      final card = tester.widget<Material>(find.descendant(of: _dialog, matching: find.byType(Material)).first);
      expect(card.color, AppTheme.darkTheme.cardColor);
      expect(card.color!.computeLuminance(), lessThan(0.2));
      final title = tester.widget<Text>(find.byKey(const ValueKey('app-popup-title')));
      expect(title.style!.color!.computeLuminance(), greaterThan(0.8));
      final light = <String>[];
      for (final e in find.descendant(of: _dialog, matching: find.byType(Material)).evaluate()) {
        final m = e.widget as Material;
        if (m.type == MaterialType.button || m.type == MaterialType.transparency) continue;
        final c = m.color;
        if (c != null && c.a > 0.5 && c.computeLuminance() > 0.8) light.add('$c');
      }
      expect(light, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('light theme: the card is the app\'s light surface', (tester) async {
      await show(tester, popupLong, image: _TestImage(_portrait), aspect: 0.8);
      final card = tester.widget<Material>(find.descendant(of: _dialog, matching: find.byType(Material)).first);
      expect(card.color, AppTheme.lightTheme.cardColor);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('Hindi on home at 320 px, dark: "और जानें", a Hindi close label, the admin\'s title as typed',
        (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      server.popup = () => _json({'popup': _popup(title: longTitle, buttonText: '')});
      final errors = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (d) {
        final s = d.exceptionAsString();
        if (s.contains('overflowed')) {
          errors.add(s.split('\n').first);
        } else {
          previous?.call(d);
        }
      };
      try {
        await openHome(tester, size: const Size(320, 568), theme: AppTheme.darkTheme);
        expect(_dialog, findsOneWidget);
        expect(find.text('और जानें'), findsOneWidget);
        expect(find.text('Know more'), findsNothing);
        expect(find.byTooltip('बंद करें'), findsOneWidget);
        expect(find.text(longTitle), findsOneWidget, reason: 'the admin\'s words are shown as typed');
      } finally {
        FlutterError.onError = previous;
      }
      expect(errors, isEmpty);
      await teardown(tester);
    });

    testWidgets('a placeholder while the image is still loading', (tester) async {
      final errors = await show(tester, popupLong, image: _PendingImage());
      expect(errors, isEmpty);
      expect(find.byKey(const ValueKey('app-popup-placeholder')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const ValueKey('app-popup-close')), findsOneWidget, reason: 'it can still be closed');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('closed if the image cannot be drawn after all', (tester) async {
      await show(tester, popupLong, image: _BrokenImage());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_dialog, findsNothing);
      expect(find.text('open'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the loaded image is drawn at once, with no placeholder', (tester) async {
      final provider = _TestImage(_portrait);
      double? aspect;
      _size(tester, const Size(360, 640));
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (ctx) {
        return TextButton(
          onPressed: () async {
            aspect = await AppOpenPopups.preload(provider, createLocalImageConfiguration(ctx));
            if (ctx.mounted) showAppOpenPopup(ctx, popupLong, image: provider, aspectRatio: aspect);
          },
          child: const Text('open'),
        );
      })));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(aspect, closeTo(0.8, 0.001));
      expect(provider.loads, 1, reason: 'loaded once, then drawn from the cache');
      expect(find.byKey(const ValueKey('app-popup-placeholder')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

Matcher _contains(Rect inner) => predicate<Rect>(
    (outer) =>
        inner.left >= outer.left - 0.5 &&
        inner.top >= outer.top - 0.5 &&
        inner.right <= outer.right + 0.5 &&
        inner.bottom <= outer.bottom + 0.5,
    'contains $inner');
