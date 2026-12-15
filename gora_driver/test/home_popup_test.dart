import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/config/app_config.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/logic/home_popup.dart';
import 'package:gora_driver/features/home/logic/home_sounds.dart';
import 'package:gora_driver/features/home/logic/screen_awake.dart';
import 'package:gora_driver/features/home/pages/home_page.dart';
import 'package:gora_driver/features/home/widgets/home_popup.dart';
import 'package:gora_driver/features/ride/logic/dismissed_requests.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/l10n/hi_home.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/app_update.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/online_seen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The admin's app-open popup (GET /api/banners/popup?app=driver): shown once
// per app start over home when due ('open' / 'day' / 'once'), never over a
// ride, a request, another screen or dialog; closes when a request arrives;
// the link opens outside the app; nothing at all on any failure.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> get _popupCalls => _calls.where((r) => _is(r, 'GET', '/banners/popup')).toList();

// Per-test server state.
late Map<String, dynamic> _profile;
late Future<http.Response> Function() _popupReply;
late Object? _activeRide;
late List<Map<String, dynamic>> _pending;

Map<String, dynamic> _popup({
  String id = 'p1',
  String title = 'Diwali bonus: ₹500 extra',
  String imageUrl = '/uploads/banners/diwali.jpg',
  String linkUrl = 'https://goracabs.com/offers/diwali',
  String buttonText = 'See the offer',
  String showEvery = 'day',
}) =>
    {'id': id, 'title': title, 'imageUrl': imageUrl, 'linkUrl': linkUrl, 'buttonText': buttonText, 'showEvery': showEvery};

void _serve(Map<String, dynamic>? popup) => _popupReply = () async => _json({'popup': popup});

http.Response _base(http.Request req) {
  final p = req.url.path;
  if (p.endsWith('/banners/popup')) throw StateError('served by _popupReply');
  if (p.endsWith('/auth/driver/profile')) return _json({'driver': _profile});
  if (p.endsWith('/auth/driver/wallet')) return _json({'balance': 500, 'transactions': []});
  if (p.endsWith('/rides/driver/summary')) return _json({'today': 0, 'week': 0, 'todayRides': 0, 'totalRides': 0, 'todayDistance': 0});
  if (p.endsWith('/rides/driver/active')) return _json({'ride': _activeRide});
  if (p.endsWith('/rides/driver/pending')) return _json({'rides': _pending});
  if (p.endsWith('/rides/driver/history')) return _json({'rides': [], 'hasMore': false});
  if (p.endsWith('/auth/driver/zone-map')) return _json({'zone': null, 'neighbours': [], 'refreshSec': 180});
  if (p.endsWith('/auth/driver/peak-areas')) return _json({'window': 'none', 'cells': [], 'cellM': 500});
  if (p.endsWith('/driver-config')) return _json({'walletBlockEnabled': true, 'maxNegativeWallet': 500});
  if (_is(req, 'POST', '/auth/driver/online')) {
    return _json({'success': true, 'isOnline': (jsonDecode(req.body) as Map)['isOnline'] == true});
  }
  return _json({});
}

MockClient get _client => MockClient((req) async {
      _calls.add(req);
      if (req.url.path.endsWith('/banners/popup')) return _popupReply();
      return _base(req);
    });
Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => _client);

Map<String, dynamic> _request(String id) => {
      'id': id, 'service': 'taxi', 'riderName': 'Rahul Mehta', 'riderPhone': '9999999999', 'vehicleType': 'Cab',
      'pickupAddress': 'Law Garden, Ellisbridge, Ahmedabad', 'dropAddress': 'Prahlad Nagar, Ahmedabad',
      'pickupLat': 23.0266, 'pickupLng': 72.5609, 'dropLat': 23.0120, 'dropLng': 72.5108,
      'fare': 185, 'totalFare': 185, 'distance': 6.2, 'duration': 18, 'paymentMode': 'cash', 'status': 'pending',
      'offeredToMe': true, 'pickupDistance': 1.2, 'pickupEtaMin': 4, 'stops': [],
      'offerExpiresAt': DateTime.now().add(const Duration(seconds: 25)).toUtc().toIso8601String(),
    };

