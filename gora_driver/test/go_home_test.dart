import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/home/go_home.dart';
import 'package:gora_driver/features/home/widgets/go_home_tile.dart';
import 'package:gora_driver/l10n/hi_account.dart';
import 'package:gora_driver/l10n/hi_go_home.dart';
import 'package:gora_driver/l10n/hi_home.dart';
import 'package:gora_driver/l10n/hi_misc.dart';
import 'package:gora_driver/l10n/hi_reg.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';

// Go Home / destination mode in the driver app: the state from the server,
// the home-screen tile (off / on / hidden), the place sheet, the search, the
// confirm dialog, turning it on and off, the server's refusals in words, the
// end notice, and the tile and sheet on a 320 px phone in Hindi and in the
// dark theme. The rule itself (which rides fit) is the server's — see
// goraadmin/scripts/test-go-home-statement.js.

// ── A fake server ───────────────────────────────────────────────────────────

class _Server {
  Map<String, dynamic> view;
  final calls = <http.Request>[];
  Map<String, dynamic>? postReply; // a refusal to answer the next POST with
  int postStatus = 200;
  _Server(this.view);

  List<http.Request> to(String method, String path) =>
      calls.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

  Future<http.Response> handle(http.Request req) async {
    calls.add(req);
    final p = req.url.path;
    if (p.endsWith('/auth/driver/go-home')) {
      switch (req.method) {
        case 'GET':
          return _json(view);
        case 'POST':
          if (postReply != null) return _json(postReply!, postStatus);
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          final dest = b['useHome'] == true ? view['home'] : {'lat': b['lat'], 'lng': b['lng'], 'address': b['address']};
          view = {
            ...view,
            'active': true,
            'destination': dest,
            'expiresAt': DateTime.now().add(const Duration(hours: 2)).toUtc().toIso8601String(),
            'usesLeft': (view['usesLeft'] as int) - 1,
            'usesToday': (view['usesToday'] as int? ?? 0) + 1,
            if (b['saveAsHome'] == true) 'home': dest,
          };
          return _json({'success': true, ...view});
        case 'DELETE':
          view = {...view, 'active': false, 'destination': null, 'expiresAt': null, 'lastEnd': {'reason': 'driver', 'at': 'x'}};
          return _json({'success': true, ...view});
      }
    }
    if (p.endsWith('/places/autocomplete')) {
      return _json({
        'predictions': [
          {'placeId': 'p1', 'mainText': 'Maninagar', 'secondaryText': 'Ahmedabad, Gujarat'},
          {'placeId': 'p2', 'mainText': 'Mani Nagar Road', 'secondaryText': 'Vadodara'},
        ],
      });
    }
    if (p.endsWith('/places/details')) {
      return _json({'address': 'Maninagar, Ahmedabad, Gujarat', 'lat': 22.996, 'lng': 72.603});
    }
    return _json({});
  }
}

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Map<String, dynamic> _view({
  bool enabled = true,
  int usesLeft = 2,
  bool active = false,
  Map<String, dynamic>? destination,
  String? expiresAt,
  Map<String, dynamic>? home,
  Map<String, dynamic>? lastEnd,
  num maxHours = 2,
}) =>
    {
      'enabled': enabled,
      'usesPerDay': 2,
      'usesToday': 2 - usesLeft,
      'usesLeft': usesLeft,
      'maxHours': maxHours,
      'arriveKm': 1,
      'services': ['taxi', 'delivery'],
      'active': active,
      'destination': destination,
      'startedAt': null,
      'expiresAt': expiresAt,
      'lastEnd': lastEnd,
      'home': home,
    };

const _homePlace = {'lat': 23.03, 'lng': 72.58, 'address': 'Satellite Road, Ahmedabad'};

// ── Harness ─────────────────────────────────────────────────────────────────

void _screen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget body, {bool dark = false}) => MaterialApp(
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Scaffold(body: SafeArea(child: Padding(padding: const EdgeInsets.all(14), child: body))),
    );

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// Pumps the tile (inside a column, as on the status sheet) against [s].
Future<void> _pumpTile(WidgetTester tester, _Server s, {bool online = true, bool dark = false}) async {
  await tester.pumpWidget(const SizedBox.shrink()); // a fresh tile (it keeps its controller)
  await tester.pumpWidget(_app(Column(children: [const Text('Status'), GoHomeTile(online: online)]), dark: dark));
  await _pumpFor(tester);
}

Future<T> _with<T>(_Server s, Future<T> Function() body) =>
    http.runWithClient(body, () => MockClient((req) => s.handle(req)));

// ── Dark-theme checks (as in sweep_v18_test) ────────────────────────────────

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

