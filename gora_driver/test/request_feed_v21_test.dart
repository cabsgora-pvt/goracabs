import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/logic/feed_status.dart';
import 'package:gora_driver/features/home/logic/home_map_feed.dart';
import 'package:gora_driver/features/home/logic/home_sounds.dart';
import 'package:gora_driver/features/home/logic/screen_awake.dart';
import 'package:gora_driver/features/home/logic/zone_border.dart';
import 'package:gora_driver/features/home/logic/zone_map.dart';
import 'package:gora_driver/features/home/pages/home_page.dart';
import 'package:gora_driver/features/home/pages/map_placeholder.dart';
import 'package:gora_driver/features/ride/logic/accept_outcome.dart';
import 'package:gora_driver/features/ride/logic/dismissed_requests.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/ride/pages/on_ride_page.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/features/wallet/widgets/add_balance_sheet.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/widgets/captain_ui/captain_ui.dart';
import 'package:gora_driver/services/online_seen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// v2.1 requests (client items 6, 13, 31, 33):
//  6  every service — taxi, rental, outstation (booked ahead), parcel (no
//     receiver), hire (no drop) — opens the full-screen request page from the
//     home poller, with the ringtone and buzz, shows its card, and accepts;
// 13  several requests at once, in the server's order (nearest pickup on top),
//     each with its own accept /
//     decline; taking one (or declining it) leaves the others up;
// 33  the driver's part is the headline, the tip ("+ ₹20 tip") and the toll per
//     km ("+ ₹35 toll") beside it, a two-way outstation's days and km;
// 31  the zone border: a brand-blue line, a soft glow, a faint tint.
// Plus: LOW_WALLET on accept (Add balance), SESSION_REVOKED never crashes.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => _calls.where((r) => _is(r, method, pathEnd)).toList();

// Per-test server state.
late List<Map<String, dynamic>> _pending;
Map<String, dynamic>? _active; // handed out once (the page's look after accept)
late FutureOr<http.Response?> Function(http.Request) _extra;
// Phone side.
final _device = <String>[];
var _signOuts = 0;

FutureOr<http.Response> _serve(http.Request req) async {
  _calls.add(req);
  final e = await _extra(req);
  if (e != null) return e;
  final p = req.url.path;
  if (p.endsWith('/auth/driver/profile')) {
    return _json({'driver': {'_id': 'd1', 'name': 'Suresh', 'status': 'approved', 'phone': '9800000000', 'rating': 4.8}});
  }
  if (p.endsWith('/auth/driver/wallet')) return _json({'balance': 500, 'transactions': []});
  if (p.endsWith('/rides/driver/summary')) {
    return _json({'today': 0, 'week': 0, 'todayRides': 0, 'totalRides': 0, 'todayDistance': 0});
  }
  if (p.endsWith('/rides/driver/active')) {
    final a = _active;
    _active = null;
    return _json({'ride': a});
  }
  if (p.endsWith('/rides/driver/pending')) return _json({'rides': _pending});
  if (p.endsWith('/rides/driver/history')) return _json({'rides': [], 'hasMore': false});
  if (p.endsWith('/auth/driver/zone-map')) return _json({'zone': null, 'neighbours': [], 'refreshSec': 180});
  if (p.endsWith('/auth/driver/peak-areas')) return _json({'window': 'none', 'cells': [], 'cellM': 500});
  if (p.endsWith('/driver-config')) return _json({'walletBlockEnabled': true, 'maxNegativeWallet': 500});
  if (p.endsWith('/banners/popup')) return _json({'popup': null});
  if (_is(req, 'POST', '/auth/driver/online')) {
    return _json({'success': true, 'isOnline': (jsonDecode(req.body) as Map)['isOnline'] == true});
  }
  final accept = RegExp(r'/rides/([^/]+)/accept$').firstMatch(p);
  if (req.method == 'POST' && accept != null) {
    // Taken: out of the pending feed, ours on /rides/driver/active.
    final id = accept.group(1)!;
    final row = _pending.firstWhere((r) => r['id'] == id, orElse: () => {'id': id});
    _pending = _pending.where((r) => r['id'] != id).toList();
    _active = {...row, 'status': 'accepted', 'riderPhone': '+919800000001'};
    return _json({'success': true, 'ride': {'_id': id, 'status': 'accepted'}});
  }
  if (req.method == 'POST' && p.endsWith('/reject')) return _json({'success': true});
  return _json({});
}

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => MockClient((r) async => _serve(r)));

final _now = DateTime.now();
String _iso(DateTime t) => t.toUtc().toIso8601String();

/// A feed row as GET /api/rides/driver/pending sends it.
Map<String, dynamic> _row(String id, {String service = 'taxi', Map<String, dynamic> extra = const {}}) => {
      'id': id, 'service': service, 'riderName': 'Rahul Mehta', 'vehicleType': 'Cab',
      'pickupAddress': 'Law Garden - Ellisbridge, Ahmedabad', 'dropAddress': 'Prahlad Nagar - Ahmedabad',
      'pickupLat': 23.0266, 'pickupLng': 72.5609, 'dropLat': 23.0120, 'dropLng': 72.5108,
      'fare': 150, 'tip': 0, 'totalFare': 150, 'distance': 6.2, 'duration': 18, 'paymentMode': 'cash',
      'status': 'pending', 'offeredToMe': false, 'pickupDistance': 1.2, 'pickupEtaMin': 4, 'stops': [],
      'tripType': 'one_way', 'numPassengers': 0, 'estDriverEarning': 120,
      ...extra,
    };

/// One request per service, each with what used to trip the app up.
final _services = <String, Map<String, dynamic> Function()>{
  'taxi': () => _row('t1', extra: {'tip': 20, 'totalFare': 170, 'estDriverEarning': 160}),
  // No drop at all.
  'rental': () => _row('r1', service: 'rental', extra: {
        'dropAddress': null, 'dropLat': null, 'dropLng': null, 'distance': null,
        'packageHours': 4, 'packageKm': 40, 'fare': 899, 'totalFare': 899, 'estDriverEarning': 720,
      }),
  // Booked five hours ahead, two-way, with the days and the km.
  'outstation': () => _row('o1', service: 'outstation', extra: {
        'cityFrom': 'Ahmedabad', 'cityTo': 'Surat', 'tripType': 'round_trip',
        'departureAt': _iso(_now.add(const Duration(hours: 5))),
        'scheduledAt': _iso(_now.add(const Duration(hours: 5))),
        'returnAt': _iso(_now.add(const Duration(days: 2))),
        'rtDays': 2, 'rtMinKm': 500, 'fare': 5200, 'totalFare': 5200, 'estDriverEarning': 4400,
      }),
  // A parcel with no receiver named.
  'delivery': () => _row('p1', service: 'delivery', extra: {
        'vehicleType': 'Bike', 'senderName': 'Asha', 'itemType': 'Documents', 'weightKg': 1,
        'fare': 90, 'totalFare': 90, 'estDriverEarning': 75,
      }),
  // A hire with no drop, starting in 20 minutes.
  'hire_driver': () => _row('h1', service: 'hire_driver', extra: {
        'dropAddress': '', 'dropLat': null, 'dropLng': null, 'distance': 0,
        'hireTotalHours': 8, 'transmission': 'manual', 'hireStartAt': _iso(_now.add(const Duration(minutes: 20))),
        'fare': 1200, 'totalFare': 1200, 'estDriverEarning': 960,
      }),
};

