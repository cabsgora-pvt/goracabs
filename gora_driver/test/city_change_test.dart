import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/account/logic/city_switch.dart';
import 'package:gora_driver/features/account/pages/captain_pass_page.dart';
import 'package:gora_driver/features/account/pages/zone_page.dart';
import 'package:gora_driver/features/account/widgets/city_change_alert.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/widgets/zone_ask_host.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/wallet/plan_rules.dart';
import 'package:gora_driver/l10n/hi_misc.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/services/ride_alert_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// City Change Alert + "You are now in X Zone. Switch?" (driver 1.6.7).
// A Captain Pass works only in the city it was bought in; changing city ends
// it (no refund) — unless the move is back to that city.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final calls = <http.Request>[];
http.Response? Function(http.Request req) api = (_) => null;

Future<void> withApi(Future<void> Function() body) => http.runWithClient(
    body,
    () => MockClient((req) async {
          calls.add(req);
          return api(req) ?? _json({});
        }));

bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => calls.where((r) => _is(r, method, pathEnd)).toList();
Map<String, dynamic> _bodyOf(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

Future<void> pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget app(Widget home, {HomeBloc? bloc}) {
  final inner = MaterialApp(home: home);
  return ChangeNotifierProvider<DriverProvider>(
    create: (_) => DriverProvider(),
    child: bloc == null ? inner : BlocProvider<HomeBloc>.value(value: bloc, child: inner),
  );
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
}

const _pass = {'planName': 'Week Pass', 'daysLeft': 5, 'zoneId': 'jdh', 'zoneName': 'Jodhpur'};

Map<String, dynamic> zone({
  bool selfSwitch = true,
  Map<String, dynamic>? pass,
  bool passOnly = false,
  Map<String, dynamic>? ask,
  String zoneId = 'jdh',
  String zoneName = 'Jodhpur',
  List history = const [],
}) =>
    {
      'zoneId': zoneId, 'zoneName': zoneName, 'zoneAuto': false,
      'zones': [
        {'id': 'jdh', 'name': 'Jodhpur'},
        {'id': 'jpr', 'name': 'Jaipur'},
        {'id': 'phl', 'name': 'Phalodi'},
      ],
      'pendingRequest': null,
      'history': history,
      if (selfSwitch) 'selfSwitch': true,
      'pass': pass,
      'passOnly': passOnly,
      'captainPass': true,
      'ask': ask,
    };

void main() {
  setUp(() {
    calls.clear();
    api = (_) => null;
    L10n.debugSet('en');
    ZoneAskHost.resetForTest();
    IncomingRequestsPage.debugSetOpen(0);
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter_foreground_task/methods'),
      (call) async => throw PlatformException(code: 'unavailable'),
    );
    RideAlertService.startImpl = () async => true;
  });
  tearDown(() => L10n.debugSet('en'));

  // ══ 1. What the alert says ══════════════════════════════════════════════
  group('City Change Alert text', () {
    test('pass, Captain Pass only: valid only in the old city, needs a new-city plan, expires, days lost', () {
      final lines = cityChangeLines(from: 'Jodhpur', to: 'Jaipur', toZoneId: 'jpr', pass: CityPass.fromJson(_pass), passOnly: true);
      expect(lines, [
        'Your current plan is valid only for Jodhpur.',
        'To receive bookings in Jaipur, you need to activate a Jaipur plan.',
        'After switching, your Jodhpur plan will expire.',
        '5 days left on Week Pass will be lost. No refund.',
      ]);
    });

    test('pass, commission allowed: rides in the new city pay the normal commission until a plan', () {
      final lines = cityChangeLines(from: 'Jodhpur', to: 'Jaipur', toZoneId: 'jpr', pass: CityPass.fromJson(_pass));
      expect(lines[1], 'To ride without commission in Jaipur, activate a Jaipur plan. Until then, the normal commission applies.');
      expect(lines, hasLength(4));
    });

    test('1 day left reads singular; a pass with no city names the current one', () {
      final lines = cityChangeLines(from: 'Jodhpur', to: 'Jaipur',
          pass: CityPass.fromJson({'planName': 'Day Pass', 'daysLeft': 1, 'zoneId': '', 'zoneName': ''}));
      expect(lines.first, 'Your current plan is valid only for Jodhpur.');
      expect(lines.last, '1 day left on Day Pass will be lost. No refund.');
    });

    test('no pass: bookings in the new city — or, Captain Pass only, a plan first', () {
      expect(cityChangeLines(from: 'Jodhpur', to: 'Jaipur'), ['You will get bookings in Jaipur after switching.']);
      expect(cityChangeLines(from: 'Jodhpur', to: 'Jaipur', passOnly: true),
          ['To receive bookings in Jaipur, you need to activate a Jaipur plan.']);
    });

    test("back to the pass's own city: it stays active, nothing is lost", () {
      final p = CityPass.fromJson(_pass)!;
      expect(p.homeIs('jdh'), isTrue);
      expect(p.homeIs('jpr'), isFalse);
      expect(const CityPass(planName: 'x', daysLeft: 1).homeIs(''), isFalse, reason: 'a pass with no city is never "home"');
      final lines = cityChangeLines(from: 'Phalodi', to: 'Jodhpur', toZoneId: 'jdh', pass: p, passOnly: true);
      expect(lines, ['Your Week Pass works in Jodhpur. It stays active.', 'You will get bookings in Jodhpur after switching.']);
      expect(lines.join(' '), isNot(contains('refund')));
    });

    test('Hindi: every line translated, placeholders filled', () {
      L10n.debugSet('hi');
      // City and plan names come from the server as they are.
      const hiPass = {'planName': 'साप्ताहिक पास', 'daysLeft': 5, 'zoneId': 'jdh', 'zoneName': 'जोधपुर'};
      for (final passOnly in [true, false]) {
        for (final pass in [CityPass.fromJson(hiPass), null, CityPass.fromJson({...hiPass, 'daysLeft': 1}),
            CityPass.fromJson({...hiPass, 'planName': ''})]) {
          for (final to in ['jpr', 'jdh']) {
            for (final l in cityChangeLines(from: 'जोधपुर', to: 'जयपुर', toZoneId: to, pass: pass, passOnly: passOnly)) {
              expect(l, isNot(matches(RegExp(r'[A-Za-z]{4,}'))), reason: 'untranslated: $l');
              expect(l, isNot(contains('{')), reason: 'placeholder left: $l');
            }
          }
        }
      }
      for (final k in [
        'City Change Alert', 'Current City', 'New City', 'Do you want to continue?', 'Change City', 'Yes', 'No',
        'Choose your new city', 'Changed by you', 'You said Yes to the zone question',
        'Finish your current ride before changing city', 'This city is not available',
        'Your city just changed. Please try again.', 'Could not change your city. Please try again.',
        'Your city changes at once. A Captain Pass works only in the city it was bought in.',
      ]) {
        expect(hiMisc[k], isNotNull, reason: k);
      }
      // Placeholders in the Hindi match the English.
      final ph = RegExp(r'\{(\w+)\}');
      for (final e in hiMisc.entries) {
        final en = ph.allMatches(e.key).map((m) => m[1]).toSet();
        final hi = ph.allMatches(e.value).map((m) => m[1]).toSet();
        expect(hi, en, reason: e.key);
      }
    });

    test('server refusals in the app\'s words', () {
      expect(CitySwitch.errorText({'error': 'x', 'code': 'ON_RIDE'}), 'Finish your current ride before changing city');
      expect(CitySwitch.errorText({'error': 'x', 'code': 'ZONE_NOT_FOUND'}), 'This city is not available');
      expect(CitySwitch.errorText({'error': 'x', 'code': 'BUSY'}), 'Your city just changed. Please try again.');
      expect(CitySwitch.errorText({'error': 'You are already in Jaipur', 'code': 'SAME_ZONE'}), 'You are already in Jaipur');
      expect(CitySwitch.errorText({}), 'Could not change your city. Please try again.');
    });
  });

  // ══ 2. The zone page: the driver changes city themselves ════════════════
  group('Zone page — Change City', () {
    testWidgets('pick a city → City Change Alert → Cancel changes nothing', (tester) async {
      phone(tester);
      api = (r) => _is(r, 'GET', '/auth/driver/zone') ? _json(zone(pass: _pass, passOnly: true)) : null;
      await withApi(() async {
        await tester.pumpWidget(app(const ZonePage()));
        await pumpFor(tester);
        expect(find.text('Change City'), findsOneWidget);
        expect(find.text('Request zone change'), findsNothing);
        expect(find.text('Your city changes at once. A Captain Pass works only in the city it was bought in.'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('zone_change_city')));
        await pumpFor(tester);
        expect(find.text('Choose your new city'), findsOneWidget);
        expect(find.byType(TextField), findsNothing, reason: 'no note — nobody reviews it');
        expect(find.widgetWithText(RadioListTile<String>, 'Jodhpur'), findsNothing, reason: 'not the city they are in');
        final next = find.ancestor(of: find.text('Next'), matching: find.byType(ElevatedButton));
        expect(tester.widget<ElevatedButton>(next).onPressed, isNull, reason: 'nothing picked yet');
        await tester.tap(find.text('Jaipur'));
        await tester.pump();
        await tester.tap(find.text('Next'));
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('city_change_title')), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const ValueKey('city_change_from'))).data, 'Jodhpur');
        expect(tester.widget<Text>(find.byKey(const ValueKey('city_change_to'))).data, 'Jaipur');
        expect(find.text('Your current plan is valid only for Jodhpur.'), findsOneWidget);
        expect(find.text('To receive bookings in Jaipur, you need to activate a Jaipur plan.'), findsOneWidget);
        expect(find.text('After switching, your Jodhpur plan will expire.'), findsOneWidget);
        expect(find.text('5 days left on Week Pass will be lost. No refund.'), findsOneWidget);
        expect(find.text('Do you want to continue?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('city_change_cancel')));
        await pumpFor(tester);
      });
      expect(_sent('POST', '/auth/driver/zone/switch'), isEmpty);
      expect(_sent('POST', '/auth/driver/account-request'), isEmpty);
      expect(find.byKey(const ValueKey('city_change_title')), findsNothing);
      await teardown(tester);
    });

    testWidgets('Change City → switched at once, pass ended, offline note; page shows the new city', (tester) async {
      phone(tester);
      var moved = false;
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) {
          return _json(moved
              ? zone(zoneId: 'jpr', zoneName: 'Jaipur', passOnly: true, history: [
                  {'fromName': 'Jodhpur', 'toName': 'Jaipur', 'by': 'driver', 'at': '2026-12-08T06:30:00.000Z'},
                  {'fromName': 'Phalodi', 'toName': 'Jodhpur', 'by': 'driver_popup', 'at': '2026-12-01T06:30:00.000Z'},
                ])
              : zone(pass: _pass, passOnly: true));
        }
        if (_is(r, 'POST', '/auth/driver/zone/switch')) {
          moved = true;
          return _json({'success': true, 'zoneId': 'jpr', 'zoneName': 'Jaipur', 'passEnded': {'planName': 'Week Pass', 'daysLeft': 5}, 'wentOffline': true});
        }
        return null;
      };
      CitySwitchResult? seen;
      void l() => seen = CitySwitch.done.value;
      CitySwitch.done.addListener(l);
      addTearDown(() => CitySwitch.done.removeListener(l));
      await withApi(() async {
        await tester.pumpWidget(app(const ZonePage()));
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('zone_change_city')));
        await pumpFor(tester);
        await tester.tap(find.text('Jaipur'));
        await tester.pump();
        await tester.tap(find.text('Next'));
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('city_change_confirm')));
        await pumpFor(tester);
      });
      final post = _sent('POST', '/auth/driver/zone/switch');
      expect(post, hasLength(1));
      expect(_bodyOf(post.single), {'toZoneId': 'jpr', 'via': 'manual'});
      expect(post.single.headers['Authorization'] ?? post.single.headers['authorization'], isNotNull);
      expect(find.text('City changed to Jaipur. Your old plan has ended.\nYou are offline now. Get a Captain Pass for Jaipur to go online.'),
          findsOneWidget);
      expect(seen?.zoneName, 'Jaipur');
      expect(seen?.wentOffline, isTrue, reason: 'home follows the server offline');
      expect(find.text('Jaipur'), findsWidgets);
      expect(find.text('Changed by you · 8 Dec 2026'), findsOneWidget);
      expect(find.text('You said Yes to the zone question · 1 Dec 2026'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('no pass, commission allowed: plain alert, plain done line', (tester) async {
      phone(tester);
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) return _json(zone());
        if (_is(r, 'POST', '/auth/driver/zone/switch')) {
          return _json({'success': true, 'zoneId': 'phl', 'zoneName': 'Phalodi', 'passEnded': null, 'wentOffline': false});
        }
        return null;
      };
      await withApi(() async {
        await tester.pumpWidget(app(const ZonePage()));
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('zone_change_city')));
        await pumpFor(tester);
        await tester.tap(find.text('Phalodi'));
        await tester.pump();
        await tester.tap(find.text('Next'));
        await pumpFor(tester);
        expect(find.text('You will get bookings in Phalodi after switching.'), findsOneWidget);
        expect(find.textContaining('refund'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('city_change_confirm')));
        await pumpFor(tester);
      });
      expect(find.text('City changed to Phalodi'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('on a ride: the server says no, in the app\'s words', (tester) async {
      phone(tester);
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) return _json(zone());
        if (_is(r, 'POST', '/auth/driver/zone/switch')) {
          return _json({'error': 'Finish your current ride before changing city', 'code': 'ON_RIDE'}, 409);
        }
        return null;
      };
      await withApi(() async {
        L10n.debugSet('hi');
        await tester.pumpWidget(app(const ZonePage()));
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('zone_change_city')));
        await pumpFor(tester);
        await tester.tap(find.text('Jaipur'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('zone_picker_go')));
        await pumpFor(tester);
        expect(find.text('शहर बदलने की चेतावनी'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('city_change_confirm')));
        await pumpFor(tester);
      });
      expect(find.text('शहर बदलने से पहले अभी की राइड पूरी करें'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('an older server (no selfSwitch): still the request for the admin', (tester) async {
      phone(tester);
      api = (r) => _is(r, 'GET', '/auth/driver/zone') ? _json(zone(selfSwitch: false)) : null;
      await withApi(() async {
        await tester.pumpWidget(app(const ZonePage()));
        await pumpFor(tester);
        expect(find.text('Change City'), findsNothing);
        expect(find.text('The admin reviews every zone change request.'), findsOneWidget);
        await tester.tap(find.text('Request zone change'));
        await pumpFor(tester);
        await tester.tap(find.text('Jaipur'));
        await tester.pump();
        expect(find.byType(TextField), findsOneWidget, reason: 'the note for the admin');
        await tester.tap(find.text('Send request'));
        await pumpFor(tester);
      });
      expect(_sent('POST', '/auth/driver/zone/switch'), isEmpty);
      expect(_bodyOf(_sent('POST', '/auth/driver/account-request').single), {'kind': 'zone_change', 'toZoneId': 'jpr', 'note': ''});
      await teardown(tester);
    });
  });

  // ══ 3. Home: "You are now in X Zone. Switch?" ═══════════════════════════
  group('Zone ask popup', () {
    final ask = {'zoneId': 'phl', 'zoneName': 'Phalodi', 'at': '2026-12-08T06:00:00.000Z'};
    Widget home({HomeBloc? bloc}) => app(const Scaffold(body: Stack(children: [ZoneAskHost()])), bloc: bloc);

    testWidgets('no question from the server: nothing shown', (tester) async {
      api = (r) => _is(r, 'GET', '/auth/driver/zone') ? _json(zone()) : null;
      await withApi(() async {
        await tester.pumpWidget(home());
        await pumpFor(tester);
      });
      expect(_sent('GET', '/auth/driver/zone'), hasLength(1));
      expect(find.byKey(const ValueKey('zone_ask_dialog')), findsNothing);
      await teardown(tester);
    });

    testWidgets('No: the server is told, nothing switched, not asked again this run', (tester) async {
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) return _json(zone(ask: ask));
        if (_is(r, 'POST', '/auth/driver/zone/ask')) return _json({'success': true, 'declined': true});
        return null;
      };
      ZoneAskHost.pollEvery = const Duration(seconds: 5);
      await withApi(() async {
        await tester.pumpWidget(home());
        await pumpFor(tester);
        expect(find.text('You are now in Phalodi Zone.'), findsOneWidget);
        expect(find.text('Switch your city to Phalodi?'), findsOneWidget);
        // Tapping outside or back does not close it.
        await tester.tapAt(const Offset(5, 5));
        await pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('zone_ask_dialog')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('zone_ask_no')));
        await pumpFor(tester);
        await tester.pump(const Duration(seconds: 6));
        await pumpFor(tester);
      });
      expect(_bodyOf(_sent('POST', '/auth/driver/zone/ask').single), {'zoneId': 'phl', 'answer': 'no'});
      expect(_sent('POST', '/auth/driver/zone/switch'), isEmpty);
      expect(_sent('GET', '/auth/driver/zone').length, greaterThanOrEqualTo(2), reason: 'polled again');
      expect(find.byKey(const ValueKey('zone_ask_dialog')), findsNothing, reason: 'the same question once');
      await teardown(tester);
    });

    testWidgets('Yes, no pass: switched via the popup at once', (tester) async {
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) return _json(zone(ask: ask));
        if (_is(r, 'POST', '/auth/driver/zone/switch')) {
          return _json({'success': true, 'zoneId': 'phl', 'zoneName': 'Phalodi', 'passEnded': null, 'wentOffline': false});
        }
        return null;
      };
      await withApi(() async {
        await tester.pumpWidget(home());
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('zone_ask_yes')));
        await pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('city_change_title')), findsNothing, reason: 'nothing to lose: no second sheet');
      expect(_bodyOf(_sent('POST', '/auth/driver/zone/switch').single), {'toZoneId': 'phl', 'via': 'popup'});
      expect(find.text('City changed to Phalodi'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('Yes with a pass: the City Change Alert first — Cancel counts as No', (tester) async {
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) return _json(zone(ask: ask, pass: _pass));
        if (_is(r, 'POST', '/auth/driver/zone/ask')) return _json({'success': true, 'declined': true});
        return null;
      };
      await withApi(() async {
        await tester.pumpWidget(home());
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('zone_ask_yes')));
        await pumpFor(tester);
        expect(find.text('5 days left on Week Pass will be lost. No refund.'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('city_change_cancel')));
        await pumpFor(tester);
      });
      expect(_sent('POST', '/auth/driver/zone/switch'), isEmpty);
      expect(_bodyOf(_sent('POST', '/auth/driver/zone/ask').single), {'zoneId': 'phl', 'answer': 'no'});
      await teardown(tester);
    });

    testWidgets('Yes with a pass, Change City, server took them offline: home goes offline too', (tester) async {
      api = (r) {
        if (_is(r, 'GET', '/auth/driver/zone')) return _json(zone(ask: ask, pass: _pass, passOnly: true));
        if (_is(r, 'POST', '/auth/driver/zone/switch')) {
          return _json({'success': true, 'zoneId': 'phl', 'zoneName': 'Phalodi', 'passEnded': {'planName': 'Week Pass', 'daysLeft': 5}, 'wentOffline': true});
        }
        return null;
      };
      late HomeBloc bloc;
      await withApi(() async {
        // Made inside the test's API: its calls go there too.
        bloc = HomeBloc()..isOnline = true;
        addTearDown(bloc.close);
        await tester.pumpWidget(home(bloc: bloc));
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('zone_ask_yes')));
        await pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('city_change_confirm')));
        await pumpFor(tester, 1500);
      });
      expect(_bodyOf(_sent('POST', '/auth/driver/zone/switch').single), {'toZoneId': 'phl', 'via': 'popup'});
      expect(_sent('POST', '/auth/driver/online').map(_bodyOf), anyElement(equals({'isOnline': false})));
      expect(bloc.isOnline, isFalse);
      expect(find.textContaining('You are offline now. Get a Captain Pass for Phalodi to go online.'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('a request page opening closes it unanswered; asked again later', (tester) async {
      api = (r) => _is(r, 'GET', '/auth/driver/zone') ? _json(zone(ask: ask)) : null;
      ZoneAskHost.pollEvery = const Duration(seconds: 5);
      await withApi(() async {
        await tester.pumpWidget(home());
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('zone_ask_dialog')), findsOneWidget);
        IncomingRequestsPage.debugSetOpen(1);
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('zone_ask_dialog')), findsNothing);
        await tester.pump(const Duration(seconds: 6));
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('zone_ask_dialog')), findsNothing, reason: 'not over a request');
        IncomingRequestsPage.debugSetOpen(0);
        await tester.pump(const Duration(seconds: 6));
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('zone_ask_dialog')), findsOneWidget, reason: 'not an answer: asked again');
      });
      expect(_sent('POST', '/auth/driver/zone/ask'), isEmpty);
      await teardown(tester);
    });

    testWidgets('an older server (no ask): nothing', (tester) async {
      api = (r) => _is(r, 'GET', '/auth/driver/zone') ? _json({'zoneId': 'jdh', 'zoneName': 'Jodhpur', 'zones': []}) : null;
      await withApi(() async {
        await tester.pumpWidget(home());
        await pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('zone_ask_dialog')), findsNothing);
      await teardown(tester);
    });
  });

  // ══ 4. Captain Pass page: the pass's city ═══════════════════════════════
  group('Captain Pass — bound to its city', () {
    final plans = [
      {'_id': 'p1', 'name': 'Week Pass', 'price': 99, 'durationDays': 7, 'commissionPercentWhileActive': 0},
    ];
    final exp = DateTime.now().toUtc().add(const Duration(days: 5)).toIso8601String();
    http.Response? Function(http.Request) passApi(Map<String, dynamic> current, {String zoneName = 'Jodhpur'}) => (r) {
          if (r.url.path.endsWith('/auth/driver/subscription')) {
            return _json({'current': current, 'history': const [], 'plans': plans, 'walletBalance': 500, 'zoneName': zoneName});
          }
          return null;
        };

    testWidgets('valid here: works only in its city; buying adds days after it', (tester) async {
      phone(tester);
      api = passApi({'active': true, 'planId': 'p1', 'planName': 'Week Pass', 'expiresAt': exp, 'zoneName': 'Jodhpur', 'validHere': true});
      await withApi(() async {
        await tester.pumpWidget(app(const SubscriptionPage()));
        await pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('pass_city'))).data, 'Works only in Jodhpur');
        expect(find.byKey(const ValueKey('pass_not_here')), findsNothing);
        expect(find.text('Renew — add 7 days'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('pass_sheet_when'))).data, startsWith('Adds 7 days after your current pass ends'));
        expect(find.descendant(of: find.byKey(const ValueKey('pass_sheet_city')),
            matching: find.text('A pass works only in the city you buy it in (Jodhpur). Changing city ends it — no refund.')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('pass_sheet_terms')), matching: find.textContaining('only in the city')), findsNothing,
            reason: 'the notice says it; not twice in the sheet');
        expect(find.descendant(of: find.byKey(const ValueKey('pass_terms')), matching: find.textContaining('only in the city you buy it in (Jodhpur)')),
            findsOneWidget, reason: "the page's terms");
      });
      await teardown(tester);
    });

    testWidgets('bought in another city: not valid here; a new one starts now and ends that one', (tester) async {
      phone(tester);
      api = passApi({'active': true, 'planId': 'p1', 'planName': 'Week Pass', 'expiresAt': exp, 'zoneName': 'Jodhpur', 'validHere': false},
          zoneName: 'Phalodi');
      await withApi(() async {
        await tester.pumpWidget(app(const SubscriptionPage()));
        await pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('pass_not_here'))).data,
            'Not valid in your current city. It works only in Jodhpur.');
        expect(find.text('Renew — add 7 days'), findsNothing, reason: 'it does not extend');
        expect(find.text('Buy pass'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('pass_sheet_when'))).data,
            'Starts now and is valid for 7 days. Your Jodhpur pass ends now — no refund.');
        expect(find.descendant(of: find.byKey(const ValueKey('pass_sheet_city')),
            matching: find.text('A pass works only in the city you buy it in (Phalodi). Changing city ends it — no refund.')), findsOneWidget);
      });
      await teardown(tester);
    });

    testWidgets('a pass ended by a city change says so, with the day it ended', (tester) async {
      phone(tester);
      api = (r) => r.url.path.endsWith('/auth/driver/subscription')
          ? _json({'current': {'active': false}, 'plans': plans, 'walletBalance': 500, 'zoneName': 'Jaipur', 'history': [
              {'planName': 'Week Pass', 'status': 'cancelled', 'endReason': 'city_change', 'price': 99, 'paidVia': 'wallet',
                  'startedAt': '2026-12-06T06:00:00Z', 'expiresAt': '2026-12-13T06:00:00Z', 'endedAt': '2026-12-08T06:00:00Z'},
              {'planName': 'Day Pass', 'status': 'cancelled', 'price': 15, 'startedAt': '2026-12-01T06:00:00Z', 'expiresAt': '2026-12-02T06:00:00Z'},
            ]})
          : null;
      await withApi(() async {
        await tester.pumpWidget(app(const SubscriptionPage()));
        await pumpFor(tester);
        await tester.drag(find.byType(ListView).first, const Offset(0, -3000));
        await pumpFor(tester);
      });
      expect(find.text('City changed'), findsOneWidget);
      expect(find.text('6 Dec 2026 → ended 8 Dec 2026'), findsOneWidget);
      expect(find.text('Cancelled'), findsOneWidget, reason: 'any other cancelled pass as before');
      expect(find.text('1 Dec 2026 → 2 Dec 2026'), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('an older server (no city): nothing about cities', (tester) async {
      phone(tester);
      api = (r) => r.url.path.endsWith('/auth/driver/subscription')
          ? _json({'current': {'active': true, 'planId': 'p1', 'planName': 'Week Pass', 'expiresAt': exp}, 'history': const [], 'plans': plans, 'walletBalance': 500})
          : null;
      await withApi(() async {
        await tester.pumpWidget(app(const SubscriptionPage()));
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('pass_city')), findsNothing);
        expect(find.byKey(const ValueKey('pass_not_here')), findsNothing);
        expect(find.text('Renew — add 7 days'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await pumpFor(tester);
        expect(find.byKey(const ValueKey('pass_sheet_city')), findsNothing);
      });
      await teardown(tester);
    });

    test('terms: bound to the city when the server says so', () {
      final t = captainPassTerms(gstPercent: 0, city: 'Jaipur');
      expect(t, contains('A pass works only in the city you buy it in (Jaipur). Changing city ends it — no refund.'));
      expect(t, contains('A pass bought while another is active in this city starts after the current one ends.'));
      expect(t, isNot(contains('A pass bought while another is active starts after the current one ends.')));
      expect(captainPassTerms(gstPercent: 0), contains('A pass bought while another is active starts after the current one ends.'),
          reason: 'an older server: as before');
      expect(captainPassTerms(gstPercent: 0, city: 'Jaipur', own: ['Own rule']), ['Own rule']);
      L10n.debugSet('hi');
      for (final s in captainPassTerms(gstPercent: 0, city: 'जयपुर')) {
        expect(s, isNot(matches(RegExp(r'[A-Za-z]{4,}'))), reason: s);
      }
    });

    test('profile: a pass counts only in its own city', () {
      final now = DateTime.utc(2026, 12, 8);
      final d = {'subscriptionActive': true, 'subscriptionExpiresAt': '2026-12-12T00:00:00Z'};
      expect(passActiveIn({...d, 'subscriptionZoneId': 'jdh', 'zoneId': 'jdh'}, now), isTrue);
      expect(passActiveIn({...d, 'subscriptionZoneId': 'jdh', 'zoneId': 'phl'}, now), isFalse);
      expect(passActiveIn({...d, 'subscriptionZoneId': '', 'zoneId': 'phl'}, now), isTrue, reason: 'an older pass: anywhere');
      expect(passActiveIn({...d, 'subscriptionZoneId': 'jdh'}, now), isTrue, reason: 'a driver with no zone');
    });
  });
}