Color? _fill(Element e) {
  final w = e.widget;
  Color? c;
  if (w is ColoredBox) c = w.color;
  if (w is DecoratedBox && w.decoration is BoxDecoration) c = (w.decoration as BoxDecoration).color;
  if (w is Material && w.type != MaterialType.transparency) {
    final theme = Theme.of(e);
    c = w.color ?? (w.type == MaterialType.card ? theme.cardColor : theme.canvasColor);
  }
  if (c == null || c.a < 0.9) return null;
  return c;
}

List<String> _darkProblems(WidgetTester tester) {
  final out = <String>[];
  for (final e in tester.allElements) {
    final c = _fill(e);
    final ro = e.renderObject;
    if (c != null && c.toARGB32() == 0xFFFFFFFF && ro is RenderBox && ro.hasSize && ro.size.width >= 150 && ro.size.height >= 100) {
      out.add('white slab ${e.widget.runtimeType} ${ro.size}');
    }
    final w = e.widget;
    if (w is! RichText || ro is! RenderBox || !ro.hasSize || ro.size.isEmpty) continue;
    final text = w.text.toPlainText().trim();
    final color = w.text.style?.color;
    if (text.isEmpty || color == null || color.a < 0.3) continue;
    Color? bg;
    e.visitAncestorElements((a) {
      bg = _fill(a);
      return bg == null;
    });
    if (bg != null && _contrast(color, bg!) < 3.0) out.add('unreadable "$text"');
  }
  return out;
}

