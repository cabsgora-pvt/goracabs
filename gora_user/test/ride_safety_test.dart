import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/config/app_config.dart';
import 'package:customer_app/l10n/hi_account.dart';
import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/emergency_actions_screen.dart';
import 'package:customer_app/screens/settings_screen.dart';
import 'package:customer_app/services/push_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/ride_safety.dart';

import 'active_ride_screen_test.dart' show ApiCall, act, kCommon, pumpRide, rideJson, teardown;

// ─────────────────────────────────────────────────────────────────────────────
// Rider safety (widgets/ride_safety.dart):
//  • RideCheck — "Is everything OK?" on the live ride: I'm OK answers it,
//    Get help answers it and opens SOS at once.
//  • Auto-share — Settings → "Share my rides automatically", and the one-tap
//    "Share this ride with …" banner when Gora could not text the contacts.
// Every call goes to a MockClient.
// ─────────────────────────────────────────────────────────────────────────────

Map<String, dynamic> _ongoing({Map<String, dynamic>? check, Map<String, dynamic>? autoShare}) =>
    rideJson(status: 'ongoing', uiPhase: 'ongoing', uiPhaseLabel: 'On trip')
      ..addAll({'rideCheck': ?check, 'autoShare': ?autoShare});

final _launched = <String>[];