// ── harness ──────────────────────────────────────────────────────────────────
void _size(WidgetTester tester, [Size size = const Size(420, 1000)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The errors a test threw, without the missing-plugin noise of a host with
/// no audio / TTS plugins.
List<String> _errors(WidgetTester tester) {
  final out = <String>[];
  Object? e;
  while ((e = tester.takeException()) != null) {
    final s = e.toString();
    if (s.contains('MissingPluginException') || s.contains('No implementation found')) continue;
    out.add(s);
  }
  return out;
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 3));
  // Past any slow reply a test made the server give (15 s at most).
  await tester.pump(const Duration(seconds: 20));
  _errors(tester);
}

final _nav = GlobalKey<NavigatorState>();

/// The ride screen stand-in: which ride it was opened with.
final _tripRoute = <String, WidgetBuilder>{
  OnRidePage.route: (ctx) {
    final a = ModalRoute.of(ctx)!.settings.arguments as RideRequestModel;
    return Scaffold(body: Text('TRIP ${a.id} ${a.service} ${a.userPhone}'));
  },
};

Widget _app(Widget home, {ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          navigatorKey: _nav,
          theme: theme ?? AppTheme.light,
          routes: {...AppRoutes.routes, ..._tripRoute},
          home: home,
        ),
      ),
    );

/// Home, online (as after a restart while online): the poller is running.
Future<void> _homeOnline(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({
    'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(), 'bg_location_disclosure_seen': true, 'battery_opt_asked': true,
  });
  await tester.pumpWidget(_app(const HomePage()));
  await _pumpFor(tester, 1500);
  expect(find.text("You're online"), findsOneWidget);
}

/// The request page on its own over a plain "HOME", as the poller opens it
/// ([seed]: the rows it hands over).
Future<void> _openPage(WidgetTester tester, {List<Map<String, dynamic>>? seed, ThemeData? theme, int ms = 600}) async {
  await tester.pumpWidget(_app(const Scaffold(body: Text('HOME')), theme: theme));
  unawaited(_nav.currentState!.pushNamed(IncomingRequestsPage.route, arguments: seed));
  await _pumpFor(tester, ms);
}

Finder _card(String id) => find.byKey(ValueKey('dis_$id'));

/// The card's big money line as read: "₹160 + ₹55" (the driver's part, then
/// in green what comes on top).
String _headline(WidgetTester tester, String id) {
  final f = find.byWidgetPredicate((w) =>
      w is Text && (w.key == ValueKey('you_get_$id') || w.key == ValueKey('fare_only_$id')));
  return tester.widget<Text>(f).textSpan!.toPlainText();
}

/// What is left of a card's countdown (1 → 0), on its card and in the rail.
double _ring(WidgetTester tester, String id) => tester.widget<CircularProgressIndicator>(
    find.descendant(of: _card(id), matching: find.byKey(const ValueKey('decline_countdown_ring')))).value!;
double _railRing(WidgetTester tester, String id) =>
    tester.widget<CircularProgressIndicator>(find.byKey(ValueKey('rail_ring_$id'))).value!;
Finder _railEntry(String id) => find.byKey(ValueKey('rail_$id'));