void main() {
  setUp(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    GoHomeController.debugReset();
    GoHomeSearchPage.debounce = const Duration(milliseconds: 50);
    GoHomeTile.refreshEvery = const Duration(seconds: 60);
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  // ══ The model and its words ══════════════════════════════════════════════
  group('state and words', () {
    test('the server view is read as it is (old servers: off)', () {
      final s = GoHomeState.fromJson(_view(
        active: true,
        destination: {'lat': 23.0, 'lng': 72.6, 'address': 'Pinned location'},
        expiresAt: '2026-12-17T10:30:00.000Z',
        home: _homePlace,
        usesLeft: 1,
        maxHours: 1.5,
      ));
      expect(s.enabled, isTrue);
      expect(s.active, isTrue);
      expect(s.usesLeft, 1);
      expect(s.maxHours, 1.5);
      expect(s.destination!.label, 'Pinned place', reason: "the server's placeholder address reads as a pinned place");
      expect(s.home!.label, 'Satellite Road, Ahmedabad');
      expect(s.expiresAt, DateTime.utc(2026, 12, 17, 10, 30).toLocal());
      final old = GoHomeState.fromJson(const {});
      expect(old.enabled, isFalse, reason: 'a server without Go Home: the tile stays hidden');
      expect(GoHomeState.fromJson(_view(lastEnd: {'reason': 'expired', 'at': 'x'})).lastEnd, 'expired');
      expect(GoHomePlace.fromJson({'lat': 'x', 'lng': 1}), isNull);
    });

    test('uses, hours, end reasons and refusals in words — Hindi too', () {
      expect(goHomeUsesText(2), '2 uses left today');
      expect(goHomeUsesText(1), '1 use left today');
      expect(goHomeUsesText(0), 'No uses left today');
      expect(goHomeHoursText(2), 'Lasts up to 2 hours');
      expect(goHomeHoursText(1), 'Lasts up to 1 hour');
      expect(goHomeHoursText(1.5), 'Lasts up to 1.5 hours');
      expect(goHomeEndText('arrived'), contains('reached your destination'));
      expect(goHomeEndText('completed_near'), contains('near your destination'));
      expect(goHomeEndText('expired'), contains('time is over'));
      expect(goHomeEndText('disabled'), contains('turned off by Gora'));
      expect(goHomeEndText('driver'), isNull, reason: 'the driver turned it off: nothing to tell');
      for (final code in ['GO_HOME_OFF', 'OFFLINE', 'GO_HOME_SERVICE', 'GO_HOME_LIMIT', 'GO_HOME_ACTIVE', 'GO_HOME_NEAR', 'NO_HOME', 'BAD_PLACE']) {
        final t = goHomeErrorText({'code': code, 'error': 'raw server text'});
        expect(t, isNot('raw server text'), reason: code);
        expect(hiStrings.containsKey(t), isTrue, reason: '$code has Hindi');
      }
      expect(goHomeErrorText({'error': 'Something else'}), 'Something else');
      expect(goHomeErrorText({}), 'Could not reach Gora. Please try again.');
      L10n.debugSet('hi');
      expect(goHomeUsesText(2), 'आज 2 बार बचे हैं');
      expect(goHomeErrorText({'code': 'GO_HOME_LIMIT'}), contains('कल फिर कोशिश करें'));
    });

    test('the Hindi: merged, same as any other map, placeholders kept, says राइड', () {
      final others = [hiCore, hiHome, hiRide, hiAccount, hiReg, hiMisc];
      for (final e in hiGoHome.entries) {
        expect(hiStrings[e.key], e.value, reason: e.key);
        for (final m in others) {
          if (m.containsKey(e.key)) expect(m[e.key], e.value, reason: 'clash: ${e.key}');
        }
        final a = RegExp(r'\{\w+\}').allMatches(e.key).map((m) => m[0]).toList()..sort();
        final b = RegExp(r'\{\w+\}').allMatches(e.value).map((m) => m[0]).toList()..sort();
        expect(b, a, reason: e.key);
        expect(e.value.contains('ट्रिप') || e.value.contains('यात्रा'), isFalse, reason: e.key);
        expect(RegExp(r'\b[Tt]rips?\b').hasMatch(e.key), isFalse, reason: e.key);
        expect(e.value.trim(), isNotEmpty);
      }
    });
  });

  // ══ The tile ═════════════════════════════════════════════════════════════
  group('home tile', () {
    testWidgets('online, off: "Go Home · 2 uses left today"; hidden offline, when the admin has it off, or before the server answers', (tester) async {
      _screen(tester, const Size(360, 640));
      final s = _Server(_view());
      await _with(s, () async {
        await _pumpTile(tester, s);
        expect(find.byKey(const ValueKey('go_home_tile')), findsOneWidget);
        expect(find.text('Go Home'), findsOneWidget);
        expect(find.text('2 uses left today'), findsOneWidget);
        expect(s.to('GET', '/auth/driver/go-home'), hasLength(1));
        expect(s.calls.single.headers['Authorization'], 'Bearer t');

        await tester.pumpWidget(_app(const GoHomeTile(online: false)));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('go_home_tile')), findsNothing, reason: 'offline and off: nothing');

        GoHomeController.debugReset();
        s.view = _view(enabled: false);
        await _pumpTile(tester, s);
        expect(find.byKey(const ValueKey('go_home_tile')), findsNothing, reason: 'admin off: nothing');
        expect(find.text('Status'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('on: where to, till when, uses left; "Turn off" ends it (DELETE) and says so', (tester) async {
      _screen(tester, const Size(360, 640));
      final until = DateTime(2026, 12, 17, 19, 45);
      final s = _Server(_view(active: true, usesLeft: 1, destination: _homePlace, expiresAt: until.toUtc().toIso8601String()));
      await _with(s, () async {
        await _pumpTile(tester, s);
        expect(find.byKey(const ValueKey('go_home_active')), findsOneWidget);
        expect(find.text('Go Home on · till 19:45'), findsOneWidget);
        expect(find.text('Satellite Road, Ahmedabad'), findsOneWidget);
        expect(find.text('Only rides towards it · 1 use left today'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('go_home_off')));
        await _pumpFor(tester);
        expect(s.to('DELETE', '/auth/driver/go-home'), hasLength(1));
        expect(find.byKey(const ValueKey('go_home_active')), findsNothing);
        expect(find.byKey(const ValueKey('go_home_tile')), findsOneWidget);
        expect(find.text('Go Home is off.'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('a use still running shows offline too (to turn it off)', (tester) async {
      _screen(tester, const Size(360, 640));
      final s = _Server(_view(active: true, destination: _homePlace));
      await _with(s, () async {
        GoHomeController.instance.load();
        await tester.pump();
        await _pumpTile(tester, s, online: false);
        expect(find.byKey(const ValueKey('go_home_active')), findsOneWidget);
        expect(find.text('Go Home on'), findsOneWidget, reason: 'no end time: just "on"');
      });
      await _teardown(tester);
    });

    testWidgets('while on it is read again; when the server ended it the driver is told why, once', (tester) async {
      _screen(tester, const Size(360, 640));
      GoHomeTile.refreshEvery = const Duration(seconds: 2);
      final s = _Server(_view(active: true, destination: _homePlace));
      await _with(s, () async {
        await _pumpTile(tester, s);
        expect(find.byKey(const ValueKey('go_home_active')), findsOneWidget);
        s.view = _view(usesLeft: 1, lastEnd: {'reason': 'arrived', 'at': 'x'});
        await tester.pump(const Duration(seconds: 2));
        await _pumpFor(tester);
        expect(s.to('GET', '/auth/driver/go-home'), hasLength(2));
        expect(find.byKey(const ValueKey('go_home_active')), findsNothing);
        expect(find.text('You reached your destination. Go Home is off.'), findsOneWidget);
        // Off: no more reads.
        await tester.pump(const Duration(seconds: 5));
        expect(s.to('GET', '/auth/driver/go-home'), hasLength(2));
        expect(GoHomeController.instance.takeEndNotice(), isNull, reason: 'told once');
      });
      await _teardown(tester);
    });
  });

  // ══ Turning it on ════════════════════════════════════════════════════════
  group('turning it on', () {
    testWidgets('saved Home: sheet → Home → confirm → POST {useHome}; the tile shows it on', (tester) async {
      _screen(tester, const Size(360, 720));
      final s = _Server(_view(home: _homePlace));
      await _with(s, () async {
        await _pumpTile(tester, s);
        await tester.tap(find.byKey(const ValueKey('go_home_tile')));
        await _pumpFor(tester);
        expect(find.byType(GoHomeSheet), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('go_home_sheet_uses')), matching: find.text('2 uses left today')), findsOneWidget);
        expect(find.text('Lasts up to 2 hours'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('go_home_pick_home')));
        await _pumpFor(tester);
        expect(find.text('Go Home to this place?'), findsOneWidget);
        expect(find.byKey(const ValueKey('go_home_save')), findsNothing, reason: 'it is the Home already');
        await tester.tap(find.byKey(const ValueKey('go_home_start')));
        await _pumpFor(tester);
        final post = s.to('POST', '/auth/driver/go-home').single;
        expect(jsonDecode(post.body), {'useHome': true});
        expect(post.headers['Authorization'], 'Bearer t', reason: 'POST must carry the token');
        expect(find.byKey(const ValueKey('go_home_active')), findsOneWidget);
        expect(find.text('Go Home is on. You will get rides towards Satellite Road, Ahmedabad.'), findsOneWidget);
        expect(find.text('Only rides towards it · 1 use left today'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('no Home yet: search → pick → "Save as my home" ticked → POST with the place and saveAsHome', (tester) async {
      _screen(tester, const Size(360, 720));
      final s = _Server(_view());
      await _with(s, () async {
        await _pumpTile(tester, s);
        await tester.tap(find.byKey(const ValueKey('go_home_tile')));
        await _pumpFor(tester);
        expect(find.text('Set your home'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('go_home_pick_home')));
        await _pumpFor(tester);
        expect(find.byType(GoHomeSearchPage), findsOneWidget);
        expect(find.text('Type at least 2 letters'), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('go_home_search_field')), 'Mani');
        await _pumpFor(tester);
        expect(s.to('GET', '/places/autocomplete').single.url.queryParameters['q'], 'Mani');
        expect(find.text('Maninagar'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('go_home_result_0')));
        await _pumpFor(tester);
        final details = s.to('GET', '/places/details').single.url.queryParameters;
        expect(details['placeId'], 'p1');
        expect(details['sessiontoken'], s.to('GET', '/places/autocomplete').single.url.queryParameters['sessiontoken'],
            reason: 'one Places billing session per search');
        expect(find.text('Maninagar, Ahmedabad, Gujarat'), findsOneWidget);
        final box = tester.widget<CheckboxListTile>(find.byKey(const ValueKey('go_home_save')));
        expect(box.value, isTrue, reason: 'no Home yet: saving is the default');
        await tester.tap(find.byKey(const ValueKey('go_home_start')));
        await _pumpFor(tester);
        expect(jsonDecode(s.to('POST', '/auth/driver/go-home').single.body),
            {'lat': 22.996, 'lng': 72.603, 'address': 'Maninagar, Ahmedabad, Gujarat', 'saveAsHome': true});
        expect(GoHomeController.instance.state!.home!.address, 'Maninagar, Ahmedabad, Gujarat');
        expect(find.byKey(const ValueKey('go_home_active')), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('search a place with a Home saved: not saved unless ticked; Cancel sends nothing', (tester) async {
      _screen(tester, const Size(360, 720));
      final s = _Server(_view(home: _homePlace));
      await _with(s, () async {
        await _pumpTile(tester, s);
        await tester.tap(find.byKey(const ValueKey('go_home_tile')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('go_home_pick_search')));
        await _pumpFor(tester);
        await tester.enterText(find.byKey(const ValueKey('go_home_search_field')), 'Mani');
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('go_home_result_1')));
        await _pumpFor(tester);
        expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('go_home_save'))).value, isFalse);
        await tester.tap(find.text('Cancel'));
        await _pumpFor(tester);
        expect(s.to('POST', '/auth/driver/go-home'), isEmpty);
        expect(find.byKey(const ValueKey('go_home_tile')), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets("the server's refusal is shown in words, and its uses-left is taken", (tester) async {
      _screen(tester, const Size(360, 720));
      final s = _Server(_view(home: _homePlace));
      s.postReply = {'error': 'Daily limit', 'code': 'GO_HOME_LIMIT', ..._view(usesLeft: 0, home: _homePlace)};
      s.postStatus = 429;
      await _with(s, () async {
        await _pumpTile(tester, s);
        await tester.tap(find.byKey(const ValueKey('go_home_tile')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('go_home_pick_home')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('go_home_start')));
        await _pumpFor(tester);
        expect(find.text('You have used Go Home as many times as allowed today. Try again tomorrow.'), findsOneWidget);
        expect(find.byKey(const ValueKey('go_home_active')), findsNothing);
        expect(find.text('No uses left today'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('no uses left: the sheet says so and its rows do nothing', (tester) async {
      _screen(tester, const Size(360, 720));
      await tester.pumpWidget(_app(GoHomeSheet(state: GoHomeState.fromJson(_view(usesLeft: 0, home: _homePlace)))));
      await tester.pump();
      expect(find.byKey(const ValueKey('go_home_none_left')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('go_home_pick_search')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(GoHomeSearchPage), findsNothing);
      await _teardown(tester);
    });
  });

  // ══ 320 px, Hindi, dark ══════════════════════════════════════════════════
  group('small phone, Hindi, dark', () {
    final longPlace = {'lat': 23.0, 'lng': 72.5, 'address': 'Shivranjani Cross Roads, 132 Feet Ring Road, Satellite, Ahmedabad, Gujarat 380015'};

    for (final dark in [false, true]) {
      testWidgets('tile off / on and the sheet at 320 px in Hindi${dark ? ' (dark)' : ''}: no overflow${dark ? ', readable' : ''}', (tester) async {
        _screen(tester, const Size(320, 640));
        L10n.debugSet('hi');
        AppColors.dark = dark;
        final s = _Server(_view(home: longPlace));
        await _with(s, () async {
          await _pumpTile(tester, s, dark: dark);
          expect(find.text('गो होम'), findsOneWidget);
          expect(find.text('आज 2 बार बचे हैं'), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (dark) expect(_darkProblems(tester), isEmpty);

          await tester.tap(find.byKey(const ValueKey('go_home_tile')));
          await _pumpFor(tester);
          expect(find.text('सर्च या मैप से कोई जगह चुनें।'), findsNothing);
          expect(find.text('जगह सर्च करें'), findsOneWidget);
          expect(find.text('मैप पर चुनें'), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (dark) expect(_darkProblems(tester), isEmpty);
          Navigator.of(tester.element(find.byType(GoHomeSheet))).pop();
          await _pumpFor(tester);

          GoHomeController.debugReset();
          s.view = _view(active: true, usesLeft: 1, destination: longPlace,
              expiresAt: DateTime(2026, 12, 17, 23, 30).toUtc().toIso8601String());
          await _pumpTile(tester, s, dark: dark);
          expect(find.text('गो होम चालू · 23:30 तक'), findsOneWidget);
          expect(find.text('सिर्फ़ उसकी तरफ़ की राइड · आज 1 बार बचा है'), findsOneWidget);
          expect(find.text('बंद करें'), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (dark) expect(_darkProblems(tester), isEmpty);
        });
        await _teardown(tester);
      });
    }

    testWidgets('the search page and the confirm dialog at 320 px in Hindi', (tester) async {
      _screen(tester, const Size(320, 640));
      L10n.debugSet('hi');
      final s = _Server(_view());
      await _with(s, () async {
        await tester.pumpWidget(_app(const SizedBox()));
        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        nav.push(MaterialPageRoute(builder: (_) => const GoHomeSearchPage()));
        await _pumpFor(tester);
        expect(find.text('कम से कम 2 अक्षर लिखें'), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('go_home_search_field')), 'Mani');
        await _pumpFor(tester);
        expect(find.text('Maninagar'), findsOneWidget);
        expect(tester.takeException(), isNull);
        nav.pop();
        await _pumpFor(tester);
        final ctx = tester.element(find.byType(Scaffold).first);
        confirmGoHome(ctx, GoHomePlace.fromJson(longPlace)!, offerSave: true);
        await _pumpFor(tester);
        expect(find.text('इस जगह के लिए गो होम?'), findsOneWidget);
        expect(find.text('मेरे घर के रूप में सेव करें'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
      await _teardown(tester);
    });
  });
}