Future<void> _settle(WidgetTester tester, [int steps = 6]) async {
  await tester.pump();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Map<String, dynamic> _body(ApiCall c) => jsonDecode(c.body) as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDownAll(() => WidgetController.hitTestWarningShouldBeFatal = false);

  setUp(() {
    SharedPreferences.setMockInitialValues({'token': 'test'});
    _launched.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      if (call.method == 'launch') _launched.add('${(call.arguments as Map)['url']}');
      return true;
    });
  });

  group('pure helpers', () {
    test('openRideCheckOf: only an ongoing ride with a check id', () {
      expect(openRideCheckOf(null), isNull);
      expect(openRideCheckOf({'status': 'ongoing'}), isNull);
      expect(openRideCheckOf({'status': 'ongoing', 'rideCheck': {'kind': 'long_stop'}}), isNull);
      expect(openRideCheckOf({'status': 'completed', 'rideCheck': {'id': 'c1', 'kind': 'long_stop'}}), isNull);
      expect(openRideCheckOf({'status': 'ongoing', 'rideCheck': {'id': 'c1', 'kind': 'deviation'}}),
          {'id': 'c1', 'kind': 'deviation', 'at': null});
      expect(rideCheckMessage('deviation'), contains('different way'));
      expect(rideCheckMessage('long_stop'), contains('stopped'));
    });

    test('showTripShareBanner: ongoing, manual, with contacts', () {
      expect(showTripShareBanner({'status': 'ongoing', 'autoShare': {'manual': true, 'contacts': 2}}), isTrue);
      expect(showTripShareBanner({'status': 'ongoing', 'autoShare': {'manual': false, 'contacts': 2}}), isFalse);
      expect(showTripShareBanner({'status': 'ongoing', 'autoShare': {'manual': true, 'contacts': 0}}), isFalse);
      expect(showTripShareBanner({'status': 'accepted', 'autoShare': {'manual': true, 'contacts': 2}}), isFalse);
      expect(showTripShareBanner({'status': 'ongoing'}), isFalse);
    });

    test('contactNamesLine', () {
      expect(contactNamesLine([]), 'your emergency contacts');
      expect(contactNamesLine([{'name': 'Asha'}]), 'Asha');
      expect(contactNamesLine([{'name': 'Asha'}, {'name': ' '}, {'name': 'Ravi'}]), 'Asha and Ravi');
      expect(contactNamesLine([{'name': 'Asha'}, {'name': 'Ravi'}, {'name': 'Meena'}, {'name': 'Om'}]),
          'Asha, Ravi and 2 more');
    });

    test('autoShareModeLabel', () {
      expect(autoShareModes, ['off', 'always', 'night']);
      expect(autoShareModeLabel('always'), 'Every ride');
      expect(autoShareModeLabel('night'), 'Only at night (10 PM–6 AM)');
      expect(autoShareModeLabel('junk'), 'Off');
    });

    test('tripShareUrlOf opens only Gora live-ride links', () {
      final base = AppConfig.serverBaseUrl;
      expect(tripShareUrlOf({'type': 'trip_share', 'url': '$base/track/abc123'}).toString(), '$base/track/abc123');
      expect(tripShareUrlOf({'type': 'ride_update', 'url': '$base/track/abc123'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': '$base/track/'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': 'https://evil.example/track/abc'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': '$base.evil.example/track/abc'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': '$base/admin'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': '$base/track/abc/../../admin'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': 'http://goracabs.com/track/abc'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share', 'url': 'https://x@goracabs.com/track/abc'}), isNull);
      expect(tripShareUrlOf({'type': 'trip_share'}), isNull);
    });
  });

  group('RideCheckCard', () {
    testWidgets('shows the question and calls back; busy disables both buttons', (tester) async {
      var ok = 0, help = 0;
      Widget card(bool busy) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(body: RideCheckCard(kind: 'long_stop', busy: busy, onOk: () => ok++, onHelp: () => help++)));
      await tester.pumpWidget(card(false));
      expect(find.text('Is everything OK?'), findsOneWidget);
      expect(find.text('Your ride has been stopped for a while.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ride-check-ok')));
      await tester.tap(find.byKey(const ValueKey('ride-check-help')));
      expect((ok, help), (1, 1));
      await tester.pumpWidget(card(true));
      WidgetController.hitTestWarningShouldBeFatal = false;
      addTearDown(() => WidgetController.hitTestWarningShouldBeFatal = true);
      await tester.tap(find.byKey(const ValueKey('ride-check-ok')), warnIfMissed: false);
      expect((ok, help), (1, 1));
    });

    testWidgets('Hindi', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(body: RideCheckCard(kind: 'deviation', onOk: () {}, onHelp: () {}))));
      expect(find.text(hiRide['Is everything OK?']!), findsOneWidget);
      expect(find.text(hiRide['Your ride seems to be going a different way.']!), findsOneWidget);
      expect(find.text(hiRide["I'm OK"]!), findsOneWidget);
      expect(find.text(hiRide['Get help']!), findsOneWidget);
      expect(find.text('Is everything OK?'), findsNothing);
    });
  });

  group('RideCheck on the live ride', () {
    testWidgets("I'm OK answers the check and hides the card", (tester) async {
      final log = <ApiCall>[];
      final ride = _ongoing(check: {'id': 'chk1', 'kind': 'long_stop', 'at': '2026-12-17T10:00:00Z'});
      await pumpRide(tester, ride, kCommon, log: log, override: (req) async {
        if (req.url.path.endsWith('/ride-check')) {
          return http.Response(jsonEncode({'success': true, 'check': {'id': 'chk1', 'kind': 'long_stop', 'answer': 'ok'}}), 200);
        }
        return null;
      });
      expect(find.byKey(const ValueKey('ride-check-card')), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-check-ok')));
        await _settle(tester);
      });
      final sent = log.where((c) => c.url.path.endsWith('/rides/ride123/ride-check')).toList();
      expect(sent.length, 1);
      expect(sent.single.method, 'POST');
      expect(_body(sent.single), {'checkId': 'chk1', 'answer': 'ok'});
      expect(find.byKey(const ValueKey('ride-check-card')), findsNothing);
      // The next poll still carries the check (the server may lag): it stays hidden.
      await act(() async => tester.pump(const Duration(seconds: 4)));
      expect(find.byKey(const ValueKey('ride-check-card')), findsNothing);
      await teardown(tester);
    });

    testWidgets("I'm OK that fails keeps the card and says so", (tester) async {
      final ride = _ongoing(check: {'id': 'chk2', 'kind': 'deviation'});
      await pumpRide(tester, ride, kCommon, override: (req) async {
        if (req.url.path.endsWith('/ride-check')) return http.Response(jsonEncode({'error': 'boom'}), 500);
        return null;
      });
      expect(find.text('Your ride seems to be going a different way.'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-check-ok')));
        await _settle(tester);
      });
      expect(find.text('Could not send. Please try again.'), findsOneWidget);
      expect(find.byKey(const ValueKey('ride-check-card')), findsOneWidget);
      await teardown(tester);
    });

    testWidgets('Get help opens SOS and tells Gora', (tester) async {
      final log = <ApiCall>[];
      final ride = _ongoing(check: {'id': 'chk3', 'kind': 'long_stop'});
      await pumpRide(tester, ride, kCommon, log: log, pushed: true);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('ride-check-help')));
        await _settle(tester);
      });
      expect(find.byType(EmergencyActionsScreen), findsOneWidget);
      final sent = log.where((c) => c.url.path.endsWith('/ride-check')).toList();
      expect(sent.map(_body).toList(), [{'checkId': 'chk3', 'answer': 'help'}]);
      await teardown(tester);
      // The SOS screen's 8 s location lookup has to time out.
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('no card without a check, or once the ride is not ongoing', (tester) async {
      await pumpRide(tester, _ongoing(), kCommon);
      expect(find.byKey(const ValueKey('ride-check-card')), findsNothing);
      await teardown(tester);
      await pumpRide(tester,
          rideJson(status: 'accepted', uiPhase: 'assigned')..['rideCheck'] = {'id': 'x', 'kind': 'long_stop'}, kCommon);
      expect(find.byKey(const ValueKey('ride-check-card')), findsNothing);
      await teardown(tester);
    });
  });

  group('auto-share banner on the live ride', () {
    testWidgets('names the contacts; Share sends the live link by text; close hides it', (tester) async {
      SharedPreferences.setMockInitialValues({
        'token': 'test',
        'sos_contacts_v1': jsonEncode([
          {'id': 'a', 'name': 'Asha', 'phone': '9876500001'},
          {'id': 'b', 'name': 'Ravi', 'phone': '9876500002'},
        ]),
      });
      final ride = _ongoing(autoShare: {'manual': true, 'contacts': 2});
      await pumpRide(tester, ride, kCommon);
      expect(find.byKey(const ValueKey('trip-share-banner')), findsOneWidget);
      expect(find.text('Share this ride with Asha and Ravi'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('trip-share-now')));
        await _settle(tester);
      });
      expect(find.text('Text my emergency contacts (2)'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('trip-share-sms')));
        await _settle(tester);
      });
      expect(_launched.length, 1);
      final sms = Uri.parse(_launched.single);
      expect(sms.scheme, 'sms');
      expect(sms.path, '9876500001,9876500002');
      expect(sms.queryParameters['body'], contains('${AppConfig.serverBaseUrl}/track/tok_ride123'));
      // Shared: the banner has done its job.
      expect(find.byKey(const ValueKey('trip-share-banner')), findsNothing);
      await teardown(tester);
    });

    testWidgets('close hides it; no banner when Gora texted them itself', (tester) async {
      await pumpRide(tester, _ongoing(autoShare: {'manual': true, 'contacts': 1}), kCommon);
      expect(find.text('Share this ride with your emergency contacts'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('trip-share-dismiss')));
      await tester.pump();
      expect(find.byKey(const ValueKey('trip-share-banner')), findsNothing);
      await teardown(tester);
      await pumpRide(tester, _ongoing(autoShare: {'manual': false, 'contacts': 2, 'sms': 2}), kCommon);
      expect(find.byKey(const ValueKey('trip-share-banner')), findsNothing);
      await teardown(tester);
    });
  });

  group('Settings → Share my rides automatically', () {
    late List<ApiCall> log;
    late Map<String, dynamic> state;
    late bool failPost;

    MockClient client() => MockClient((req) async {
          log.add(ApiCall(req.method, req.url, req.body));
          if (req.url.path.endsWith('/user/auto-share')) {
            if (req.method == 'POST') {
              if (failPost) return http.Response(jsonEncode({'error': 'Server down'}), 500);
              state['mode'] = (jsonDecode(req.body) as Map)['mode'];
            }
            return http.Response(jsonEncode({'success': true, ...state}), 200);
          }
          return http.Response('{}', 200);
        });

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(theme: AppTheme.lightTheme, home: const SettingsScreen()),
        ));
        await _settle(tester, 4);
      }, client);
    }

    setUp(() {
      log = [];
      failPost = false;
      state = {'mode': 'off', 'smsReady': false, 'contacts': 2};
    });

    testWidgets('the tile shows the saved mode; picking one saves it', (tester) async {
      state['mode'] = 'night';
      await open(tester);
      final tile = find.byKey(const ValueKey('settings-auto-share'));
      expect(find.descendant(of: tile, matching: find.text('Only at night (10 PM–6 AM)')), findsOneWidget);
      await http.runWithClient(() async {
        await tester.tap(tile);
        await _settle(tester);
        expect(find.byKey(const ValueKey('auto-share-no-contacts')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('auto-share-always')));
        await _settle(tester);
      }, client);
      final posts = log.where((c) => c.method == 'POST' && c.url.path.endsWith('/user/auto-share')).toList();
      expect(posts.map(_body).toList(), [{'mode': 'always'}]);
      expect(find.descendant(of: tile, matching: find.text('Every ride')), findsOneWidget);
    });

    testWidgets('a failed save goes back to the old mode and says so', (tester) async {
      failPost = true;
      await open(tester);
      final tile = find.byKey(const ValueKey('settings-auto-share'));
      await http.runWithClient(() async {
        await tester.tap(tile);
        await _settle(tester);
        await tester.tap(find.byKey(const ValueKey('auto-share-night')));
        await _settle(tester);
      }, client);
      expect(find.text('Could not save. Please try again.'), findsOneWidget);
      expect(find.descendant(of: tile, matching: find.text('Off')), findsOneWidget);
    });

    testWidgets('no contacts: the sheet says to add one first', (tester) async {
      state['contacts'] = 0;
      await open(tester);
      await http.runWithClient(() async {
        await tester.tap(find.byKey(const ValueKey('settings-auto-share')));
        await _settle(tester);
      }, client);
      expect(find.byKey(const ValueKey('auto-share-no-contacts')), findsOneWidget);
    });

    testWidgets('Hindi', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      await open(tester);
      expect(find.text(hiAccount['Share my rides automatically']!), findsOneWidget);
      await http.runWithClient(() async {
        await tester.tap(find.byKey(const ValueKey('settings-auto-share')));
        await _settle(tester);
      }, client);
      expect(find.text(hiAccount['Every ride']!), findsOneWidget);
      expect(find.text(hiAccount['Only at night (10 PM–6 AM)']!), findsOneWidget);
    });
  });

  test('every new string has Hindi', () {
    const ride = [
      'Is everything OK?',
      'Your ride has been stopped for a while.',
      'Your ride seems to be going a different way.',
      'Get help',
      "I'm OK",
      'your emergency contacts',
      '{a} and {b}',
      '{a}, {b} and {n} more',
      'I am on a Gora ride. Follow it live here: {link}',
      'Share this ride with {names}',
      'They can follow it live until it ends.',
      'Share live ride',
      'My live Gora ride',
    ];
    const account = [
      'Share my rides automatically',
      'Off',
      'Every ride',
      'Only at night (10 PM–6 AM)',
      'When a ride starts, your emergency contacts get a text with a link to follow it live.',
      'When a ride starts, you get a one-tap button to send your emergency contacts a link to follow it live.',
      'Add an emergency contact first, so there is someone to share with.',
      'Could not save. Please try again.',
    ];
    L10n.debugSet('hi');
    addTearDown(() => L10n.debugSet('en'));
    final missing = [
      for (final s in ride) if (hiRide[s] == null || s.tr == s) s,
      for (final s in account) if (hiAccount[s] == null || s.tr == s) s,
    ];
    expect(missing, isEmpty);
  });
}