Future<void> _slideAccept(WidgetTester tester, String id) async {
  final track = find.byKey(ValueKey('accept_$id'));
  expect(track, findsOneWidget);
  await tester.ensureVisible(track);
  await tester.pump();
  final rect = tester.getRect(track);
  final g = await tester.startGesture(Offset(rect.left + 29, rect.center.dy));
  for (var i = 0; i < 10; i++) {
    await g.moveBy(Offset(rect.width / 10, 0));
    await tester.pump(const Duration(milliseconds: 30));
  }
  await g.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _decline(WidgetTester tester, String id) async {
  final x = find.descendant(of: _card(id), matching: find.byIcon(Icons.close));
  await tester.ensureVisible(x);
  await tester.pump();
  await tester.tap(x);
  await tester.pump(const Duration(milliseconds: 300));
}

/// The request rang: the buzz started and the ringtone is going (for the top
/// card's service). A test host has no audio files to play; which file plays
/// (admin / bundled / the phone's alert) is covered in v150_contract_test.
bool get _rang => _device.contains('startVibration') && IncomingRequestsPage.ringingFor != null;

void main() {
  setUp(() {
    _calls.clear();
    _device.clear();
    _signOuts = 0;
    _pending = [];
    _active = null;
    _extra = (_) => null;
    L10n.debugSet('en');
    AppColors.dark = false;
    DismissedRequests.clear();
    RideShell.debugSetOpen(0);
    IncomingRequestsPage.debugSetOpen(0);
    IncomingRequestsPage.resetRingtoneCache();
    HomePage.resetRideResume();
    feedBlock.value = null;
    DriverApiService.onUnauthorized = () => _signOuts++;
    DriverApiService.resetUnauthorized();
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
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
    m.setMockMethodCallHandler(const MethodChannel('gora/device'), (c) async {
      _device.add(c.method);
      return null;
    });
    for (final ch in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global', 'flutter_tts']) {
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
    DriverApiService.onUnauthorized = null;
    RideShell.debugSetOpen(0);
    IncomingRequestsPage.debugSetOpen(0);
  });

  // ══ 6. Every service opens the request page from the home poller ═════════
  group('6 every service: the page opens by itself, rings, shows the card, accepts', () {
    for (final svc in _services.keys) {
      testWidgets(svc, (tester) async {
        _size(tester);
        final row = _services[svc]!();
        final id = row['id'] as String;
        await _withApi(() async {
          await _homeOnline(tester);
          expect(find.byType(IncomingRequestsPage), findsNothing);
          _pending = [row];
          // The poller looks every 4 s.
          await _pumpFor(tester, 4600);
          expect(find.byType(IncomingRequestsPage), findsOneWidget, reason: '$svc: the page opens by itself');
          expect(find.text('New ride request'), findsOneWidget);
          expect(_card(id), findsOneWidget);
          expect(_rang, isTrue, reason: '$svc: ringtone + buzz, never silent ($_device)');
          expect(IncomingRequestsPage.ringingFor, svc, reason: "the service's own ringtone");

          // What the card says for this service.
          switch (svc) {
            case 'taxi':
              expect(find.text('TAXI'), findsNothing, reason: 'a plain ride is not labelled');
              expect(_headline(tester, id), '₹140 + ₹20');
              expect(find.text('You get ≈'), findsOneWidget);
              expect(find.text('+ ₹20 tip'), findsOneWidget);
              expect(find.text('DROP'), findsOneWidget);
            case 'rental':
              expect(find.text('RENTAL'), findsOneWidget);
              expect(find.text('4 hr · 40 km'), findsOneWidget);
              expect(find.text('PICKUP'), findsOneWidget);
              expect(find.text('DROP'), findsNothing, reason: 'no "DROP 0 km" with no address');
            case 'outstation':
              expect(find.text('OUTSTATION'), findsOneWidget);
              expect(find.text('Ahmedabad → Surat'), findsOneWidget);
              expect(find.text('Two-way · 2 days'), findsOneWidget);
              expect(find.text('Min 500 km'), findsOneWidget);
              expect(find.byKey(const ValueKey('scheduled_o1')), findsOneWidget);
            case 'delivery':
              expect(find.text('PARCEL'), findsOneWidget);
              expect(find.text('Documents · 1 kg'), findsOneWidget);
            case 'hire_driver':
              expect(find.text('HIRE DRIVER'), findsOneWidget);
              expect(find.text('8 hr hire'), findsOneWidget);
              expect(find.text('Manual'), findsOneWidget);
              expect(find.text('DROP'), findsNothing);
          }

          await _slideAccept(tester, id);
          await _pumpFor(tester, 600);
          expect(_sent('POST', '/rides/$id/accept'), hasLength(1));
          if (svc == 'outstation') {
            // Booked for later: confirmed, back home; not driven to now.
            expect(find.byType(IncomingRequestsPage), findsNothing);
            expect(find.textContaining('Ride accepted for'), findsOneWidget);
            expect(find.textContaining('TRIP'), findsNothing);
          } else {
            expect(find.text('TRIP $id $svc +919800000001'), findsOneWidget, reason: '$svc: the ride screen opens');
            expect(find.byType(IncomingRequestsPage), findsNothing);
          }
          // Nothing reopens over it on the next polls.
          await _pumpFor(tester, 5000);
          expect(find.byType(IncomingRequestsPage), findsNothing);
          expect(_errors(tester), isEmpty);
        });
        await _teardown(tester);
      });
    }

    testWidgets('on the Rides tab too: the page opens over it', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _homeOnline(tester);
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('home_bottom_nav')), matching: find.text('Rides')));
        await _pumpFor(tester, 800);
        _pending = [_services['delivery']!()];
        await _pumpFor(tester, 4600);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(find.text('PARCEL'), findsOneWidget);
        expect(_rang, isTrue);
      });
      await _teardown(tester);
    });

    testWidgets('a row the app cannot read does not hide the others', (tester) async {
      _size(tester);
      await _withApi(() async {
        await _homeOnline(tester);
        _pending = [
          // A stop that is not an object (an old booking's odd value).
          _row('bad', service: 'delivery', extra: {'stops': ['Gate 2']}),
          _services['hire_driver']!(),
        ];
        await _pumpFor(tester, 4600);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(_card('h1'), findsOneWidget);
        expect(_card('bad'), findsNothing);
        expect(_rang, isTrue);
      });
      await _teardown(tester);
    });

    testWidgets("the poller's rows are on screen and ringing at once, before the page's own (slow) read", (tester) async {
      _size(tester);
      var feedReads = 0;
      _extra = (r) async {
        if (r.url.path.endsWith('/driver-config')) {
          await Future<void>.delayed(const Duration(seconds: 15));
          return _json({'ringtones': {}});
        }
        if (r.url.path.endsWith('/rides/driver/pending') && ++feedReads > 1) {
          await Future<void>.delayed(const Duration(seconds: 3));
          return _json({'rides': _pending});
        }
        return null;
      };
      await _withApi(() async {
        await _homeOnline(tester);
        feedReads = 0;
        _pending = [_services['taxi']!()];
        await _pumpFor(tester, 4100);
        await _pumpFor(tester, 300);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(find.byWidgetPredicate((w) => w is CircularProgressIndicator && w.value == null), findsNothing,
            reason: 'no spinner: the cards are there');
        expect(_card('t1'), findsOneWidget);
        expect(_rang, isTrue);
      });
      await _teardown(tester);
    });

    testWidgets('a slow driver-config read never holds the cards or the ringtone back', (tester) async {
      _size(tester);
      _pending = [_services['rental']!()];
      _extra = (r) async {
        if (!r.url.path.endsWith('/driver-config')) return null;
        await Future<void>.delayed(const Duration(seconds: 15));
        return _json({});
      };
      await _withApi(() async {
        await _openPage(tester, ms: 500); // no rows handed over: the page reads the feed
        expect(_card('r1'), findsOneWidget);
        expect(_rang, isTrue);
      });
      await _teardown(tester);
    });

    testWidgets('declined, with the reject call failing: the page does not come straight back', (tester) async {
      _size(tester);
      _extra = (r) => r.url.path.endsWith('/reject') ? _json({'error': 'Server error'}, 500) : null;
      await _withApi(() async {
        await _homeOnline(tester);
        _pending = [_services['taxi']!()];
        await _pumpFor(tester, 4600);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        await _decline(tester, 't1');
        await _pumpFor(tester, 600);
        expect(find.byType(IncomingRequestsPage), findsNothing);
        // Still in the feed (the reject did not get through): not reopened.
        await _pumpFor(tester, 9000);
        expect(find.byType(IncomingRequestsPage), findsNothing);
      });
      await _teardown(tester);
    });
  });

  // ══ 13. Several requests at once ══════════════════════════════════════════
  group('13 several requests', () {
    test('the feed: kept in the server\'s order (not re-sorted by age); a bad row skipped; declined / lapsed left out', () {
      final rows = [
        _row('old', extra: {'createdAt': _iso(_now.subtract(const Duration(minutes: 3)))}),
        _row('none1'),
        _row('new', extra: {'createdAt': _iso(_now.subtract(const Duration(seconds: 10)))}),
        _row('bad', extra: {'stops': [42]}),
        {'service': 'taxi'}, // no id
        _row('none2'),
        _row('mid', extra: {'createdAt': _iso(_now.subtract(const Duration(minutes: 1)))}),
        _row('declined'),
        _row('lapsed'),
        _row('new'), // twice in the feed
        'not a row',
      ];
      DismissedRequests.dismiss('lapsed');
      final ids = pendingRequestsOf(rows, skip: {'declined'}).map((p) => p.model.id).toList();
      expect(ids, ['old', 'none1', 'new', 'none2', 'mid'],
          reason: 'the server sorts the feed by pickup ETA; the newest is not moved up');
      expect(pendingRequestsOf(null), isEmpty);
      expect(pendingRequestsOf({'rides': rows}), isEmpty);
      final p = pendingRequestsOf([_row('x', extra: {'rtDays': 3})]).single;
      expect(p.raw['rtDays'], 3, reason: 'the feed row is kept for the ride screen');
    });

    testWidgets('three at once, in the server\'s order; declining one and taking one for later leave the rest', (tester) async {
      _size(tester, const Size(420, 2400));
      // The server's order (nearest pickup first), whatever their age.
      _pending = [
        _row('b', service: 'outstation', extra: {
          'createdAt': _iso(_now.subtract(const Duration(seconds: 5))),
          'departureAt': _iso(_now.add(const Duration(hours: 6))), 'cityFrom': 'Rajkot', 'cityTo': 'Morbi',
        }),
        _row('c', service: 'delivery', extra: {'createdAt': _iso(_now.subtract(const Duration(minutes: 1)))}),
        _row('a', extra: {'createdAt': _iso(_now.subtract(const Duration(minutes: 2)))}),
      ];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(find.text('3 new requests'), findsOneWidget);
        double top(String id) => tester.getTopLeft(_card(id)).dy;
        expect(top('b'), lessThan(top('c')), reason: 'the feed\'s first on top');
        expect(top('c'), lessThan(top('a')));
        // Each has its own accept and decline.
        for (final id in ['a', 'b', 'c']) {
          expect(find.byKey(ValueKey('accept_$id')), findsOneWidget);
          expect(find.descendant(of: _card(id), matching: find.byIcon(Icons.close)), findsOneWidget);
        }

        await _decline(tester, 'c');
        expect(_sent('POST', '/rides/c/reject'), hasLength(1));
        expect(_card('c'), findsNothing);
        expect(_card('a'), findsOneWidget);
        expect(_card('b'), findsOneWidget);
        expect(find.text('2 new requests'), findsOneWidget);

        // b is booked for later: taken, and a stays up to take as well.
        await _slideAccept(tester, 'b');
        await _pumpFor(tester, 600);
        expect(_sent('POST', '/rides/b/accept'), hasLength(1));
        expect(find.byType(IncomingRequestsPage), findsOneWidget, reason: 'the other request is still there');
        expect(_card('b'), findsNothing);
        expect(_card('a'), findsOneWidget);
        expect(find.text('New ride request'), findsOneWidget);
        expect(find.textContaining('Ride accepted for'), findsOneWidget);
        // A late feed read still listing b does not bring it back.
        _pending = [..._pending, _row('b', service: 'outstation')];
        await _pumpFor(tester, 5500);
        expect(_card('b'), findsNothing);
        expect(_card('a'), findsOneWidget);

        // Taking a ride for now opens it.
        await _slideAccept(tester, 'a');
        await _pumpFor(tester, 600);
        expect(find.text('TRIP a taxi +919800000001'), findsOneWidget);
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('a new request arriving on top keeps the cards below as they were (countdown)', (tester) async {
      _size(tester, const Size(420, 2000));
      _pending = [_row('a', extra: {'createdAt': _iso(_now.subtract(const Duration(seconds: 30)))})];
      await _withApi(() async {
        await _openPage(tester, seed: _pending, ms: 300);
        expect(_ring(tester, 'a'), greaterThan(0.95));
        // The server puts the new one first (its pickup is nearer).
        _pending = [_row('b', extra: {'createdAt': _iso(_now)}), ..._pending];
        await _pumpFor(tester, 5300);
        expect(_card('b'), findsOneWidget);
        expect(tester.getTopLeft(_card('b')).dy, lessThan(tester.getTopLeft(_card('a')).dy));
        // b starts full; a carries on (about 9 of its 15 s left), not back to full.
        expect(_ring(tester, 'b'), greaterThan(0.9));
        expect(_ring(tester, 'a'), inInclusiveRange(0.5, 0.7));
        // The rail shows the same two countdowns.
        expect(_railRing(tester, 'a'), closeTo(_ring(tester, 'a'), 0.001));
        expect(_railRing(tester, 'b'), closeTo(_ring(tester, 'b'), 0.001));
      });
      await _teardown(tester);
    });

    testWidgets('one card at a time is also the same list (no rebuild when a second arrives)', (tester) async {
      _size(tester);
      _pending = [_row('a')];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(find.byKey(const ValueKey('request_list')), findsOneWidget);
      });
      await _teardown(tester);
    });
  });

  // ══ 33. Tip, toll, two-way days ═══════════════════════════════════════════
  group('33 the money line', () {
    RideRequestModel m(Map<String, dynamic> extra) => RideRequestModel.fromJson(_row('x', extra: extra));

    test('the driver\'s part is the headline; tip and toll are added beside it, never counted twice', () {
      var r = requestMoney(m({'fare': 200, 'tip': 20, 'autoToll': 35, 'totalFare': 255, 'estDriverEarning': 215}));
      expect((r.headline, r.estimated, r.tip, r.toll), (160, true, 20, 35));
      r = requestMoney(m({'fare': 150, 'tip': 0, 'totalFare': 150, 'estDriverEarning': 120}));
      expect((r.headline, r.tip, r.toll), (120, 0, 0));
      // An older server: no estimate — the ride fare, with the same extras.
      r = requestMoney(m({'fare': 142, 'tip': 20, 'totalFare': 162, 'estDriverEarning': null}));
      expect((r.headline, r.estimated, r.tip), (142, false, 20));
      // estEarning is read too.
      r = requestMoney(m({'estDriverEarning': null, 'estEarning': 99}));
      expect((r.headline, r.estimated), (99, true));
      // Never below zero.
      expect(requestMoney(m({'tip': 50, 'estDriverEarning': 30})).headline, 0);
      expect(plusTipText(20), '+ ₹20 tip');
      expect(plusTollText(34.6), '+ ₹35 toll');
    });

    test('two-way outstation: the days and the km, only when sent', () {
      List<String> facts(Map<String, dynamic> extra) =>
          requestFacts(m({'service': 'outstation', 'tripType': 'round_trip', ...extra})).map((f) => f.text).toList();
      expect(facts({'rtDays': 2, 'rtMinKm': 500}), ['Two-way · 2 days', 'Min 500 km']);
      expect(facts({'rtDays': 1}), ['Two-way · 1 day']);
      expect(facts({'rtDays': 1.5, 'rtMinKm': 375.0}), ['Two-way · 1.5 days', 'Min 375 km']);
      expect(facts({}), ['Two-way'], reason: 'nothing sent: as before');
      expect(facts({'rtDays': null, 'rtMinKm': 'x'}), ['Two-way']);
      expect(requestFacts(m({'rtDays': 2})).map((f) => f.text), isEmpty, reason: 'one-way: no days');
    });

    testWidgets('the card: "₹160 + ₹55" big, the extra green, then "+ ₹20 tip" "+ ₹35 toll"', (tester) async {
      _size(tester);
      _pending = [_row('r1', extra: {'fare': 200, 'tip': 20, 'autoToll': 35, 'totalFare': 255, 'estDriverEarning': 215})];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        final big = tester.widget<Text>(find.byKey(const ValueKey('you_get_r1')));
        expect(big.textSpan!.toPlainText(), '₹160 + ₹55');
        expect(big.style!.fontSize, greaterThanOrEqualTo(30), reason: 'still the headline');
        final spans = (big.textSpan! as TextSpan).children!.cast<TextSpan>();
        expect(spans.first.style?.color, isNot(AppColors.green), reason: "the driver's part in ink");
        expect(spans.last.text, ' + ₹55');
        expect(spans.last.style!.color, AppColors.green);
        expect(find.text('You get ≈'), findsOneWidget, reason: 'what the figure is, small above it');
        expect(tester.widget<Text>(find.byKey(const ValueKey('tip_r1'))).data, '+ ₹20 tip');
        expect(tester.widget<Text>(find.text('+ ₹20 tip')).style!.color, AppColors.green);
        expect(tester.widget<Text>(find.byKey(const ValueKey('toll_r1'))).data, '+ ₹35 toll');
        // Not the rider's price.
        expect(find.textContaining('₹255'), findsNothing);
        expect(find.textContaining('₹215'), findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('no tip, no toll: no chips', (tester) async {
      _size(tester);
      _pending = [_row('r2')];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(_headline(tester, 'r2'), '₹120', reason: 'nothing on top: no "+ ₹0"');
        expect(find.text('You get ≈'), findsOneWidget);
        expect(find.byKey(const ValueKey('tip_r2')), findsNothing);
        expect(find.byKey(const ValueKey('toll_r2')), findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('320 px, dark, Hindi: chips, two-way days, a parcel — no overflow', (tester) async {
      _size(tester, const Size(320, 640));
      L10n.debugSet('hi');
      AppColors.dark = true;
      _pending = [
        _row('o9', service: 'outstation', extra: {
          'createdAt': _iso(_now),
          'cityFrom': 'Ahmedabad', 'cityTo': 'Mount Abu', 'tripType': 'round_trip', 'rtDays': 3, 'rtMinKm': 750,
          'fare': 6000, 'tip': 120, 'autoToll': 340, 'totalFare': 6460, 'estDriverEarning': 5560,
          'pickupAddress': 'Iscon Cross Road, Satellite - Sarkhej Gandhinagar Highway, Ahmedabad 380015',
        }),
        _row('p9', service: 'delivery', extra: {'itemType': 'Electronics', 'weightKg': 2.5, 'isFragile': true, 'codAmount': 2500}),
      ];
      await _withApi(() async {
        await _openPage(tester, seed: _pending, theme: AppTheme.dark);
        expect(_headline(tester, 'o9'), '₹5100 + ₹460');
        expect(find.text('आपको मिलेंगे ≈'), findsOneWidget);
        expect(find.text('+ ₹120 टिप'), findsOneWidget);
        expect(find.text('+ ₹340 टोल'), findsOneWidget);
        expect(find.text('आना-जाना · 3 दिन'), findsOneWidget);
        expect(find.text('कम से कम 750 km'), findsOneWidget);
        expect(find.text('2 नई रिक्वेस्ट'), findsOneWidget);
        // The dark card, not a white slab.
        final card = tester.widget<Container>(find.descendant(of: _card('o9'), matching: find.byType(Container)).first);
        expect((card.decoration as BoxDecoration).color, Cap.surface);
        expect(Cap.surface, isNot(Colors.white));
        await tester.scrollUntilVisible(find.byKey(const ValueKey('accept_p9')), 300,
            scrollable: find.descendant(of: find.byKey(const ValueKey('request_list')), matching: find.byType(Scrollable)));
        await _pumpFor(tester, 300);
        expect(find.text('पार्सल'), findsOneWidget);
        final errs = _errors(tester);
        expect(errs.where((e) => e.contains('overflowed')), isEmpty, reason: errs.join('\n'));
        expect(errs, isEmpty);
      });
      await _teardown(tester);
    });

    test('every new line has Hindi', () {
      for (final k in [
        '+ ₹{n} tip', '+ ₹{n} toll', 'Two-way · 1 day', 'Two-way · {n} days', 'Min {n} km',
        'Needs ₹{min} · your wallet has ₹{bal}', 'Add money to your wallet to take this ride.',
        'Low wallet balance', 'Add balance', 'Not now', 'Money added. Wallet balance ₹{amount}',
      ]) {
        expect(hiStrings[k], isNotNull, reason: k);
        expect(hiStrings[k]!.toLowerCase().contains('trip'), isFalse);
      }
    });
  });

  // ══ 34. The short card, and a rail for several requests ═══════════════════
  group('34 the short card and the rail', () {
    Color sideOf(WidgetTester tester, String id) => (tester.widget<Material>(
            find.descendant(of: _railEntry(id), matching: find.byType(Material)).first).shape! as RoundedRectangleBorder)
        .side
        .color;

    testWidgets('no seconds, no bar, no Cash / Online line; the ring round the X is red', (tester) async {
      _size(tester);
      _pending = [_row('c1'), _row('c2', extra: {'paymentMode': 'online'})];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(_card('c1'), findsOneWidget);
        expect(_card('c2'), findsOneWidget);
        expect(find.byWidgetPredicate((w) => w is Text && RegExp(r'^\d+\s?s$').hasMatch(w.data ?? '')), findsNothing,
            reason: 'no "12s"');
        expect(find.byType(LinearProgressIndicator), findsNothing, reason: 'no bar across the top');
        for (final t in ['Cash — collect from rider', 'Paid online', 'Paid from wallet']) {
          expect(find.text(t), findsNothing, reason: t);
        }
        expect(find.byIcon(Icons.payments_outlined), findsNothing);
        await _pumpFor(tester, 9000);
        for (final id in ['c1', 'c2']) {
          final ring = tester.widget<CircularProgressIndicator>(
              find.descendant(of: _card(id), matching: find.byKey(const ValueKey('decline_countdown_ring'))));
          expect(ring.color, AppColors.red, reason: 'red all the way, not only at the end');
          expect(ring.value, lessThan(0.5));
        }
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('it keeps what defines the job, not the rider\'s rating or the head count', (tester) async {
      _size(tester);
      final row = _row('f1', extra: {
        'riderRating': 4.8, 'numPassengers': 3, 'stops': [{'address': 'Stop A'}, {'address': 'Stop B'}],
      });
      _pending = [row];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(find.text('2 stops'), findsOneWidget);
        expect(find.text('4.8'), findsNothing);
        expect(find.text('3 passengers'), findsNothing);
      });
      final r = RideRequestModel.fromJson(row);
      expect(requestFacts(r).map((f) => f.text), ['4.8', '2 stops', '3 passengers'], reason: 'the full list is unchanged');
      expect(requestFacts(r, brief: true).map((f) => f.text), ['2 stops']);
      await _teardown(tester);
    });

    testWidgets('the route: the km big, PICKUP / DROP small beside it, an arrow down to the drop', (tester) async {
      _size(tester);
      _pending = [_row('k1')];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        final pick = find.textContaining('1.2 Km');
        final drop = find.text('6.2 Km');
        expect(pick, findsOneWidget);
        expect(drop, findsOneWidget);
        for (final f in [pick, drop]) {
          expect(tester.widget<Text>(f).style!.fontSize, greaterThanOrEqualTo(18), reason: 'the heading');
        }
        final pl = tester.getRect(find.text('PICKUP'));
        final dl = tester.getRect(find.text('DROP'));
        expect(pl.left, greaterThan(tester.getRect(pick).right), reason: 'beside the km, after it');
        expect(dl.left, greaterThan(tester.getRect(drop).right));
        final arrow = tester.getCenter(find.byKey(const ValueKey('route_arrow')));
        expect(arrow.dy, greaterThan(tester.getCenter(pick).dy));
        expect(arrow.dy, lessThan(tester.getRect(find.textContaining('Prahlad Nagar')).bottom));
      });
      await _teardown(tester);
    });

    testWidgets('a rental (no drop): only the pickup, no arrow', (tester) async {
      _size(tester);
      _pending = [_services['rental']!()];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(find.byKey(const ValueKey('route_arrow')), findsNothing);
        expect(find.text('PICKUP'), findsOneWidget);
        expect(find.text('DROP'), findsNothing);
      });
      await _teardown(tester);
    });

    testWidgets('several requests: a rail on the left, an entry per card in the same order, its ring, ₹ and green extra',
        (tester) async {
      _size(tester);
      _pending = [
        _row('a', extra: {'createdAt': _iso(_now.subtract(const Duration(seconds: 20)))}),
        _row('b', extra: {
          'fare': 200, 'tip': 20, 'autoToll': 35, 'totalFare': 255, 'estDriverEarning': 215, 'createdAt': _iso(_now),
        }),
      ];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(find.byKey(const ValueKey('request_rail')), findsOneWidget);
        for (final id in ['a', 'b']) {
          expect(_railEntry(id), findsOneWidget);
          expect(tester.getRect(_railEntry(id)).right, lessThanOrEqualTo(tester.getRect(_card(id)).left), reason: id);
        }
        final railOrder = tester.getTopLeft(_railEntry('b')).dy < tester.getTopLeft(_railEntry('a')).dy;
        final cardOrder = tester.getTopLeft(_card('b')).dy < tester.getTopLeft(_card('a')).dy;
        expect(railOrder, cardOrder, reason: 'the rail lists them as the cards are');
        expect(tester.widget<Text>(find.byKey(const ValueKey('rail_amount_b'))).data, '₹160');
        final extra = tester.widget<Text>(find.byKey(const ValueKey('rail_extra_b')));
        expect(extra.data, '+ ₹55');
        expect(extra.style!.color, AppColors.green);
        expect(tester.widget<Text>(find.byKey(const ValueKey('rail_amount_a'))).data, '₹120');
        expect(find.byKey(const ValueKey('rail_extra_a')), findsNothing, reason: 'nothing on top: no "+ ₹0"');
        // The entry's ring is its card's own countdown, in red.
        await _pumpFor(tester, 3000);
        for (final id in ['a', 'b']) {
          expect(_railRing(tester, id), closeTo(_ring(tester, id), 0.001), reason: id);
          expect(_railRing(tester, id), lessThan(0.9), reason: id);
          expect(tester.widget<CircularProgressIndicator>(find.byKey(ValueKey('rail_ring_$id'))).color, AppColors.red);
        }
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('a tap on an entry brings its card into view and marks the entry', (tester) async {
      _size(tester, const Size(420, 760));
      _pending = [for (final id in ['a', 'b', 'c', 'd']) _row(id)];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        // Cards below the screen are built too (their countdowns run), so they
        // are found off stage.
        Finder anyCard(String id) => find.byKey(ValueKey('dis_$id'), skipOffstage: false);
        final ids = ['a', 'b', 'c', 'd']
          ..sort((x, y) => tester.getTopLeft(anyCard(x)).dy.compareTo(tester.getTopLeft(anyCard(y)).dy));
        final top = ids.first, bottom = ids.last;
        expect(tester.getTopLeft(anyCard(bottom)).dy, greaterThan(760), reason: 'below the screen to begin with');
        expect(_card(bottom), findsNothing, reason: 'off stage');
        expect(sideOf(tester, top), Cap.ink, reason: 'the top one is marked to begin with');
        expect(sideOf(tester, bottom), Cap.divider);
        await tester.tap(_railEntry(bottom));
        await _pumpFor(tester, 500);
        final card = tester.getRect(_card(bottom));
        final list = tester.getRect(find.byKey(const ValueKey('request_list')));
        expect(card.top, greaterThanOrEqualTo(list.top - 0.5));
        expect(card.top, lessThan(list.bottom - 100), reason: 'in view');
        expect(sideOf(tester, bottom), Cap.ink);
        expect(sideOf(tester, top), Cap.divider);
        // Nothing was accepted or declined by the tap.
        expect(_sent('POST', '/rides/$bottom/accept'), isEmpty);
        expect(_sent('POST', '/rides/$bottom/reject'), isEmpty);
        expect(_card(bottom), findsOneWidget);
      });
      await _teardown(tester);
    });

    for (final c in [(const Size(420, 1000), 1, 'one request'), (const Size(340, 1000), 2, 'a phone under 360 wide')]) {
      testWidgets('${c.$3}: no rail, the card keeps the width', (tester) async {
        _size(tester, c.$1);
        _pending = [for (var i = 0; i < c.$2; i++) _row('n$i')];
        await _withApi(() async {
          await _openPage(tester, seed: _pending);
          expect(find.byKey(const ValueKey('request_rail')), findsNothing);
          expect(tester.getTopLeft(_card('n0')).dx, 12);
          expect(tester.getTopRight(_card('n0')).dx, c.$1.width - 12);
        });
        await _teardown(tester);
      });
    }

    testWidgets('a declined request leaves the rail; with one left, the rail goes', (tester) async {
      _size(tester);
      _pending = [_row('a'), _row('b'), _row('c')];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        expect(_railEntry('c'), findsOneWidget);
        await _decline(tester, 'c');
        expect(_railEntry('c'), findsNothing);
        expect(_railEntry('a'), findsOneWidget);
        expect(_railEntry('b'), findsOneWidget);
        await _decline(tester, 'b');
        expect(find.byKey(const ValueKey('request_rail')), findsNothing);
        expect(_card('a'), findsOneWidget);
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('360 px, dark, Hindi: rail and cards side by side, no overflow', (tester) async {
      _size(tester, const Size(360, 740));
      L10n.debugSet('hi');
      AppColors.dark = true;
      _pending = [
        _row('o9', service: 'outstation', extra: {
          'cityFrom': 'Ahmedabad', 'cityTo': 'Mount Abu', 'tripType': 'round_trip', 'rtDays': 3, 'rtMinKm': 750,
          'fare': 16000, 'tip': 120, 'autoToll': 1340, 'totalFare': 17460, 'estDriverEarning': 15560,
          'departureAt': _iso(_now.add(const Duration(hours: 5))),
          'scheduledAt': _iso(_now.add(const Duration(hours: 5))),
          'pickupAddress': 'Iscon Cross Road, Satellite - Sarkhej Gandhinagar Highway, Ahmedabad 380015',
        }),
        _row('p9', service: 'delivery', extra: {'itemType': 'Electronics', 'weightKg': 2.5, 'isFragile': true, 'codAmount': 2500}),
        _services['rental']!(),
      ];
      await _withApi(() async {
        await _openPage(tester, seed: _pending, theme: AppTheme.dark);
        expect(find.byKey(const ValueKey('request_rail')), findsOneWidget);
        expect(find.text('आपको मिलेंगे ≈'), findsWidgets);
        for (final id in ['o9', 'p9', 'r1']) {
          await tester.tap(_railEntry(id));
          await _pumpFor(tester, 400);
          expect(_card(id), findsOneWidget);
        }
        final errs = _errors(tester);
        expect(errs.where((e) => e.contains('overflowed')), isEmpty, reason: errs.join('\n'));
        expect(errs, isEmpty);
      });
      await _teardown(tester);
    });

    test('the new caption has Hindi', () {
      expect(hiStrings['You get ≈'], 'आपको मिलेंगे ≈');
      expect(hiStrings['Ride fare'], isNotNull);
    });
  });

  // ══ Accept refusals from the new backend ══════════════════════════════════
  group('accept: LOW_WALLET and SESSION_REVOKED', () {
    test('LOW_WALLET keeps the card and carries the amounts; a 401 closes the page', () {
      final o = acceptOutcome({
        'error': 'Keep at least ₹300 in your wallet to take parcel rides.', 'code': 'LOW_WALLET',
        'minWallet': 300, 'walletBalance': 120, '_status': 403,
      });
      expect(o.action, AcceptAction.keepCard);
      expect(o.lowWallet, isTrue);
      expect(o.message, 'Keep at least ₹300 in your wallet to take parcel rides.', reason: "the server's words");
      expect((o.minWallet, o.walletBalance), (300, 120));
      expect(acceptOutcome({'code': 'LOW_WALLET', '_status': 403}).message, 'Add money to your wallet to take this ride.');
      final s = acceptOutcome({'error': 'Signed in on another phone', 'code': 'SESSION_REVOKED', '_status': 401});
      expect(s.action, AcceptAction.closeAll);
      expect(s.lowWallet, isFalse);
      // Nothing else moved.
      expect(acceptOutcome({'error': 'x', 'code': 'WALLET_BLOCKED', '_status': 403}).action, AcceptAction.closeAll);
      expect(acceptOutcome({'error': 'x', 'code': 'RIDE_TAKEN', '_status': 409}).action, AcceptAction.dropCard);
    });

    testWidgets('LOW_WALLET: the server\'s words, the amounts, "Add balance" opens the top-up; the card stays', (tester) async {
      _size(tester);
      _pending = [_services['delivery']!()];
      _extra = (r) => r.url.path.endsWith('/rides/p1/accept')
          ? _json({'error': 'Keep at least ₹300 in your wallet to take parcel rides.', 'code': 'LOW_WALLET',
              'minWallet': 300, 'walletBalance': 120}, 403)
          : null;
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        await _slideAccept(tester, 'p1');
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('low_wallet_dialog')), findsOneWidget);
        expect(find.text('Low wallet balance'), findsOneWidget);
        expect(find.text('Keep at least ₹300 in your wallet to take parcel rides.'), findsOneWidget);
        expect(find.text('Needs ₹300 · your wallet has ₹120'), findsOneWidget);
        expect(_signOuts, 0, reason: 'a 403 about the wallet never signs out');
        await tester.tap(find.byKey(const ValueKey('low_wallet_add')));
        await _pumpFor(tester, 800);
        expect(find.byType(AddBalanceSheet), findsOneWidget);
        // Back from the sheet: the request is still there to slide again.
        Navigator.of(tester.element(find.byType(AddBalanceSheet))).pop();
        await _pumpFor(tester, 600);
        expect(find.byType(IncomingRequestsPage), findsOneWidget);
        expect(_card('p1'), findsOneWidget);
        expect(find.byKey(const ValueKey('accept_p1')), findsOneWidget);
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('"Not now": the dialog closes, the request stays', (tester) async {
      _size(tester);
      _pending = [_services['taxi']!()];
      _extra = (r) => r.url.path.endsWith('/accept')
          ? _json({'error': 'Keep ₹200 in your wallet for taxi rides.', 'code': 'LOW_WALLET'}, 403)
          : null;
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        await _slideAccept(tester, 't1');
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('low_wallet_amounts')), findsNothing, reason: 'no amounts sent');
        await tester.tap(find.text('Not now'));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('low_wallet_dialog')), findsNothing);
        expect(_card('t1'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('SESSION_REVOKED on accept: no crash, the page closes', (tester) async {
      _size(tester);
      _pending = [_services['taxi']!()];
      _extra = (r) => r.url.path.endsWith('/accept')
          ? _json({'error': 'You signed in on another phone', 'code': 'SESSION_REVOKED'}, 401)
          : null;
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        await _slideAccept(tester, 't1');
        await _pumpFor(tester, 600);
        expect(find.byType(IncomingRequestsPage), findsNothing);
        expect(find.text('HOME'), findsOneWidget);
        expect(_signOuts, 1, reason: 'the app-wide sign-out is left to its handler');
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('SESSION_REVOKED on the feed: home stays up, no page, no crash', (tester) async {
      _size(tester);
      _extra = (r) => r.url.path.endsWith('/rides/driver/pending')
          ? _json({'error': 'Session ended', 'code': 'SESSION_REVOKED'}, 401)
          : null;
      await _withApi(() async {
        await _homeOnline(tester);
        await _pumpFor(tester, 5000);
        expect(find.byType(IncomingRequestsPage), findsNothing);
        expect(find.text("You're online"), findsOneWidget);
        expect(_errors(tester), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('a page open when the feed starts failing keeps its cards (they still count down)', (tester) async {
      _size(tester);
      _pending = [_services['taxi']!()];
      await _withApi(() async {
        await _openPage(tester, seed: _pending);
        _extra = (r) => r.url.path.endsWith('/rides/driver/pending') ? _json({'error': 'Bad gateway'}, 502) : null;
        await _pumpFor(tester, 5500);
        expect(_card('t1'), findsOneWidget);
      });
      await _teardown(tester);
    });
  });

  // ══ 31. The zone border ═══════════════════════════════════════════════════
  // Like ride apps draw their zones: a bold jagged line, no fill.
  group('31 zone border', () {
    const sq = [LatLng(23.0, 72.5), LatLng(23.0, 72.6), LatLng(23.1, 72.6), LatLng(23.1, 72.5)];
    const map = ZoneMapData(zone: ZoneShape('z1', 'Ahmedabad', sq), neighbours: [ZoneShape('z2', 'Gandhinagar', sq)]);

    // Metres from [p] to the nearest edge of [poly] (flat-earth, city size).
    double toBorderM(LatLng p, List<LatLng> poly) {
      final mLng = 111320.0 * math.cos(p.latitude * math.pi / 180);
      var best = double.infinity;
      for (var i = 0; i < poly.length; i++) {
        final a = poly[i], b = poly[(i + 1) % poly.length];
        final ax = (a.longitude - p.longitude) * mLng, ay = (a.latitude - p.latitude) * 110574;
        final bx = (b.longitude - p.longitude) * mLng, by = (b.latitude - p.latitude) * 110574;
        final dx = bx - ax, dy = by - ay;
        final t = ((-ax * dx - ay * dy) / (dx * dx + dy * dy)).clamp(0.0, 1.0);
        best = math.min(best, math.sqrt(math.pow(ax + t * dx, 2) + math.pow(ay + t * dy, 2)));
      }
      return best;
    }

    bool inside(LatLng p, List<LatLng> poly) {
      var c = false;
      for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
        final a = poly[i], b = poly[j];
        if ((a.latitude > p.latitude) != (b.latitude > p.latitude) &&
            p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude) {
          c = !c;
        }
      }
      return c;
    }

    test('the jagged ring: closed, teeth alternate in/out, never far from the real border', () {
      final ring = zigzagRing(sq);
      expect(ring.first, ring.last, reason: 'closed');
      final teeth = ring.length - 1;
      expect(teeth.isEven, isTrue, reason: 'the last tooth meets the first');
      final step = zigzagStepFor(11.1e3 * 10.2e3);
      expect(teeth, inInclusiveRange(120, 160), reason: '≈ 42 km of border ÷ ≈ 304 m');
      final reach = zigzagReach(step);
      var alternated = 0;
      for (var k = 0; k < teeth; k++) {
        final d = toBorderM(ring[k], sq);
        expect(d, lessThan(reach * 1.1), reason: 'tooth $k strays $d m');
        // Away from the corners every tooth sits off the line, alternately.
        final next = ring[(k + 1) % teeth];
        if (d > reach * 0.9 && toBorderM(next, sq) > reach * 0.9) {
          expect(inside(ring[k], sq), isNot(inside(next, sq)), reason: 'tooth $k');
          alternated++;
        }
      }
      expect(alternated, greaterThan(teeth * 0.9), reason: 'checked along the sides');
      expect(reach, lessThan(100), reason: 'a driver near the edge is never shown far inside or outside');
      // An open or closed input gives the same ring.
      expect(zigzagRing([...sq, sq.first]), ring);
      // Fixed step: the teeth follow it.
      expect(zigzagRing(sq, stepM: 1000).length - 1, inInclusiveRange(40, 46));
      // Whatever the step (≈ 42.6 km ÷ 900 m = 47 would be odd), the tooth
      // count is even, so the seam has no two teeth on the same side.
      for (var s = 900.0; s <= 1500; s += 37) {
        expect((zigzagRing(sq, stepM: s).length - 1).isEven, isTrue, reason: 'step $s m');
      }
    });

    test('step: a 35th of the zone\'s width, 150–800 m; tiny zones stay plain; junk is empty', () {
      expect(zigzagStepFor(21e3 * 21e3), closeTo(600, 0.01));
      expect(zigzagStepFor(1e3 * 1e3), 150);
      expect(zigzagStepFor(100e3 * 100e3), 800);
      expect(zigzagReach(800), lessThan(240), reason: 'even the biggest teeth stay close to the real border');
      const tiny = [LatLng(23.0, 72.5), LatLng(23.0, 72.503), LatLng(23.003, 72.503)];
      expect(zigzagRing(tiny), [...tiny, tiny.first], reason: 'too small for 12 teeth: the plain border');
      expect(zigzagRing(const [LatLng(23, 72), LatLng(23.1, 72)]), isEmpty);
      expect(zigzagRing(const []), isEmpty);
      expect(zigzagRing(const [LatLng(23, 72), LatLng(23, 72), LatLng(23, 72)]), isEmpty, reason: 'no border to draw');
    });

    test('own zone bold black (near-white at night), neighbours thinner grey; no fill, no glow', () {
      for (final dark in [false, true]) {
        final c = zoneColors(dark: dark);
        expect(c.own.computeLuminance(), dark ? greaterThan(0.8) : lessThan(0.01), reason: dark ? 'visible on the night map' : 'black');
        final lines = zoneBorders(map, own: c.own, other: c.other);
        expect(lines.map((l) => l.polylineId.value).toSet(), {'zone_own', 'zone_z2'});
        final own = lines.singleWhere((l) => l.polylineId.value == 'zone_own');
        final next = lines.singleWhere((l) => l.polylineId.value == 'zone_z2');
        expect(own.color, c.own);
        expect(own.width, 4);
        expect(own.jointType, JointType.mitered, reason: 'sharp teeth');
        expect(own.points, zigzagRing(sq));
        expect(own.zIndex, greaterThan(next.zIndex), reason: 'own zone on top');
        expect(next.width, lessThan(own.width));
        expect(next.color.withValues(alpha: 1), c.other);
        expect(next.color.a, lessThan(1));
      }
      expect(zoneBorders(null, own: Colors.black, other: Colors.grey), isEmpty);
      expect(zoneBorders(const ZoneMapData(), own: Colors.black, other: Colors.grey), isEmpty);
      // The own zone listed among the neighbours too is drawn once.
      const dup = ZoneMapData(zone: ZoneShape('z1', 'Ahmedabad', sq), neighbours: [ZoneShape('z1', 'Ahmedabad', sq)]);
      expect(zoneBorders(dup, own: Colors.black, other: Colors.grey).map((l) => l.polylineId.value), ['zone_own']);
      // Worked out once per zone shape.
      final z = map.zone!;
      expect(identical(zoneBorderRing(z), zoneBorderRing(z)), isTrue);
    });

    for (final dark in [false, true]) {
      testWidgets('on the home map (${dark ? 'dark' : 'light'}): the jagged border, no zone polygons', (tester) async {
        _size(tester);
        final feed = HomeMapFeed(
          zoneMapApi: ({lat, lng}) async => {
            'zone': {'id': 'z1', 'name': 'Ahmedabad', 'polygon': [for (final p in sq) {'lat': p.latitude, 'lng': p.longitude}]},
            'neighbours': [], 'refreshSec': 180,
          },
          peakApi: () async => {'window': 'none', 'cells': [], 'cellM': 500},
        )..start();
        await tester.pumpWidget(MaterialApp(
          theme: dark ? AppTheme.dark : AppTheme.light,
          home: Scaffold(body: MapPlaceholder(feed: feed)),
        ));
        await _pumpFor(tester, 300);
        final gmap = tester.widget<GoogleMap>(find.byType(GoogleMap));
        expect(gmap.polygons, isEmpty, reason: 'no fill');
        final own = gmap.polylines.singleWhere((p) => p.polylineId.value == 'zone_own');
        expect(own.color, zoneColors(dark: dark).own);
        expect(own.points, zigzagRing(sq));
        await tester.pumpWidget(const SizedBox.shrink());
        feed.dispose();
        _errors(tester);
      });
    }
  });
}

/// Online a moment ago: 1.7.0 (fix 5) brings "online" back on reopen only if
/// the driver was online within the last 30 minutes.
int _onlineJustNow() => DateTime.now().millisecondsSinceEpoch;
