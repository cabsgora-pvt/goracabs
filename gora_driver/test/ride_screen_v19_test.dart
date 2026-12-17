import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/ride/pages/delivery_progress_page.dart';
import 'package:gora_driver/features/ride/widgets/arrival_hint.dart';
import 'package:gora_driver/features/ride/widgets/map_styles.dart';
import 'package:gora_driver/features/ride/widgets/nav_map.dart';
import 'package:gora_driver/features/ride/widgets/ride_details_sheet.dart';
import 'package:gora_driver/features/ride/widgets/swipe_to_confirm.dart';
import 'package:gora_driver/features/ride/widgets/voice_guide.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';

import 'package:gora_driver/utils/ride_code.dart';
import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Driver app v1.9 — the on-ride screen items from the client's list:
//   7  "You have reached …" once per arrival, briefly; three map buttons that
//      work, and no extra ones on the map
//   8  "Go to Pickup" in one bar with "Ride details" and "Cancel ride"
//   9  the rider's name in full, call and chat moved aside
//  10  the same layout once the ride has started
//  11  the route line: casing + core, remaining only, dashed only without one
//  23  too far for "Arrived"? the rider's OTP starts the ride
//  plus dark mode and Hindi.
// ─────────────────────────────────────────────────────────────────────────────

// shell.ride()'s pickup and drop.
const _pickup = LatLng(23.0225, 72.5714);
const _drop = LatLng(23.0732, 72.6208);
LatLng _north(LatLng p, double metres) => LatLng(p.latitude + metres / 111320, p.longitude);

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Google's polyline encoding, for a directions reply the map will draw.
String _encode(List<LatLng> pts) {
  final out = StringBuffer();
  var lastLat = 0, lastLng = 0;
  void emit(int v) {
    v = v < 0 ? ~(v << 1) : v << 1;
    while (v >= 0x20) { out.writeCharCode((0x20 | (v & 0x1f)) + 63); v >>= 5; }
    out.writeCharCode(v + 63);
  }
  for (final p in pts) {
    final lat = (p.latitude * 1e5).round(), lng = (p.longitude * 1e5).round();
    emit(lat - lastLat); emit(lng - lastLng);
    lastLat = lat; lastLng = lng;
  }
  return out.toString();
}

// ── The phone: GPS, Google Maps, the speech engine ──
MockStreamHandlerEventSink? _gps;
final _launched = <String>[];
final _spoken = <String>[];

/// Installed from inside each test body: a stream handler set in setUp never
/// reaches a testWidgets body, so the map would get no GPS at all.
void _installPhone() {
  _launched.clear();
  _spoken.clear();
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
  m.setMockStreamHandler(const EventChannel('flutter.baseflow.com/geolocator_updates'),
      MockStreamHandler.inline(onListen: (_, sink) { _gps = sink; }, onCancel: (_) { _gps = null; }));
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
    final args = call.arguments;
    if (call.method == 'launch' && args is Map) _launched.add('${args['url']}');
    return true;
  });
  m.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (call) async {
    if (call.method == 'speak') {
      final a = call.arguments;
      _spoken.add(a is Map ? '${a['text']}' : '$a');
    }
    if (call.method == 'isLanguageAvailable') return true;
    return 1;
  });
}

Map<String, dynamic> _fix(LatLng p) => {
  'latitude': p.latitude, 'longitude': p.longitude, 'timestamp': DateTime.now().millisecondsSinceEpoch,
  'accuracy': 5.0, 'altitude': 0.0, 'altitude_accuracy': 0.0, 'heading': 0.0,
  'heading_accuracy': 0.0, 'speed': 0.0, 'speed_accuracy': 0.0, 'is_mocked': false,
};

