import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/services/permission_gate.dart';
import 'package:customer_app/services/push_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 18 (review 2026-12-22): on Android 13+ the notification and location
// prompts were asked at the same time, so one of them failed (no GPS pickup,
// or push off for good). Now: location first (home), then notifications —
// one prompt at a time — and a "Don't allow" is not asked again on resume.
// ─────────────────────────────────────────────────────────────────────────────

const _geo = MethodChannel('flutter.baseflow.com/geolocator');

/// Everything the "phone" was asked, in order.
final events = <String>[];
int locationAsks = 0;
bool locationPromptOpen = false;

/// The rider's answer to the location prompt (geolocator: 0 denied,
/// 1 deniedForever, 2 whileInUse) and how long they take to answer.
int locationAnswer = 2;
Duration answerAfter = const Duration(seconds: 2);
int permission = 0; // what checkPermission says now

void fakeGeolocator() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_geo, (call) async {
    switch (call.method) {
      case 'checkPermission':
        return permission;
      case 'requestPermission':
        locationAsks++;
        events.add('location prompt');
        locationPromptOpen = true;
        await Future<void>.delayed(answerAfter);
        locationPromptOpen = false;
        events.add('location answered');
        permission = locationAnswer;
        return locationAnswer;
      case 'isLocationServiceEnabled':
        return false; // no fix needed for these tests
    }
    return null;
  });
}

Future<http.Response> _handle(http.Request req) async => http.Response(jsonEncode({}), 200);
final _api = MockClient(_handle);

Widget _app() => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: const HomeScreen(), navigatorKey: SessionGuard.navigatorKey),
    );

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> openHome(WidgetTester tester) async {
  tester.view.physicalSize = const Size(400, 860);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app());
}

Future<void> teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 12));
  while (tester.takeException() != null) {}
}

void main() {
  setUp(() {
    events.clear();
    locationAsks = 0;
    locationPromptOpen = false;
    locationAnswer = 2;
    answerAfter = const Duration(seconds: 2);
    permission = 0;
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    fakeGeolocator();
    PushPermission.request = () async {
      events.add(locationPromptOpen ? 'notification prompt WHILE location open' : 'notification prompt');
    };
  });

  testWidgets('first start: the location prompt first, the notification prompt only after it is answered',
      (tester) async {
    // Push said at start that it wants the permission (PushService.register).
    PushPermission.want();
    await http.runWithClient(() async {
      await openHome(tester);
      await wait(tester, 1000);
      expect(events, ['location prompt'], reason: 'notifications wait for the location answer');
      await wait(tester, 2500);
      expect(events, ['location prompt', 'location answered', 'notification prompt']);
      await teardown(tester);
    }, () => _api);
  });

  testWidgets('sign-in (ask again) while the location prompt is open: still one after the other', (tester) async {
    SharedPreferences.setMockInitialValues({'user_token': 't', PushPermission.askedKey: true});
    await http.runWithClient(() async {
      await openHome(tester);
      await wait(tester, 500);
      PushPermission.want(force: true);
      await wait(tester, 3000);
      expect(events, ['location prompt', 'location answered', 'notification prompt']);
      await teardown(tester);
    }, () => _api);
  });

  testWidgets('location already allowed: no location prompt, the notification prompt comes at once', (tester) async {
    permission = 2;
    PushPermission.want();
    await http.runWithClient(() async {
      await openHome(tester);
      await wait(tester, 800);
      expect(events, ['notification prompt']);
      expect(locationAsks, 0);
      await teardown(tester);
    }, () => _api);
  });

  testWidgets('"Don\'t allow" location: coming back to the app does not ask again (no loop); the banner\'s button does',
      (tester) async {
    locationAnswer = 0;
    await http.runWithClient(() async {
      await openHome(tester);
      await wait(tester, 3000);
      expect(locationAsks, 1);
      expect(find.byKey(const ValueKey('home-location-banner')), findsOneWidget);
      // The prompt itself pauses and resumes the app; and the rider comes back later.
      for (var i = 0; i < 3; i++) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await wait(tester, 200);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 2500);
      }
      expect(locationAsks, 1, reason: 'never asked again by itself');
      // The rider asks for it: the banner's button.
      await tester.tap(find.byKey(const ValueKey('home-location-settings')));
      await wait(tester, 2500);
      expect(locationAsks, 2);
      await teardown(tester);
    }, () => _api);
  });

  testWidgets('notifications are asked once per install: a later start or resume does not ask again', (tester) async {
    PushPermission.want();
    await http.runWithClient(() async {
      await openHome(tester);
      await wait(tester, 3000);
      expect(events.where((e) => e.startsWith('notification')), hasLength(1));
      // Start / resume: push says again that it wants it.
      PushPermission.want();
      await wait(tester, 500);
      expect(events.where((e) => e.startsWith('notification')), hasLength(1), reason: 'answered once already');
      await teardown(tester);
    }, () => _api);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PushPermission.askedKey), isTrue);
  });

  group('PermissionGate', () {
    test('prompts never overlap: the second waits for the first', () async {
      final log = <String>[];
      final first = Completer<void>();
      final a = PermissionGate.run(() async {
        log.add('a start');
        await first.future;
        log.add('a end');
        return 1;
      });
      final b = PermissionGate.run(() async {
        log.add('b start');
        return 2;
      });
      await Future<void>.delayed(Duration.zero);
      expect(log, ['a start']);
      expect(PermissionGate.asking, isTrue);
      first.complete();
      expect(await a, 1);
      expect(await b, 2);
      expect(log, ['a start', 'a end', 'b start']);
      expect(PermissionGate.asking, isFalse);
    });

    test('a prompt that fails does not block the next', () async {
      final a = PermissionGate.run<int>(() async => throw StateError('no plugin'));
      await expectLater(a, throwsStateError);
      expect(await PermissionGate.run(() async => 3), 3);
    });

    test('two screens asking for location at once share one prompt', () async {
      var calls = 0;
      final answer = Completer<void>();
      PermissionGate.requestLocationImpl = () async {
        calls++;
        await answer.future;
        return LocationPermission.whileInUse;
      };
      final a = PermissionGate.requestLocation();
      final b = PermissionGate.requestLocation();
      answer.complete();
      expect(await a, LocationPermission.whileInUse);
      expect(await b, LocationPermission.whileInUse);
      expect(calls, 1);
    });
  });
}