// ── test images ──────────────────────────────────────────────────────────────
late ui.Image _wide; // 800 × 400
late ui.Image _tall; // 300 × 1500

/// An image that loads at once ([image]), fails ([image] null), or never
/// arrives ([never]).
class _TestImage extends ImageProvider<_TestImage> {
  final ui.Image? image;
  final bool never;
  const _TestImage({this.image, this.never = false});

  @override
  Future<_TestImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_TestImage key, ImageDecoderCallback decode) {
    if (never) return OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
    final img = image;
    if (img == null) return OneFrameImageStreamCompleter(Future<ImageInfo>.error(StateError('HTTP 404')));
    return OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: img.clone())));
  }
}

final _loaded = <String>[];
ImageProvider Function(String url) _images(ui.Image? image) => (url) {
      _loaded.add(url);
      return _TestImage(image: image);
    };

final _opened = <Uri>[];
var _openResult = true;
final _today = DateTime(2026, 11, 30, 10, 30);

// ── harness ──────────────────────────────────────────────────────────────────
void _size(WidgetTester tester, [Size size = const Size(420, 900)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  while (tester.takeException() != null) {}
}

final _nav = GlobalKey<NavigatorState>();

Widget _app(Widget home, {ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(navigatorKey: _nav, theme: theme ?? AppTheme.light, routes: {...AppRoutes.routes}, home: home),
      ),
    );

/// Home opened (as after the splash), and long enough for a due popup to show.
Future<void> _home(WidgetTester tester, {ThemeData? theme, int ms = 2600}) async {
  await tester.pumpWidget(_app(const HomePage(), theme: theme));
  await _pumpFor(tester, ms);
}

final _popupFinder = find.byKey(const ValueKey('home_popup'), skipOffstage: false);

Future<SharedPreferences> _prefs(WidgetTester tester) async => (await tester.runAsync(SharedPreferences.getInstance))!;

void main() {
  setUpAll(() async {
    _wide = await createTestImage(width: 800, height: 400);
    _tall = await createTestImage(width: 300, height: 1500);
  });

  setUp(() {
    _calls.clear();
    _loaded.clear();
    _opened.clear();
    _openResult = true;
    L10n.debugSet('en');
    AppColors.dark = false;
    _profile = {'_id': 'd1', 'name': 'Suresh', 'status': 'approved', 'zoneName': 'Surat', 'rating': 4.8};
    _activeRide = null;
    _pending = [];
    _serve(_popup());
    DismissedRequests.clear();
    RideShell.debugSetOpen(0);
    IncomingRequestsPage.debugSetOpen(0);
    AppUpdate.notice.value = const UpdateNotice(UpdateLevel.none);
    HomePopup.imageFor = _images(_wide);
    HomePopup.openLink = (uri) async {
      _opened.add(uri);
      return _openResult;
    };
    HomePopup.now = () => _today;
    SharedPreferences.setMockInitialValues({'driver_token': 't', 'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (c) async {
      switch (c.method) {
        case 'isLocationServiceEnabled':
          return false;
        case 'checkPermission':
        case 'requestPermission':
          return 3;
      }
      return null;
    });
    for (final ch in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global', 'flutter_tts', 'gora/device']) {
      m.setMockMethodCallHandler(MethodChannel(ch), (c) async => null);
    }
    m.setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'),
        (c) async => throw PlatformException(code: 'unavailable'));
    RideAlertService.startImpl = () async => true;
    RideAlertService.stopImpl = () async {};
    HomeSounds.playImpl = (a) async {};
    ScreenAwake.reset();
    ScreenAwake.setImpl = (on) async {};
  });

  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    RideShell.debugSetOpen(0);
    IncomingRequestsPage.debugSetOpen(0);
    AppUpdate.notice.value = const UpdateNotice(UpdateLevel.none);
    imageCache.clear();
  });

  // ══ The reply ═════════════════════════════════════════════════════════════
  group('reply', () {
    test('a popup: server path made absolute, web link kept, showEvery read', () {
      final ad = HomePopupAd.fromResponse({'popup': _popup(showEvery: 'once')})!;
      expect(ad.id, 'p1');
      expect(ad.title, 'Diwali bonus: ₹500 extra');
      expect(ad.imageUrl, '${AppConfig.serverBaseUrl}/uploads/banners/diwali.jpg');
      expect(ad.linkUrl, 'https://goracabs.com/offers/diwali');
      expect(ad.hasLink, isTrue);
      expect(ad.buttonText, 'See the offer');
      expect(ad.every, PopupEvery.once);
    });

    test('nothing to show: null, an error, no id, no image, not a map', () {
      expect(HomePopupAd.fromResponse(null), isNull);
      expect(HomePopupAd.fromResponse({}), isNull);
      expect(HomePopupAd.fromResponse({'popup': null}), isNull);
      expect(HomePopupAd.fromResponse({'popup': 'x'}), isNull);
      expect(HomePopupAd.fromResponse({'popup': _popup(), 'error': 'Too many requests'}), isNull);
      expect(HomePopupAd.fromResponse({'popup': {..._popup(), 'id': ''}}), isNull);
      expect(HomePopupAd.fromResponse({'popup': {..._popup(), 'id': null}}), isNull);
      expect(HomePopupAd.fromResponse({'popup': _popup(imageUrl: '  ')}), isNull);
      expect(HomePopupAd.fromResponse({'popup': _popup(imageUrl: 'ftp://x.com/a.jpg')}), isNull);
    });

    test('image URLs: absolute kept, server paths on the server', () {
      expect(popupImageUrl('https://cdn.example.com/a.png'), 'https://cdn.example.com/a.png');
      expect(popupImageUrl('/uploads/x.jpg'), '${AppConfig.serverBaseUrl}/uploads/x.jpg');
      expect(popupImageUrl('uploads/x.jpg'), '${AppConfig.serverBaseUrl}/uploads/x.jpg');
      expect(popupImageUrl(''), '');
    });

    test('links: only http(s) web links; app paths and other schemes dropped', () {
      expect(popupLink('https://goracabs.com/x?a=1'), 'https://goracabs.com/x?a=1');
      expect(popupLink(' http://example.com '), 'http://example.com');
      expect(popupLink(''), '');
      expect(popupLink('/offers'), '');
      expect(popupLink('javascript:alert(1)'), '');
      expect(popupLink('tel:9999999999'), '');
      expect(popupLink('https://'), '');
      final ad = HomePopupAd.fromResponse({'popup': _popup(linkUrl: '/offers')})!;
      expect(ad.hasLink, isFalse);
    });

    test("showEvery: open / day / once; anything else is 'day' (the server's default)", () {
      expect(popupEvery('open'), PopupEvery.open);
      expect(popupEvery('day'), PopupEvery.day);
      expect(popupEvery('once'), PopupEvery.once);
      expect(popupEvery('ONCE'), PopupEvery.once);
      expect(popupEvery('week'), PopupEvery.day);
      expect(popupEvery(null), PopupEvery.day);
      expect(HomePopupAd.fromResponse({'popup': {..._popup(), 'id': 42}})!.id, '42');
    });
  });

  // ══ How often ═════════════════════════════════════════════════════════════
  group('how often', () {
    HomePopupAd ad(String every, [String id = 'p1']) =>
        HomePopupAd.fromResponse({'popup': _popup(id: id, showEvery: every)})!;

    test("'open': every time (one try per app start is the caller's)", () async {
      SharedPreferences.setMockInitialValues({PopupSeen.keyOf('p1'): PopupSeen.dayOf(_today)});
      final prefs = await SharedPreferences.getInstance();
      expect(PopupSeen.isDue(ad('open'), prefs, _today), isTrue);
    });

    test("'day': not again the same calendar day; due the next day; per popup", () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(PopupSeen.isDue(ad('day'), prefs, _today), isTrue);
      await PopupSeen.mark(ad('day'), prefs, _today);
      expect(prefs.getString('home_popup_seen_p1'), '2026-11-30');
      expect(PopupSeen.isDue(ad('day'), prefs, _today), isFalse);
      expect(PopupSeen.isDue(ad('day'), prefs, DateTime(2026, 11, 30, 23, 59)), isFalse, reason: 'same day, later');
      expect(PopupSeen.isDue(ad('day'), prefs, DateTime(2026, 12, 1, 0, 1)), isTrue, reason: 'past midnight');
      expect(PopupSeen.isDue(ad('day', 'p2'), prefs, _today), isTrue, reason: 'another popup');
    });

    test("'once': never again once shown; per popup", () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(PopupSeen.isDue(ad('once'), prefs, _today), isTrue);
      await PopupSeen.mark(ad('once'), prefs, _today);
      expect(PopupSeen.isDue(ad('once'), prefs, _today), isFalse);
      expect(PopupSeen.isDue(ad('once'), prefs, DateTime(2027, 6, 1)), isFalse, reason: 'months later');
      expect(PopupSeen.isDue(ad('once', 'p2'), prefs, _today), isTrue, reason: 'a new popup');
    });
  });

  // ══ On home ═══════════════════════════════════════════════════════════════
  group('on home', () {
    testWidgets('shown over home: image, title, button; X closes; seen recorded; one fetch', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _home(tester);
        expect(_popupCalls, hasLength(1));
        expect(_popupCalls.single.url.queryParameters['app'], 'driver');
        expect(_loaded, ['${AppConfig.serverBaseUrl}/uploads/banners/diwali.jpg']);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        expect(find.byKey(const ValueKey('home_popup_image')), findsOneWidget);
        expect(find.byKey(const ValueKey('home_popup_placeholder')), findsNothing, reason: 'loaded before it showed');
        expect(find.text('Diwali bonus: ₹500 extra'), findsOneWidget);
        expect(find.text('See the offer'), findsOneWidget);
        expect(HomePopup.showing, isTrue);
        // The image keeps its shape (800 × 400) inside the card.
        final box = tester.getSize(find.byKey(const ValueKey('home_popup_image_box')));
        expect(box.width / box.height, closeTo(2.0, 0.01));
        expect((await _prefs(tester)).getString('home_popup_seen_p1'), '2026-11-30');

        await tester.tap(find.byKey(const ValueKey('home_popup_close')));
        await _pumpFor(tester, 600);
        expect(_popupFinder, findsNothing);
        expect(HomePopup.showing, isFalse);
        expect(find.text("You're offline"), findsOneWidget, reason: 'back on home');
        // Once per app start: a new home (as after a ride) does not fetch again.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester, 2600);
        expect(find.text("You're offline"), findsOneWidget);
        expect(_popupCalls, hasLength(1));
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('a tap outside the card closes it too', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await _pumpFor(tester, 600);
        expect(_popupFinder, findsNothing);
        expect(HomePopup.showing, isFalse);
      });
      await _teardown(tester);
    });

    testWidgets('not before home has settled', (tester) async {
      _size(tester);
      await _withApi(() async {
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester, 1000);
        expect(_popupCalls, hasLength(1), reason: 'fetched as soon as home drew');
        expect(_popupFinder, findsNothing, reason: 'shown only after the settle time');
        await _pumpFor(tester, 1600);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
      });
      await _teardown(tester);
    });
  });

  // ══ Frequency, end to end ═════════════════════════════════════════════════
  group('frequency on home', () {
    testWidgets("'day' seen today: not shown, image not even loaded", (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'home_popup_seen_p1': '2026-11-30'});
      await _withApi(() async {
        await _home(tester);
        expect(_popupCalls, hasLength(1));
        expect(_loaded, isEmpty);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets("'day' seen yesterday: shown, and today recorded", (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'home_popup_seen_p1': '2026-11-29'});
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        expect((await _prefs(tester)).getString('home_popup_seen_p1'), '2026-11-30');
      });
      await _teardown(tester);
    });

    testWidgets("'once': shown the first start, never on the next", (tester) async {
      _size(tester);
      _serve(_popup(showEvery: 'once'));
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('home_popup_close')));
        await _pumpFor(tester, 600);
        // The next app start, a week later (prefs kept).
        HomePopup.resetForTest();
        HomePopup.imageFor = _images(_wide);
        HomePopup.now = () => _today.add(const Duration(days: 7));
        await tester.pumpWidget(const SizedBox.shrink());
        await _home(tester);
        expect(_popupCalls, hasLength(2));
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets("'open': shown on every app start, even seen today", (tester) async {
      _size(tester);
      _serve(_popup(showEvery: 'open'));
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'home_popup_seen_p1': '2026-11-30'});
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('home_popup_close')));
        await _pumpFor(tester, 600);
        // Same process: a new home does not bring it back.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester, 2600);
        expect(find.text("You're offline"), findsOneWidget);
        expect(_popupCalls, hasLength(1));
        expect(_popupFinder, findsNothing);
        // A new app start: back.
        HomePopup.resetForTest();
        HomePopup.imageFor = _images(_wide);
        HomePopup.now = () => _today;
        await tester.pumpWidget(const SizedBox.shrink());
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
      });
      await _teardown(tester);
    });
  });

  // ══ Nothing on failure ════════════════════════════════════════════════════
  group('nothing on failure', () {
    final cases = <String, Future<http.Response> Function()>{
      'no popup (null)': () async => _json({'popup': null}),
      'server error 500': () async => http.Response('<html>502 Bad Gateway</html>', 500),
      'rate limited 429': () async => _json({'popup': null, 'error': 'Too many requests', 'code': 'RATE_LIMITED'}, 429),
      'not JSON': () async => http.Response('captive portal login', 200),
      'network down': () async => throw const SocketException('offline'),
      'popup without an image': () async => _json({'popup': _popup(imageUrl: '')}),
    };
    for (final c in cases.entries) {
      testWidgets(c.key, (tester) async {
        _size(tester);
        _popupReply = c.value;
        await _withApi(() async {
          await _home(tester, ms: 4000);
          expect(_popupCalls, hasLength(1));
          expect(_popupFinder, findsNothing);
          expect(_loaded, isEmpty);
          expect(tester.takeException(), isNull);
          expect(find.text("You're offline"), findsOneWidget, reason: 'home as usual');
        });
        await _teardown(tester);
      });
    }

    testWidgets('a reply slower than 10 s: nothing, home never waits', (tester) async {
      _size(tester);
      _popupReply = () => Future.delayed(const Duration(seconds: 12), () => _json({'popup': _popup()}));
      await _withApi(() async {
        await _home(tester, ms: 14000);
        expect(_popupFinder, findsNothing);
        expect(_loaded, isEmpty, reason: 'given up at 10 s');
      });
      await _teardown(tester);
    });

    testWidgets('a broken image: nothing shown, not recorded as seen', (tester) async {
      _size(tester);
      HomePopup.imageFor = _images(null);
      await _withApi(() async {
        await _home(tester, ms: 4000);
        expect(_loaded, hasLength(1));
        expect(_popupFinder, findsNothing);
        expect(tester.takeException(), isNull);
        expect((await _prefs(tester)).getString('home_popup_seen_p1'), isNull);
      });
      await _teardown(tester);
    });

    testWidgets('an image that never loads: nothing, given up after 15 s', (tester) async {
      _size(tester);
      HomePopup.imageFor = (url) => const _TestImage(never: true);
      await _withApi(() async {
        await _home(tester, ms: 17000);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('signed out: not even fetched', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({});
      await _withApi(() async {
        await _home(tester);
        expect(_popupCalls, isEmpty);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('not approved (profile says pending): not shown', (tester) async {
      _size(tester);
      _profile = {..._profile, 'status': 'pending'};
      await _withApi(() async {
        await _home(tester);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });
  });

  // ══ Never in the way ══════════════════════════════════════════════════════
  group('never in the way', () {
    testWidgets('another screen opened over home first: not shown over it, nor after it', (tester) async {
      _size(tester);
      await _withApi(() async {
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester, 500);
        unawaited(_nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('OTHER SCREEN')))));
        await _pumpFor(tester, 3000);
        expect(find.text('OTHER SCREEN'), findsOneWidget);
        expect(_popupFinder, findsNothing);
        _nav.currentState!.pop();
        await _pumpFor(tester, 3000);
        expect(find.text("You're offline"), findsOneWidget);
        expect(_popupFinder, findsNothing, reason: 'one try per app start');
        expect((await _prefs(tester)).getString('home_popup_seen_p1'), isNull, reason: 'not seen');
      });
      await _teardown(tester);
    });

    testWidgets('a dialog up on home: not stacked over it', (tester) async {
      _size(tester);
      await _withApi(() async {
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester, 500);
        unawaited(showDialog<void>(
          context: _nav.currentContext!,
          builder: (_) => const AlertDialog(content: Text('SOME DIALOG')),
        ));
        await _pumpFor(tester, 3000);
        expect(find.text('SOME DIALOG'), findsOneWidget);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('a ride on (accepted, even for later): not shown', (tester) async {
      _size(tester);
      _activeRide = {
        ..._request('r9'), '_id': 'r9', 'status': 'accepted',
        'scheduledAt': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      };
      await _withApi(() async {
        await _home(tester, ms: 4000);
        expect(find.textContaining('Upcoming ride'), findsOneWidget, reason: 'home stays on top');
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('the active-ride check failing: not shown', (tester) async {
      _size(tester);
      _activeRide = null;
      await http.runWithClient(() async {
        await _home(tester, ms: 4000);
        expect(_popupFinder, findsNothing);
      }, () => MockClient((req) async {
            _calls.add(req);
            if (req.url.path.endsWith('/banners/popup')) return _popupReply();
            if (req.url.path.endsWith('/rides/driver/active')) return http.Response('bad gateway', 502);
            return _base(req);
          }));
      await _teardown(tester);
    });

    testWidgets('a ride screen open: not shown', (tester) async {
      _size(tester);
      RideShell.debugSetOpen(1);
      await _withApi(() async {
        await _home(tester, ms: 4000);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('the request page open: not shown', (tester) async {
      _size(tester);
      IncomingRequestsPage.debugSetOpen(1);
      await _withApi(() async {
        await _home(tester, ms: 4000);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('a required update on screen: not shown', (tester) async {
      _size(tester);
      AppUpdate.notice.value = const UpdateNotice(UpdateLevel.required);
      await _withApi(() async {
        await _home(tester, ms: 4000);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('online, a request already waiting (opened from its alert): not even shown before the first poll', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(),
        'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
      _pending = [_request('r1')];
      await _withApi(() async {
        await tester.pumpWidget(_app(const HomePage()));
        // Popup ready at ~1.5 s; the poller's first look is at 4 s.
        for (var i = 0; i < 38; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          expect(_popupFinder, findsNothing, reason: 'at ${(i + 1) * 100} ms');
        }
        // (Long enough for the request page's spoken announcement to finish.)
        await _pumpFor(tester, 6000);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(_popupFinder, findsNothing);
        expect((await _prefs(tester)).getString('home_popup_seen_p1'), isNull);
      });
      await _teardown(tester);
    });

    testWidgets('online, a request only lapsed on this phone: the popup still shows', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(),
        'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
      // Its countdown ran out here: the poller skips it, so must the popup.
      final lapsed = {..._request('r0'), 'offerExpiresAt': DateTime.now().subtract(const Duration(seconds: 5)).toUtc().toIso8601String()};
      DismissedRequests.dismiss('r0');
      _pending = [lapsed];
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('online, the request feed failing: not shown', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(),
        'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
      await http.runWithClient(() async {
        await _home(tester, ms: 3500);
        expect(find.text("You're online"), findsOneWidget);
        expect(_popupFinder, findsNothing);
      }, () => MockClient((req) async {
            _calls.add(req);
            if (req.url.path.endsWith('/banners/popup')) return _popupReply();
            if (req.url.path.endsWith('/rides/driver/pending')) return http.Response('bad gateway', 502);
            return _base(req);
          }));
      await _teardown(tester);
    });

    testWidgets('online with a request waiting, popup slow: the request page opens; the popup never shows', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(),
        'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
      _pending = [_request('r1')];
      HomePopup.settle = const Duration(seconds: 6);
      await _withApi(() async {
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester, 5000);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        await _pumpFor(tester, 4000);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(_popupFinder, findsNothing);
        expect((await _prefs(tester)).getString('home_popup_seen_p1'), isNull);
      });
      await _teardown(tester);
    });

    testWidgets('showing when a request arrives: closed, the request page on top, not left underneath', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(),
        'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
      await _withApi(() async {
        await _home(tester);
        expect(find.text("You're online"), findsOneWidget);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        // A request comes in; the poller (every 4 s) opens the request page.
        _pending = [_request('r1')];
        await _pumpFor(tester, 5000);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(_popupFinder, findsNothing, reason: 'closed, not just covered');
        expect(HomePopup.showing, isFalse);
        expect(find.text('Diwali bonus: ₹500 extra', skipOffstage: false), findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('showing when the request page opens another way: it closes itself', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        // (e.g. from the ride-request notification); it lists this request.
        _pending = [_request('r1')];
        unawaited(_nav.currentState!.pushNamed(IncomingRequestsPage.route));
        await _pumpFor(tester, 800);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(_popupFinder, findsNothing);
        expect(HomePopup.showing, isFalse);
      });
      await _teardown(tester);
    });

    testWidgets('showing when a ride screen opens: it closes', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        RideShell.debugSetOpen(1);
        await _pumpFor(tester, 600);
        expect(_popupFinder, findsNothing);
        expect(HomePopup.showing, isFalse);
      });
      await _teardown(tester);
    });

    test('only the home screen hosts the popup', () {
      final hosts = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .where((f) => f.readAsStringSync().contains('HomePopupHost('))
          .map((f) => f.path.replaceAll(r'\', '/'))
          .toList()
        ..sort();
      expect(hosts, ['lib/features/home/pages/home_page.dart', 'lib/features/home/widgets/home_popup.dart']);
      final home = File('lib/features/home/pages/home_page.dart').readAsStringSync();
      expect('HomePopupHost('.allMatchesIn(home), 1);
    });
  });

  // ══ The link ══════════════════════════════════════════════════════════════
  group('link', () {
    testWidgets('the button opens the link outside the app and closes the popup', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _home(tester);
        await tester.tap(find.byKey(const ValueKey('home_popup_button')));
        await _pumpFor(tester, 600);
        expect(_opened, [Uri.parse('https://goracabs.com/offers/diwali')]);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('tapping the image does the same', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _home(tester);
        await tester.tap(find.byKey(const ValueKey('home_popup_image')));
        await _pumpFor(tester, 600);
        expect(_opened, [Uri.parse('https://goracabs.com/offers/diwali')]);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('no button text: "Know more"', (tester) async {
      _size(tester);
      _serve(_popup(buttonText: ''));
      await _withApi(() async {
        await _home(tester);
        expect(find.text('Know more'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('no link: no button, the image opens nothing; no title: no title', (tester) async {
      _size(tester);
      _serve(_popup(linkUrl: '', title: '', buttonText: 'Ignored'));
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        expect(find.byKey(const ValueKey('home_popup_button')), findsNothing);
        expect(find.byKey(const ValueKey('home_popup_title')), findsNothing);
        expect(find.text('Ignored'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('home_popup_image')));
        await _pumpFor(tester, 600);
        expect(_opened, isEmpty);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget, reason: 'still up');
      });
      await _teardown(tester);
    });

    testWidgets('an app path as the link is not opened (no button)', (tester) async {
      _size(tester);
      _serve(_popup(linkUrl: '/offers'));
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup_button')), findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('the link cannot open: closed, and said so', (tester) async {
      _size(tester);
      _openResult = false;
      await _withApi(() async {
        await _home(tester);
        await tester.tap(find.byKey(const ValueKey('home_popup_button')));
        await _pumpFor(tester, 600);
        expect(_opened, hasLength(1));
        expect(_popupFinder, findsNothing);
        expect(find.byKey(const ValueKey('home_popup_link_failed')), findsOneWidget);
        expect(find.text('Could not open the link'), findsOneWidget);
      });
      await _teardown(tester);
    });
  });

  // ══ The card ══════════════════════════════════════════════════════════════
  group('card', () {
    Widget dialog(ImageProvider image, {VoidCallback? onClose, double aspect = 2, HomePopupAd? ad}) => MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: HomePopupDialog(
              ad: ad ?? HomePopupAd.fromResponse({'popup': _popup()})!,
              image: image,
              aspect: aspect,
              onClose: onClose ?? () {},
              onOpen: () {},
            ),
          ),
        );

    testWidgets('a placeholder while the image is still loading', (tester) async {
      _size(tester, const Size(360, 740));
      await tester.pumpWidget(dialog(const _TestImage(never: true)));
      await tester.pump();
      expect(find.byKey(const ValueKey('home_popup_placeholder')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('an image that breaks once up closes the card', (tester) async {
      _size(tester, const Size(360, 740));
      var closed = 0;
      await tester.pumpWidget(dialog(const _TestImage(), onClose: () => closed++));
      await tester.pump();
      await tester.pump();
      expect(closed, greaterThan(0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a tall image: at most 70% of the screen high, and the card fits', (tester) async {
      _size(tester, const Size(360, 740));
      HomePopup.imageFor = _images(_tall);
      await _withApi(() async {
        await _home(tester);
        final box = tester.getSize(find.byKey(const ValueKey('home_popup_image_box')));
        expect(box.height, lessThanOrEqualTo(740 * 0.7 + 0.5));
        expect(box.width / box.height, closeTo(0.2, 0.01), reason: 'not stretched');
        final card = tester.getRect(find.byKey(const ValueKey('home_popup')).last);
        expect(card.top, greaterThanOrEqualTo(0));
        expect(card.bottom, lessThanOrEqualTo(740));
        expect(tester.takeException(), isNull);
      });
      await _teardown(tester);
    });

    testWidgets('320 px, dark, Hindi: Hindi text, dark card, no overflow', (tester) async {
      _size(tester, const Size(320, 568));
      L10n.debugSet('hi');
      AppColors.dark = true;
      // The saved look is dark (ThemeProvider sets AppColors.dark from it).
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_theme_mode': 'dark'});
      HomePopup.imageFor = _images(_tall);
      _serve(_popup(
          buttonText: '',
          title: 'दिवाली बोनस: इस हफ़्ते हर राइड पर ₹50 ज़्यादा — ऑफ़र रविवार रात 12 बजे तक, जल्दी करें और ज़्यादा कमाएं'));
      await _withApi(() async {
        await _home(tester, theme: AppTheme.dark);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        expect(find.text(hiHome['Know more']!), findsOneWidget);
        expect(find.byTooltip(hiHome['Close']!), findsOneWidget);
        final dlg = tester.widget<Dialog>(find.byKey(const ValueKey('home_popup')));
        expect(dlg.backgroundColor, AppColors.white, reason: 'Cap.surface');
        expect(dlg.backgroundColor, const Color(0xFF111A3A), reason: 'the dark surface');
        final card = tester.getRect(find.byKey(const ValueKey('home_popup')));
        expect(card.width, lessThanOrEqualTo(320));
        expect(card.bottom, lessThanOrEqualTo(568));
        expect(tester.getSize(find.byKey(const ValueKey('home_popup_image_box'))).height, lessThanOrEqualTo(568 * 0.7 + 0.5));
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('home_popup_close')));
        await _pumpFor(tester, 600);
        expect(_popupFinder, findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('320 px light, wide image, English: fits', (tester) async {
      _size(tester, const Size(320, 568));
      await _withApi(() async {
        await _home(tester);
        expect(find.byKey(const ValueKey('home_popup')), findsOneWidget);
        expect(find.text('See the offer'), findsOneWidget);
        expect(tester.getRect(find.byKey(const ValueKey('home_popup'))).width, lessThanOrEqualTo(320));
        expect(tester.takeException(), isNull);
      });
      await _teardown(tester);
    });

    test('Hindi for the popup\'s own words', () {
      expect(hiHome['Know more'], 'और जानें');
      expect(hiHome['Could not open the link'], isNotEmpty);
      expect(hiHome['Announcement'], isNotEmpty);
    });
  });
}

extension on String {
  int allMatchesIn(String s) => RegExp(RegExp.escape(this)).allMatches(s).length;
}

/// Online a moment ago: 1.7.0 (fix 5) brings "online" back on reopen only if
/// the driver was online within the last 30 minutes.
int _onlineJustNow() => DateTime.now().millisecondsSinceEpoch;