/// A GPS fix, as the phone reports it.
Future<void> _gpsAt(WidgetTester tester, LatLng p) async {
  expect(_gps, isNotNull, reason: 'the map is listening for GPS');
  _gps!.success(_fix(p));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

/// The server: a straight road from wherever the driver asks from to where
/// they are going, and a start that succeeds.
Future<http.Response?> _server(http.Request req) async {
  final p = req.url.path;
  if (p.endsWith('/directions')) {
    final q = req.url.queryParameters;
    final from = LatLng(double.parse(q['originLat']!), double.parse(q['originLng']!));
    final to = LatLng(double.parse(q['destLat']!), double.parse(q['destLng']!));
    final mid = LatLng((from.latitude + to.latitude) / 2, (from.longitude + to.longitude) / 2);
    return http.Response(jsonEncode({'polyline': _encode([from, mid, to]), 'durationMin': 6, 'distanceKm': 1.2, 'steps': []}), 200);
  }
  if (p.endsWith('/arrived')) return http.Response('{"success":true,"waitingSec":0}', 200);
  if (p.endsWith('/start')) return http.Response('{"success":true}', 200);
  return null;
}

NavMapPanel _map(WidgetTester tester) => tester.widget<NavMapPanel>(find.byType(NavMapPanel));
Finder get _notice => find.byKey(const ValueKey('arrival-notice'));
Color? _buttonColor(WidgetTester tester, String key) => tester
    .widget<Material>(find.descendant(of: find.byKey(Key(key)), matching: find.byType(Material)).first)
    .color;
String _cameraKind(CameraUpdate? u) => u == null ? 'none' : ((u.toJson() as List).first as String);
/// The phase pill at the top ("TO PICKUP", "ON RIDE").
String? _phase(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('trip-phase-chip'))).data;

