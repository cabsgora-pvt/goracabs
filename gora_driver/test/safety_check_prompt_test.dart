import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/ride/pages/emergency_actions_page.dart';
import 'package:gora_driver/features/ride/widgets/safety_check_prompt.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/services/driver_api_service.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// The live ride's safety check (goraadmin lib/ride-check): the server asks the
// driver "Are you OK?" after a long stop or going off the route. "I'm OK"
// answers it; "SOS" answers it and opens SOS at once. Every screen runs for
// real against a mocked API.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

bool _lite(http.Request r) =>
    r.method == 'GET' && r.url.path.endsWith('/rides/ride-1') && r.url.queryParameters['lite'] == '1';

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _prompt = find.byKey(const ValueKey('safety-check-prompt'));

void main() {
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

  final escaped = <Uri>[];
  setUp(() {
    escaped.clear();
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = () => MockClient((r) async {
          escaped.add(r.url);
          return http.Response('{"error":"no network in tests"}', 503);
        });
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    L10n.debugSet('en');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });
  tearDown(() => expect(escaped, isEmpty, reason: 'a call went past the mocked client'));

  group('openSafetyCheckOf', () {
    test('only an ongoing ride with a check id', () {
      expect(openSafetyCheckOf(null), isNull);
      expect(openSafetyCheckOf({'status': 'ongoing'}), isNull);
      expect(openSafetyCheckOf({'status': 'ongoing', 'rideCheck': {'kind': 'long_stop'}}), isNull);
      expect(openSafetyCheckOf({'status': 'accepted', 'rideCheck': {'id': 'c', 'kind': 'long_stop'}}), isNull);
      expect(openSafetyCheckOf({'status': 'ongoing', 'rideCheck': {'id': 'c', 'kind': 'deviation'}}),
          {'id': 'c', 'kind': 'deviation'});
      expect(safetyCheckMessage('deviation'), 'You seem to be off the route of this ride.');
      expect(safetyCheckMessage('long_stop'), 'You have been stopped for a while on this ride.');
    });
  });

  group('SafetyCheckPrompt', () {
    Widget app(Widget w) => MaterialApp(theme: AppTheme.light, home: Scaffold(body: w));

    testWidgets('shows the question; the buttons call back', (tester) async {
      var ok = 0, sos = 0;
      await tester.pumpWidget(app(SafetyCheckPrompt(kind: 'long_stop', onOk: () => ok++, onSos: () => sos++)));
      expect(find.text('Are you OK?'), findsOneWidget);
      expect(find.text('You have been stopped for a while on this ride.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('safety-check-ok')));
      await tester.tap(find.byKey(const ValueKey('safety-check-sos')));
      expect((ok, sos), (1, 1));
    });

    testWidgets('Hindi', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      await tester.pumpWidget(app(SafetyCheckPrompt(kind: 'deviation', onOk: () {}, onSos: () {})));
      expect(find.text(hiRide['Are you OK?']!), findsOneWidget);
      expect(find.text(hiRide['You seem to be off the route of this ride.']!), findsOneWidget);
      expect(find.text(hiRide["I'm OK"]!), findsOneWidget);
      expect(find.text('Are you OK?'), findsNothing);
      for (final k in ['Are you OK?', 'You have been stopped for a while on this ride.',
          'You seem to be off the route of this ride.', "I'm OK"]) {
        expect(hiRide[k], isNot(anyOf(contains('ट्रिप'), contains('यात्रा'))), reason: k);
      }
    });
  });

  group('on the live ride', () {
    Map<String, dynamic> doc(String checkId, {String status = 'ongoing', String kind = 'long_stop'}) => {
          '_id': 'ride-1', 'status': status, 'paymentMode': 'cash',
          'rideCheck': {'id': checkId, 'kind': kind, 'at': '2026-12-17T10:00:00Z'},
        };

    testWidgets("the status read brings the prompt; I'm OK answers it and it goes", (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'), log: log, override: (req) async {
        if (_lite(req)) return _json(doc('k1'));
        if (req.url.path.endsWith('/ride-check')) {
          return _json({'success': true, 'check': {'id': 'k1', 'kind': 'long_stop', 'answer': 'ok'}});
        }
        return null;
      });
      expect(_prompt, findsNothing);
      await shell.act(() => _pumpFor(tester, 5200));
      expect(_prompt, findsOneWidget);
      expect(find.text('You have been stopped for a while on this ride.'), findsOneWidget);
      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('safety-check-ok')));
        await _pumpFor(tester, 400);
      });
      final sent = shell.posts(log, '/rides/ride-1/ride-check').toList();
      expect(sent.map((c) => c.body).toList(), [{'checkId': 'k1', 'answer': 'ok'}]);
      expect(_prompt, findsNothing);
      // The server still lists it on the next read (or one in flight): it stays gone.
      await shell.act(() => _pumpFor(tester, 5200));
      expect(_prompt, findsNothing);
      await shell.teardown(tester);
    });

    testWidgets("I'm OK that fails keeps the prompt and says so", (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'), override: (req) async {
        if (_lite(req)) return _json(doc('k2', kind: 'deviation'));
        if (req.url.path.endsWith('/ride-check')) return _json({'error': 'Server down'}, 500);
        return null;
      });
      await shell.act(() => _pumpFor(tester, 5200));
      expect(find.text('You seem to be off the route of this ride.'), findsOneWidget);
      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('safety-check-ok')));
        await _pumpFor(tester, 400);
      });
      expect(find.text('Could not send. Check your connection.'), findsOneWidget);
      expect(_prompt, findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('SOS tells Gora and opens SOS at once', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: shell.ride(status: 'ongoing'), log: log,
          override: (req) async => _lite(req) ? _json(doc('k3')) : null);
      await shell.act(() => _pumpFor(tester, 5200));
      await shell.act(() async {
        await tester.tap(find.byKey(const ValueKey('safety-check-sos')));
        await _pumpFor(tester, 800);
      });
      expect(find.byType(EmergencyActionsPage), findsOneWidget);
      expect(shell.posts(log, '/rides/ride-1/ride-check').map((c) => c.body).toList(),
          [{'checkId': 'k3', 'answer': 'help'}]);
      await shell.act(() async {
        Navigator.of(tester.element(find.byType(EmergencyActionsPage))).pop();
        await _pumpFor(tester, 600);
      });
      expect(_prompt, findsNothing);
      await shell.teardown(tester);
    });

    testWidgets('no prompt before the ride has started', (tester) async {
      await shell.openScreen(tester, onRide: shell.ride(status: 'accepted'),
          override: (req) async => _lite(req) ? _json(doc('k4', status: 'accepted')) : null);
      await shell.act(() => _pumpFor(tester, 5200));
      expect(_prompt, findsNothing);
      await shell.teardown(tester);
    });
  });
}