void main() {
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);
  setUpAll(() async {
    // Real glyph widths for the name test: the test font draws every letter
    // 1 em wide, twice as wide as Roboto, so no layout could pass with it.
    final roboto = FontLoader('Roboto')
      ..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    await roboto.load();
  });
  setUp(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  // ── 7 ──────────────────────────────────────────────────────────────────────
  group('7 "You have reached …": once per arrival, briefly', () {
    testWidgets('shown once at the pickup; later fixes there do not bring it back; it goes by itself', (tester) async {
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(), override: _server);
      await shell.act(() async {
        await _gpsAt(tester, _north(_pickup, 400));        // on the way
        expect(_notice, findsNothing);
        await _gpsAt(tester, _north(_pickup, 20));         // inside the 60 m geofence
      });
      expect(_notice, findsOneWidget);
      expect(find.text('You have reached the pickup — swipe Arrived'), findsOneWidget);
      expect(find.byKey(const Key('map-arrival-strip')), findsNothing,
          reason: 'one notice for one arrival — not a snack bar and a map banner both');
      expect(_spoken.where((s) => s == 'You have arrived at the pickup'), hasLength(1));

      // The driver waits at the pickup; GPS keeps ticking around it.
      await shell.act(() async {
        for (var i = 0; i < 8; i++) {
          await _gpsAt(tester, _north(_pickup, [5.0, 25.0, 12.0, 40.0][i % 4]));
          await _pumpFor(tester, 800);
        }
      });
      expect(_notice, findsNothing, reason: 'brief: gone after ${arrivalNoticeFor.inSeconds} s, and not re-raised by any tick');
      expect(_spoken.where((s) => s.contains('arrived')), hasLength(1), reason: 'said once');
      await shell.teardown(tester);
    });

    testWidgets('the ride screen opened again at the same pickup: not announced again', (tester) async {
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(), override: _server);
      await shell.act(() => _gpsAt(tester, _pickup));
      expect(_notice, findsOneWidget);
      await shell.teardown(tester);

      // Home's "ride in progress" banner opens it again (a new map).
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(), override: _server);
      await shell.act(() async {
        await _gpsAt(tester, _north(_pickup, 10));
        await _gpsAt(tester, _pickup);
      });
      expect(_notice, findsNothing);
      expect(find.byKey(const Key('map-arrival-strip')), findsNothing);
      expect(_spoken.where((s) => s.contains('arrived')), isEmpty, reason: 'not said again either');
      // Still arrived as far as the map goes: the arrive swipe is on.
      expect(tester.widget<SwipeToConfirm>(find.byKey(const Key('arrive-swipe'))).enabled, isTrue);
      await shell.teardown(tester);

      // Control: another ride's pickup is its own arrival.
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(id: 'ride-2'), override: _server);
      await shell.act(() => _gpsAt(tester, _pickup));
      expect(_notice, findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('reopened after Arrived was swiped: no "swipe Arrived", nothing said', (tester) async {
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(status: 'arrived', waitingSec: 40), override: _server);
      await shell.act(() => _gpsAt(tester, _pickup));
      expect(_notice, findsNothing);
      expect(find.text('You have reached the pickup — swipe Arrived'), findsNothing);
      expect(_spoken.where((s) => s.contains('arrived')), isEmpty);
      expect(find.text('Enter OTP to start ride'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('the drop is its own arrival: once, with its own words', (tester) async {
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'), override: _server);
      await shell.act(() async {
        await _gpsAt(tester, _north(_drop, 500));
        await _gpsAt(tester, _drop);
        await _gpsAt(tester, _north(_drop, 15));
      });
      expect(find.text('You have reached the drop — end the ride when the rider is out'), findsOneWidget);
      expect(_spoken.where((s) => s == 'You have arrived at the drop'), hasLength(1));
      await shell.teardown(tester);
    });

    testWidgets('a map with no screen to say it shows its own strip — and only briefly', (tester) async {
      _installPhone();
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Scaffold(body: NavMapPanel(
            leg: NavLeg(label: 'Pickup', destLat: 23.0225, destLng: 72.5714), height: 600))));
        await tester.pump(const Duration(milliseconds: 300));
        await _gpsAt(tester, _pickup);
        expect(find.byKey(const Key('map-arrival-strip')), findsOneWidget);
        expect(find.text('You have reached Pickup'), findsOneWidget);
        await _pumpFor(tester, arrivalNoticeFor.inMilliseconds + 300);
        await _gpsAt(tester, _north(_pickup, 8));
        expect(find.byKey(const Key('map-arrival-strip')), findsNothing,
            reason: 'it used to stay over the map for the whole wait');
      }, () => MockClient((req) async => http.Response('{"error":"No route"}', 200)));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('7 the map buttons: exactly three, bottom right, each working', () {
    testWidgets('three buttons, nothing else floating on the map', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride());
      final controls = find.byKey(const Key('map-controls'));
      expect(controls, findsOneWidget);
      expect(find.descendant(of: controls, matching: find.byType(InkWell)), findsNWidgets(3));
      for (final k in ['map-recenter', 'map-overview', 'map-voice']) {
        expect(find.descendant(of: controls, matching: find.byKey(Key(k))), findsOneWidget, reason: k);
      }
      // No "Go to Pickup" bar over the map, and none of Google's own buttons.
      final map = find.byType(NavMapPanel);
      expect(find.descendant(of: map, matching: find.byType(ElevatedButton)), findsNothing);
      expect(find.descendant(of: map, matching: find.textContaining('Go to')), findsNothing);
      final g = tester.widget<GoogleMap>(find.byType(GoogleMap));
      expect(g.compassEnabled, isFalse);
      expect(g.myLocationButtonEnabled, isFalse);
      expect(g.zoomControlsEnabled, isFalse);
      expect(g.mapToolbarEnabled, isFalse);

      // Bottom right, in one column, just above the sheet.
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      final rects = [for (final k in ['map-recenter', 'map-overview', 'map-voice']) tester.getRect(find.byKey(Key(k)))];
      for (final r in rects) {
        expect(r.right, closeTo(screen.width - 10, 0.5));
        expect(r.width, mapButtonSize);
      }
      expect(rects[0].bottom, lessThan(rects[1].top));
      expect(rects[1].bottom, lessThan(rects[2].top));
      // The map is told the sheet's height (+10): the column sits just above.
      final sheetTop = screen.height - (_map(tester).bottomInset - 10);
      expect(rects[2].bottom, lessThan(sheetTop), reason: 'above the sheet, not under it');
      expect(sheetTop - rects[2].bottom, lessThan(30), reason: 'down at the bottom of the map');
      expect(rects[0].top, greaterThan(tester.getRect(find.byKey(const Key('trip-sos'))).bottom),
          reason: 'clear of SOS in the top corner');
      await shell.teardown(tester);
    });

    testWidgets('overview shows the whole way; tapped again, or Recenter, follows the driver again; voice mutes', (tester) async {
      _installPhone();
      await shell.openScreen(tester, onRide: shell.ride(), override: _server);
      await shell.act(() async {
        await _gpsAt(tester, _north(_pickup, 900));   // the route is fetched
        await _gpsAt(tester, _north(_pickup, 880));
      });
      final nav = _map(tester).controller!;
      expect(nav.following, isTrue);
      expect(_buttonColor(tester, 'map-recenter'), AppColors.white, reason: 'following: nothing to press');

      // Overview: the driver and the pickup in one frame.
      await tester.tap(find.byKey(const Key('map-overview')));
      await tester.pump();
      expect(nav.overview, isTrue);
      expect(nav.following, isFalse);
      expect(_cameraKind(nav.lastCamera), 'newLatLngBounds');
      final b = LatLngBounds.fromList((nav.lastCamera!.toJson() as List)[1] as List<Object?>)!;
      expect(b.contains(_pickup), isTrue);
      expect(b.contains(_north(_pickup, 880)), isTrue);
      expect(_buttonColor(tester, 'map-overview'), AppColors.primary, reason: 'lit while on');
      expect(_buttonColor(tester, 'map-recenter'), AppColors.primary, reason: 'lit: the way back to following');

      // GPS moves on: the overview stays put.
      await shell.act(() => _gpsAt(tester, _north(_pickup, 860)));
      expect(_cameraKind(nav.lastCamera), 'newLatLngBounds');

      // Tapped again: following, in the driving view.
      await tester.tap(find.byKey(const Key('map-overview')));
      await tester.pump();
      expect(nav.overview, isFalse);
      expect(nav.following, isTrue);
      expect(_cameraKind(nav.lastCamera), 'newCameraPosition');

      // Overview, then Recenter.
      await tester.tap(find.byKey(const Key('map-overview')));
      await tester.pump();
      expect(nav.following, isFalse);
      await tester.tap(find.byKey(const Key('map-recenter')));
      await tester.pump();
      expect(nav.following, isTrue);
      expect(nav.overview, isFalse);
      expect(_cameraKind(nav.lastCamera), 'newCameraPosition');
      final target = ((nav.lastCamera!.toJson() as List)[1] as Map)['target'] as List;
      expect((target[0] as double) - _north(_pickup, 860).latitude, lessThan(0.002), reason: 'on the driver');

      // Voice: muted, remembered, and back on.
      await tester.tap(find.byKey(const Key('map-voice')));
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(VoiceGuide.mutedKey), isTrue);
      expect(find.byTooltip('Turn voice guidance on'), findsOneWidget);
      await tester.tap(find.byKey(const Key('map-voice')));
      await tester.pump();
      expect(prefs.getBool(VoiceGuide.mutedKey), isFalse);
      expect(find.byTooltip('Mute voice guidance'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ── 8 ──────────────────────────────────────────────────────────────────────
  group('8 "Go to Pickup" in one bar with "Ride details" and "Cancel ride"', () {
    for (final size in [shell.kSmall, shell.kCommon]) {
      testWidgets('side by side at ${size.width.round()} pt, each doing its job', (tester) async {
        _installPhone();
        final overflows = await shell.openScreen(tester, onRide: shell.ride(), size: size, override: _server);
        expect(overflows, isEmpty, reason: '$overflows');
        final bar = find.byKey(const Key('trip-action-bar'));
        expect(bar, findsOneWidget);
        final keys = ['trip-go-to', 'trip-ride-details', 'trip-cancel-ride'];
        for (final k in keys) {
          expect(find.descendant(of: bar, matching: find.byKey(Key(k))), findsOneWidget, reason: k);
        }
        final r = [for (final k in keys) tester.getRect(find.byKey(Key(k)))];
        expect(r[0].center.dy, closeTo(r[1].center.dy, 1), reason: 'one row');
        expect(r[1].center.dy, closeTo(r[2].center.dy, 1), reason: 'one row');
        expect(r[0].right, lessThanOrEqualTo(r[1].left));
        expect(r[1].right, lessThanOrEqualTo(r[2].left));
        expect(r[0].width, greaterThan(r[1].width), reason: 'Go to Pickup leads');
        expect(find.text('Go to Pickup'), findsOneWidget);
        // The sheet's scroll area (the one vertical scroll view in it).
        final viewport = tester.getRect(find.byWidgetPredicate(
            (w) => w is SingleChildScrollView && w.scrollDirection == Axis.vertical));
        if (size == shell.kCommon) {
          // A common phone: the bar is on screen as the sheet opens.
          expect(viewport.top <= r[0].top && r[0].bottom <= viewport.bottom, isTrue,
              reason: 'the bar is fully visible without scrolling: $viewport vs ${r[0]}');
        } else {
          // The smallest phone: a short scroll of the sheet away.
          await tester.ensureVisible(find.byKey(const Key('trip-action-bar')));
          await tester.pump();
        }

        // Go to Pickup: Google Maps turn-by-turn to the pickup.
        await tester.tap(find.byKey(const Key('trip-go-to')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(_launched, ['google.navigation:q=${_pickup.latitude},${_pickup.longitude}&mode=d']);

        // Ride details: the sheet.
        await tester.tap(find.byKey(const Key('trip-ride-details')));
        await tester.pumpAndSettle();
        expect(find.byType(RideDetailsSheet), findsOneWidget);
        expect(find.byKey(const Key('details-cancel-ride')), findsOneWidget);
        Navigator.of(tester.element(find.byType(RideDetailsSheet))).pop();
        await tester.pumpAndSettle();

        // Cancel ride: asks why first.
        await tester.tap(find.byKey(const Key('trip-cancel-ride')));
        await tester.pumpAndSettle();
        expect(find.text('Please select a reason to cancel the ride'), findsOneWidget);
        await shell.teardown(tester);
      });
    }

    testWidgets('the ride code (Dec 2026): the id\'s last six, upper case, on the sheet; a tap copies it', (tester) async {
      _installPhone();
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      await shell.openScreen(tester, onRide: shell.ride(id: '6761a0b2c3d4e5f6a7b8c9d0'), override: _server);
      expect(rideCode('6761a0b2c3d4e5f6a7b8c9d0'), 'B8C9D0');
      expect(find.text('Ride code B8C9D0'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('trip-ride-code')));
      await tester.tap(find.byKey(const Key('trip-ride-code')));
      await tester.pump();
      expect(copied, 'B8C9D0');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
      await shell.teardown(tester);
    });

    testWidgets('a parcel: "Go to Pickup" alone in the bar (no details sheet there)', (tester) async {
      await shell.openScreen(tester, page: DeliveryProgressPage(ride: shell.ride(service: 'delivery', status: 'ongoing')));
      expect(find.byKey(const Key('trip-go-to')), findsOneWidget);
      expect(find.text('Go to Pickup'), findsOneWidget);
      expect(find.byKey(const Key('trip-ride-details')), findsNothing);
      await shell.teardown(tester);
    });
  });

  // ── 9 ──────────────────────────────────────────────────────────────────────
  group('9 the rider\'s name in full', () {
    for (final size in [shell.kSmall, shell.kCommon]) {
      testWidgets('"Chandrashekhar Balasubramanian" at ${size.width.round()} pt: no ellipsis', (tester) async {
        final overflows = await shell.openScreen(tester, onRide: shell.ride(), size: size);
        expect(overflows, isEmpty, reason: '$overflows');
        final name = find.byKey(const Key('trip-contact-name'));
        expect(tester.widget<Text>(name).data, 'Chandrashekhar Balasubramanian');
        final p = tester.renderObject<RenderParagraph>(name);
        expect(p.didExceedMaxLines, isFalse, reason: 'cut short');
        expect(p.size.height, lessThanOrEqualTo(2 * 16 * 1.2 + 1), reason: 'two lines at most');
        // Call and chat sit beside the second line, not beside the name.
        final nameRect = tester.getRect(name);
        for (final k in ['trip-call', 'trip-chat']) {
          final b = tester.getRect(find.byKey(Key(k)));
          expect(b.overlaps(nameRect), isFalse, reason: '$k over the name');
          expect(b.top, greaterThanOrEqualTo(nameRect.bottom - 0.5), reason: '$k under the name');
          expect(b.width, 40);
        }
        expect(p.constraints.maxWidth, greaterThan(size.width - 32 - 56 - 1),
            reason: 'the name has the whole row beside the photo');
        expect(find.byTooltip('Call rider'), findsOneWidget);
        expect(find.byTooltip('Message rider'), findsOneWidget);
        await shell.teardown(tester);
      });
    }
  });

  // ── 10 ─────────────────────────────────────────────────────────────────────
  group('10 the same layout once the ride has started', () {
    const shared = ['trip-phase-chip', 'trip-sos', 'map-controls', 'map-recenter', 'map-overview', 'map-voice',
        'trip-contact', 'trip-contact-name', 'trip-call', 'trip-chat', 'trip-action-bar', 'trip-go-to',
        'trip-ride-details'];

    void expectShared(WidgetTester tester, String when) {
      for (final k in shared) {
        expect(find.byKey(Key(k)), findsOneWidget, reason: '$k $when');
      }
      // Same order down the sheet: contact, the bar, then the action.
      final contact = tester.getRect(find.byKey(const Key('trip-contact')));
      final bar = tester.getRect(find.byKey(const Key('trip-action-bar')));
      expect(contact.bottom, lessThanOrEqualTo(bar.top), reason: when);
      final swipe = tester.getRect(find.byType(SwipeToConfirm).last);
      expect(bar.bottom, lessThanOrEqualTo(swipe.top), reason: when);
    }

    testWidgets('before and after the OTP: the same pieces, in the same places; only the content changes', (tester) async {
      _installPhone();
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: shell.ride(status: 'accepted'), log: log, override: _server);
      expectShared(tester, 'to pickup');
      expect(find.text('Go to Pickup'), findsOneWidget);
      expect(find.byKey(const Key('trip-cancel-ride')), findsOneWidget);
      final barBefore = tester.getRect(find.byKey(const Key('trip-action-bar')));

      await shell.act(() async {
        await tester.tap(find.byKey(const Key('start-with-otp')));
        await _pumpFor(tester, 500);
        await tester.enterText(find.byType(TextField), '4821');
        await tester.tap(find.text('Start'));
        await _pumpFor(tester, 1500);
      });
      expect(shell.posts(log, '/start').single.body['otp'], '4821');
      expectShared(tester, 'on ride');
      expect(find.text('Go to Drop'), findsOneWidget);
      expect(find.byKey(const Key('trip-cancel-ride')), findsNothing, reason: 'no cancel once started');
      expect(find.text('Enter OTP to start ride'), findsNothing);
      expect(_phase(tester), 'ON RIDE');
      final barAfter = tester.getRect(find.byKey(const Key('trip-action-bar')));
      expect(barAfter.width, barBefore.width, reason: 'the same bar');
      expect(barAfter.height, barBefore.height);
      await shell.teardown(tester);
    });

    testWidgets('a ride reopened mid-way has the same layout too', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'));
      expectShared(tester, 'reopened on ride');
      expect(find.text('Go to Drop'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ── 11 ─────────────────────────────────────────────────────────────────────
  group('11 the route line', () {
    const ahead = [LatLng(23.00, 72.50), LatLng(23.01, 72.51), LatLng(23.02, 72.51)];

    for (final night in [false, true]) {
      test('a dark casing under a brand core, round, ${night ? 'night' : 'day'}', () {
        final lines = {for (final l in routePolylines(ahead: ahead, night: night, zoom: 16.5)) l.polylineId.value: l};
        expect(lines.keys.toSet(), {'route_casing', 'route_core'});
        final casing = lines['route_casing']!, core = lines['route_core']!;
        expect(casing.width, greaterThan(core.width));
        // Thinner since Dec 2026 (client ask): a 1.5 px edge each side.
        expect(casing.width - core.width, greaterThanOrEqualTo(3), reason: 'an outline you can see on both sides');
        // Client ask (Dec 2026): a thin line — but still a road, not a thread.
        expect(core.width, inInclusiveRange(5, 8), reason: 'thin at the driving zoom, still readable');
        expect(casing.zIndex, lessThan(core.zIndex), reason: 'casing beneath the core');
        expect(casing.color.computeLuminance(), lessThan(core.color.computeLuminance()), reason: 'darker outline');
        expect(core.color, routeCoreColor(night));
        expect(casing.color, routeCasingColor(night));
        for (final l in [casing, core]) {
          expect(l.startCap, Cap.roundCap);
          expect(l.endCap, Cap.roundCap);
          expect(l.jointType, JointType.round, reason: 'no spikes at the bends');
          expect(l.patterns, isEmpty, reason: 'a road is a solid line');
          expect(l.points, ahead);
        }
      });
    }

    test('the night core is brighter than the day one (it must stand out on the dark map)', () {
      expect(routeCoreColor(true).computeLuminance(), greaterThan(routeCoreColor(false).computeLuminance()));
    });

    test('no route: the straight way there, dashed, thin and muted — never passing for a road', () {
      final direct = [const LatLng(23.0, 72.5), const LatLng(23.05, 72.55)];
      final lines = routePolylines(ahead: const [], night: false, zoom: 16.5, direct: direct);
      expect(lines.map((l) => l.polylineId.value), ['route_direct']);
      final d = lines.single;
      expect(d.patterns, isNotEmpty);
      expect(d.width, lessThan(routeWidthForZoom(16.5)));
      expect(d.color, isNot(routeCoreColor(false)));
      expect(d.points, direct);
      // With a route, never the dashed line.
      expect(routePolylines(ahead: ahead, night: false, zoom: 16.5, direct: direct).map((l) => l.polylineId.value),
          isNot(contains('route_direct')));
    });

    Future<Set<Polyline>> drawn(WidgetTester tester) async => tester.widget<GoogleMap>(find.byType(GoogleMap)).polylines;

    testWidgets('on the map: only the way still ahead is drawn', (tester) async {
      _installPhone();
      const dest = LatLng(23.03, 72.50);
      final route = [const LatLng(23.0, 72.5), const LatLng(23.01, 72.5), const LatLng(23.02, 72.5), dest];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(theme: AppTheme.light, home: Scaffold(body: NavMapPanel(
            leg: NavLeg(label: 'Drop', destLat: dest.latitude, destLng: dest.longitude), height: 700))));
        await tester.pump(const Duration(milliseconds: 300));
        await _gpsAt(tester, const LatLng(23.0, 72.5));
        await _gpsAt(tester, const LatLng(23.015, 72.5));     // half way
      }, () => MockClient((req) async => req.url.path.endsWith('/directions')
          ? http.Response(jsonEncode({'polyline': _encode(route), 'durationMin': 5, 'distanceKm': 3.3, 'steps': []}), 200)
          : http.Response('{}', 200)));
      final lines = {for (final l in await drawn(tester)) l.polylineId.value: l};
      expect(lines.keys.toSet(), {'route_casing', 'route_core'}, reason: 'no dimmed line for the road already driven');
      final core = lines['route_core']!;
      expect(core.points.first.latitude, greaterThan(23.005), reason: 'starts where the driver is, not at the start');
      expect(core.points.last, dest);
      expect(lines['route_casing']!.points, core.points);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('on the map in dark mode, with no route: the dashed line, night colours', (tester) async {
      _installPhone();
      const dest = LatLng(23.03, 72.50);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(theme: AppTheme.dark, home: Scaffold(body: NavMapPanel(
            leg: NavLeg(label: 'Drop', destLat: dest.latitude, destLng: dest.longitude), height: 700))));
        await tester.pump(const Duration(milliseconds: 300));
        await _gpsAt(tester, const LatLng(23.0, 72.5));
        await _gpsAt(tester, const LatLng(23.001, 72.5));
      }, () => MockClient((req) async => http.Response(jsonEncode({'error': 'No route found'}), 200)));
      final lines = await drawn(tester);
      expect(lines.map((l) => l.polylineId.value), ['route_direct']);
      expect(lines.single.color, routeDirectColor(true));
      expect(lines.single.points.last, dest);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  });

  // ── 23 ─────────────────────────────────────────────────────────────────────
  group('23 too far for "Arrived": start with the rider\'s OTP', () {
    Future<http.Response?> tooFar(http.Request req) async {
      if (req.url.path.endsWith('/arrived')) {
        return http.Response(jsonEncode({'error': 'x', 'code': 'TOO_FAR_FROM_PICKUP', 'distanceM': 130}), 409);
      }
      if (req.url.path.endsWith('/start')) return http.Response('{"success":true}', 200);
      return null;
    }

    Future<void> enterOtp(WidgetTester tester, String otp, {String action = 'Start'}) async {
      expect(find.text('Enter Ride OTP'), findsOneWidget);
      await tester.enterText(find.byType(TextField), otp);
      await tester.tap(find.text(action));
      await _pumpFor(tester, 1500);
    }

    testWidgets('TOO_FAR → "Start with OTP" → the start call with the OTP → on the ride', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: shell.ride(), log: log, override: tooFar);
      _map(tester).onPosition!(_north(_pickup, 90));
      await tester.pump();
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe when you have arrived');
        await _pumpFor(tester, 800);
      });
      expect(find.text('You are 130 m from the pickup. Reach within 100 m to mark arrived.'), findsOneWidget);
      final action = find.widgetWithText(SnackBarAction, 'Start with OTP');
      expect(action, findsOneWidget, reason: 'offered right where the refusal is');
      expect(shell.posts(log, '/start'), isEmpty, reason: 'nothing starts without the driver');
      await shell.act(() async {
        await tester.tap(action);
        await _pumpFor(tester, 500);
        await enterOtp(tester, '4821');
      });
      // 1.7.0: the start says the pickup face check was done (C1) and whether
      // the position is fake (C7).
      expect(shell.posts(log, '/rides/ride-1/start').single.body, {'otp': '4821', 'faceFlow': 'pickup', 'mocked': false});
      expect(shell.posts(log, '/arrived'), hasLength(1), reason: 'no second try at arriving');
      expect(_phase(tester), 'ON RIDE');
      expect(find.byWidgetPredicate((w) => w is SwipeToConfirm && w.label.startsWith('Swipe to')), findsOneWidget);
      expect(find.text('Go to Drop'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('the link under the arrive swipe: Cancel starts nothing; the OTP starts the ride', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: shell.ride(), log: log, override: tooFar);
      final link = find.byKey(const Key('start-with-otp'));
      expect(link, findsOneWidget);
      expect(find.text('Rider is with you? Start with OTP'), findsOneWidget);
      await shell.act(() async {
        await tester.tap(link);
        await _pumpFor(tester, 500);
        expect(find.text('Enter Ride OTP'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await _pumpFor(tester, 800);
      });
      expect(shell.posts(log, '/start'), isEmpty);
      expect(_phase(tester), 'TO PICKUP');
      await shell.act(() async {
        await tester.tap(link);
        await _pumpFor(tester, 500);
        await enterOtp(tester, '4821');
      });
      expect(shell.posts(log, '/start').single.body['otp'], '4821');
      expect(shell.posts(log, '/arrived'), isEmpty, reason: 'no arrival needed');
      expect(_phase(tester), 'ON RIDE');
      expect(link, findsNothing);
      await shell.teardown(tester);
    });

    testWidgets('a wrong OTP before arriving leaves the driver on the way — not "at the pickup"', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(), override: (req) async => req.url.path.endsWith('/start')
          ? http.Response(jsonEncode({'error': 'Invalid OTP', 'code': 'OTP_INVALID', 'attemptsLeft': 2}), 400)
          : null);
      await shell.act(() async {
        await tester.tap(find.byKey(const Key('start-with-otp')));
        await _pumpFor(tester, 500);
        await enterOtp(tester, '1111');
      });
      expect(find.text('Wrong OTP. 2 attempts left.'), findsOneWidget);
      expect(_phase(tester), 'TO PICKUP');
      expect(find.byKey(const Key('arrive-swipe')), findsOneWidget, reason: 'still on the way: the server has not recorded an arrival');
      expect(find.text('Enter OTP to start ride'), findsNothing);
      expect(find.byKey(const Key('start-with-otp')), findsOneWidget, reason: 'can try again');
      await shell.teardown(tester);
    });

    testWidgets('once arrived, the usual OTP button and no link', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(status: 'arrived'));
      expect(find.byKey(const Key('start-with-otp')), findsNothing);
      expect(find.text('Enter OTP to start ride'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('a parcel asks for the sender\'s pickup PIN', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(service: 'delivery'));
      expect(find.text('Sender is with you? Enter pickup PIN'), findsOneWidget);
      // 1.7.0: the pickup face check (C1) is asked first — none needed here.
      await shell.act(() async {
        await tester.tap(find.byKey(const Key('start-with-otp')));
        await _pumpFor(tester, 500);
      });
      expect(find.text('Enter Pickup PIN'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ── Dark + Hindi ───────────────────────────────────────────────────────────
  group('dark mode and Hindi at 320 pt', () {
    for (final status in ['accepted', 'ongoing']) {
      testWidgets('$status: Hindi words, dark surfaces, nothing overflows, the name in full', (tester) async {
        L10n.debugSet('hi');
        AppColors.dark = true;
        SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_theme_mode': 'dark'});
        final overflows = await shell.openScreen(tester, onRide: shell.ride(status: status),
            size: shell.kSmall, theme: AppTheme.dark, scroll: true);
        expect(overflows, isEmpty, reason: '$overflows');
        expect(AppColors.dark, isTrue);
        // Hindi.
        final place = status == 'accepted' ? hiRide['Pickup']! : hiRide['Drop']!;
        expect(find.text(hiRide['Go to {place}']!.replaceAll('{place}', place)), findsOneWidget);
        expect(find.text(hiRide['Ride details']!), findsOneWidget);
        expect(find.byTooltip(hiRide['Recenter']!), findsOneWidget);
        expect(find.byTooltip(hiRide['Fit route']!), findsOneWidget);
        if (status == 'accepted') {
          expect(find.text(hiRide['Rider is with you? Start with OTP']!), findsOneWidget);
          expect(find.text(hiRide['Cancel ride']!), findsOneWidget);
        } else {
          expect(find.text(hiRide['Cancel ride']!), findsNothing);
        }
        // Dark: the map buttons on the dark surface, the bar's tiles readable.
        expect(_buttonColor(tester, 'map-overview'), const Color(0xFF111A3A));
        expect(_buttonColor(tester, 'map-voice'), AppColors.white);
        final tileText = tester.widget<Text>(find.descendant(
            of: find.byKey(const Key('trip-ride-details')), matching: find.byType(Text)));
        expect(tileText.style?.color, AppColors.primaryLight, reason: 'the light brand blue on dark');
        // The name, still in full.
        expect(tester.renderObject<RenderParagraph>(find.byKey(const Key('trip-contact-name'))).didExceedMaxLines, isFalse);
        await shell.teardown(tester);
      });
    }

    test('every new string has Hindi, with its placeholders', () {
      for (final k in ['Rider is with you? Start with OTP', 'Sender is with you? Enter pickup PIN', 'Start with OTP',
          'Enter PIN', 'Go to {place}', 'Ride details', 'Cancel ride', 'Recenter', 'Fit route',
          'Mute voice guidance', 'Turn voice guidance on', 'You have reached {place}']) {
        expect(hiRide[k], isNotNull, reason: k);
      }
      expect('Go to {place}'.trf({'place': 'x'}), 'Go to x');
    });
  });
}
