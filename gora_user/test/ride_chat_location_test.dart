import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/services/live_location_share.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/ride_ui/chat_location.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Live location in the ride chat, rider side: the 📍 sheet, the share (POST),
// a fresh fix every 10 s while the app is open (PATCH), the bar with Stop
// (DELETE), and every way it ends — by the rider, after 30 min, or when the
// server says so (the ride started).
// ─────────────────────────────────────────────────────────────────────────────

const _loc = '/api/rides/r-1/messages/location';

late DateTime now;
late List<Map<String, dynamic>> server;
late List<http.Request> sent;
late List<bool> locates; // `first` of each position asked for
LiveFix? fix;
Map<String, dynamic>? startAnswer; // null: success
Map<String, dynamic>? patchAnswer; // null: success
int shares = 0;

String _iso(DateTime t) => t.toUtc().toIso8601String();

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<http.Response> _handle(http.Request req) async {
  sent.add(req);
  final p = req.url.path;
  if (p == '/api/rides/r-1/messages' && req.method == 'GET') return _json({'messages': server});
  if (p == '/api/rides/r-9/messages/location') {
    return _json({'success': true, 'messages': [], 'share': {'id': 'R9', 'liveUntil': _iso(now.add(const Duration(minutes: 30)))}, 'live': true});
  }
  if (p == _loc && req.method == 'POST') {
    if (startAnswer != null) return _json(startAnswer!, startAnswer!['status'] as int);
    final b = jsonDecode(req.body) as Map;
    shares++;
    server = [
      for (final m in server) m['kind'] == 'location' ? {...m, 'live': false, 'ended': true} : m,
      {
        '_id': 'L$shares', 'sender': 'user', 'kind': 'location', 'lat': b['lat'], 'lng': b['lng'], 'live': true,
        'text': '📍 Live location', 'locAt': _iso(now), 'createdAt': _iso(now),
        'liveUntil': _iso(now.add(const Duration(minutes: 30))),
      },
    ];
    return _json({'success': true, 'messages': server, 'share': {'id': 'L$shares', 'liveUntil': _iso(now.add(const Duration(minutes: 30)))}});
  }
  if (p == _loc && req.method == 'PATCH') {
    if (patchAnswer != null) return _json(patchAnswer!, patchAnswer!['status'] as int);
    final b = jsonDecode(req.body) as Map;
    server = [
      for (final m in server) m['_id'] == b['id'] ? {...m, 'lat': b['lat'], 'lng': b['lng'], 'locAt': _iso(now)} : m,
    ];
    return _json({'success': true, 'live': true, 'locAt': _iso(now)});
  }
  if (p == _loc && req.method == 'DELETE') {
    server = [for (final m in server) m['kind'] == 'location' ? {...m, 'live': false, 'ended': true} : m];
    return _json({'success': true, 'messages': server});
  }
  return http.Response('{}', 404);
}

final _api = MockClient(_handle);
List<http.Request> _to(String method) => sent.where((r) => r.url.path == _loc && r.method == method).toList();

Future<void> _open(WidgetTester tester, {bool dark = false}) async {
  await tester.pumpWidget(MaterialApp(
    theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
    home: const RideChatScreen(rideId: 'r-1', otherName: 'Ramesh', phone: '98250 12345'),
  ));
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// [d] passes: the clock moves and the timers fire.
Future<void> _wait(WidgetTester tester, Duration d) async {
  now = now.add(d);
  await tester.pump(d);
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  LiveLocationShare.resetForTest();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _run(WidgetTester tester, Future<void> Function() body) => http.runWithClient(body, () => _api);

/// 📍 → the sheet → Share.
Future<void> _share(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('chat-location')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('live-share-go')));
  await tester.pumpAndSettle();
  await _settle(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 'rider-token'});
    now = DateTime.utc(2026, 12, 8, 4, 30); // 10:00 AM IST
    server = [{'_id': 't1', 'sender': 'driver', 'text': 'Where are you?', 'createdAt': _iso(now)}];
    sent = [];
    locates = [];
    fix = const LiveFix(26.2401, 73.0212, accuracy: 9.5);
    startAnswer = null;
    patchAnswer = null;
    shares = 0;
    LiveLocationShare.resetForTest();
    LiveLocationShare.now = () => now;
    LiveLocationShare.locate = ({required bool first}) async {
      locates.add(first);
      return fix;
    };
  });
  tearDown(LiveLocationShare.resetForTest);

  group('share', () {
    testWidgets('📍 → the sheet says what happens → Share: the fix goes, the bubble and the bar show', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('chat-location')));
        await tester.pumpAndSettle();
        expect(find.text('Share live location'), findsNWidgets(2), reason: 'title and button');
        expect(find.text('Ramesh sees where you are on a map, live, until your ride starts (30 min at most).'), findsOneWidget);
        expect(find.text('Keep the Gora app open so it stays live.'), findsOneWidget);
        expect(find.text('Your pickup point and fare do not change.'), findsOneWidget);
        expect(_to('POST'), isEmpty, reason: 'nothing before the rider says so');
        await tester.tap(find.byKey(const ValueKey('live-share-go')));
        await tester.pumpAndSettle();
        await _settle(tester);

        expect(locates, [true], reason: 'one fix, asking for permission');
        final posts = _to('POST');
        expect(posts, hasLength(1));
        expect(jsonDecode(posts.single.body), {'lat': 26.2401, 'lng': 73.0212, 'accuracy': 9.5});
        expect(posts.single.headers['Authorization'], 'Bearer rider-token');
        // The bubble.
        expect(find.byType(LocationBubble), findsOneWidget);
        expect(find.text('Live location'), findsOneWidget);
        expect(find.text('Live · updated ${chatTime(_iso(now))}'), findsOneWidget);
        // The bar.
        expect(find.byKey(const ValueKey('live-share-bar')), findsOneWidget);
        expect(find.text('Sharing live location with Ramesh'), findsOneWidget);
        expect(find.text('Updated ${chatTime(now)} · until ${chatTime(now.add(const Duration(minutes: 30)))}'), findsOneWidget);
        expect(LiveLocationShare.sharingIn('r-1'), isTrue);
        await _close(tester);
      });
    });

    testWidgets('Cancel on the sheet: nothing happens', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-location')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(locates, isEmpty);
        expect(_to('POST'), isEmpty);
        expect(LiveLocationShare.current.value, isNull);
        await _close(tester);
      });
    });

    testWidgets('no position (location off / refused): says so, sends nothing', (tester) async {
      fix = null;
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        expect(find.text('Turn on location to share where you are.'), findsOneWidget);
        expect(_to('POST'), isEmpty);
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        await _close(tester);
      });
    });

    testWidgets('the ride has started: the server says no, in its words; no bar', (tester) async {
      startAnswer = {'status': 409, 'error': 'x', 'code': 'LOCATION_CLOSED'};
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        expect(find.text('Live location is for the pickup only — your ride has started.'), findsOneWidget);
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        expect(LiveLocationShare.current.value, isNull);
        await _close(tester);
      });
    });
  });

  group('live', () {
    testWidgets('a fresh fix every 10 s with the share id; "Updated" moves on', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        fix = const LiveFix(26.2410, 73.0220, accuracy: 6);
        await _wait(tester, const Duration(seconds: 10));
        final p = _to('PATCH');
        expect(p, hasLength(1));
        expect(jsonDecode(p.single.body), {'id': 'L1', 'lat': 26.2410, 'lng': 73.0220, 'accuracy': 6});
        expect(locates, [true, false], reason: 'updates never ask for permission');
        expect(LiveLocationShare.current.value!.lastSent, now, reason: 'the last fix that reached the server');
        // The server's clock, as the driver's bubble shows it.
        patchAnswer = {'status': 200, 'success': true, 'live': true, 'locAt': '2026-12-08T04:31:59.000Z'};
        await _wait(tester, const Duration(seconds: 10));
        expect(LiveLocationShare.current.value!.lastSent, DateTime.utc(2026, 12, 8, 4, 31, 59));
        patchAnswer = null;
        // A minute on: the bar's time follows.
        for (var i = 0; i < 6; i++) {
          await _wait(tester, const Duration(seconds: 10));
        }
        expect(_to('PATCH'), hasLength(8));
        expect(find.text('Updated ${chatTime(now)} · until ${chatTime(DateTime.utc(2026, 12, 8, 5))}'), findsOneWidget);
        expect(chatTime(now), isNot(chatTime(DateTime.utc(2026, 12, 8, 4, 30))));
        await _close(tester);
      });
    });

    testWidgets('no fix this time: nothing sent (never an old place as new)', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        fix = null;
        await _wait(tester, const Duration(seconds: 10));
        expect(_to('PATCH'), isEmpty);
        expect(LiveLocationShare.sharingIn('r-1'), isTrue, reason: 'still on; the next tick tries again');
        await _close(tester);
      });
    });

    testWidgets('in the background nothing is sent; back in the app, a fix at once', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _wait(tester, const Duration(seconds: 30));
        expect(_to('PATCH'), isEmpty);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _settle(tester);
        expect(_to('PATCH'), hasLength(1), reason: 'at once, not at the next tick');
        await _close(tester);
      });
    });

    testWidgets('leaving the chat does not stop it', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Ride'))));
        await _wait(tester, const Duration(seconds: 10));
        expect(_to('PATCH'), hasLength(1));
        expect(LiveLocationShare.sharingIn('r-1'), isTrue);
        // Back in the chat: the bar is there.
        await _open(tester);
        expect(find.byKey(const ValueKey('live-share-bar')), findsOneWidget);
        await _close(tester);
      });
    });

    testWidgets('the ride started (LOCATION_CLOSED on an update): it stops here, the bar goes', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        patchAnswer = {'status': 409, 'error': 'x', 'code': 'LOCATION_CLOSED'};
        await _wait(tester, const Duration(seconds: 10));
        expect(LiveLocationShare.current.value, isNull);
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        await _wait(tester, const Duration(seconds: 20));
        expect(_to('PATCH'), hasLength(1), reason: 'no more tries');
        await _close(tester);
      });
    });

    for (final code in ['LOCATION_ENDED', 'CHAT_CLOSED']) {
      testWidgets('$code on an update: it stops here', (tester) async {
        await _run(tester, () async {
          await _open(tester);
          await _share(tester);
          patchAnswer = {'status': 409, 'error': 'x', 'code': code};
          await _wait(tester, const Duration(seconds: 10));
          expect(LiveLocationShare.current.value, isNull);
          await _close(tester);
        });
      });
    }

    testWidgets('no connection or too fast: it keeps going', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        patchAnswer = {'status': 429, 'error': 'x', 'code': 'RATE_LIMITED'};
        await _wait(tester, const Duration(seconds: 10));
        patchAnswer = {'status': 502, 'error': 'x'};
        await _wait(tester, const Duration(seconds: 10));
        expect(LiveLocationShare.sharingIn('r-1'), isTrue);
        patchAnswer = null;
        await _wait(tester, const Duration(seconds: 10));
        expect(_to('PATCH'), hasLength(3));
        await _close(tester);
      });
    });

    testWidgets('30 minutes: it stops by itself', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        for (var i = 0; i < 179; i++) {
          await _wait(tester, const Duration(seconds: 10));
        }
        expect(LiveLocationShare.sharingIn('r-1'), isTrue, reason: '29 min 50 s');
        final before = _to('PATCH').length;
        await _wait(tester, const Duration(seconds: 10));
        expect(LiveLocationShare.current.value, isNull, reason: '30 min');
        expect(_to('PATCH'), hasLength(before), reason: 'nothing sent past the end');
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        await _close(tester);
      });
    });
  });

  group('how long', () {
    testWidgets("the server's length (here 20 min) counts, on this phone's clock", (tester) async {
      await _run(tester, () async {
        await _open(tester);
        // The server's clock is 2 h off this phone's: only the length matters.
        final serverNow = now.add(const Duration(hours: 2));
        server = [
          {'_id': 'L1', 'sender': 'user', 'kind': 'location', 'lat': 26.24, 'lng': 73.02, 'live': true,
           'locAt': _iso(serverNow), 'createdAt': _iso(serverNow), 'liveUntil': _iso(serverNow.add(const Duration(minutes: 20)))},
        ];
        startAnswer = {'status': 200, 'success': true, 'messages': server,
          'share': {'id': 'L1', 'liveUntil': _iso(serverNow.add(const Duration(minutes: 20)))}};
        await _share(tester);
        expect(LiveLocationShare.current.value!.until, now.add(const Duration(minutes: 20)));
        await _close(tester);
      });
    });

    testWidgets('the server does not say: 30 min', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        startAnswer = {'status': 200, 'success': true, 'messages': server, 'share': {'id': 'L1'}};
        await _share(tester);
        expect(LiveLocationShare.current.value!.until, now.add(const Duration(minutes: 30)));
        await _close(tester);
      });
    });
  });

  group('stop', () {
    testWidgets('Stop on the bar: DELETE, the bar goes, the bubble says Ended', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        await tester.tap(find.byKey(const ValueKey('live-share-stop')));
        await _settle(tester);
        expect(_to('DELETE'), hasLength(1));
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        expect(find.text('Ended · last updated ${chatTime(_iso(now))}'), findsOneWidget);
        await _wait(tester, const Duration(seconds: 20));
        expect(_to('PATCH'), isEmpty, reason: 'no updates after Stop');
        await _close(tester);
      });
    });

    testWidgets('while sharing, the 📍 sheet offers Stop', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        await tester.tap(find.byKey(const ValueKey('chat-location')));
        await tester.pumpAndSettle();
        expect(find.text("You're sharing your live location"), findsOneWidget);
        expect(find.text('Until ${chatTime(now.add(const Duration(minutes: 30)))}. It stops by itself when your ride starts.'), findsOneWidget);
        await tester.tap(find.text('Keep sharing'));
        await tester.pumpAndSettle();
        expect(_to('DELETE'), isEmpty);
        expect(LiveLocationShare.sharingIn('r-1'), isTrue);
        await tester.tap(find.byKey(const ValueKey('chat-location')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('live-share-sheet-stop')));
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(_to('DELETE'), hasLength(1));
        expect(LiveLocationShare.current.value, isNull);
        await _close(tester);
      });
    });

    testWidgets('sharing again: a new share replaces the old one', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await _share(tester);
        await tester.tap(find.byKey(const ValueKey('live-share-stop')));
        await _settle(tester);
        await _share(tester);
        expect(_to('POST'), hasLength(2));
        expect(LiveLocationShare.current.value?.id, 'L2');
        await _wait(tester, const Duration(seconds: 10));
        expect(jsonDecode(_to('PATCH').single.body)['id'], 'L2');
        expect(find.byType(LocationBubble), findsNWidgets(2));
        expect(find.textContaining('Ended ·'), findsOneWidget);
        expect(find.textContaining('Live · updated'), findsOneWidget);
        await _close(tester);
      });
    });
  });

  testWidgets('a share in another ride replaces this one: only the new one sends', (tester) async {
    await _run(tester, () async {
      await _open(tester);
      await _share(tester);
      final res = await LiveLocationShare.start('r-9');
      expect(res['share'], isNotNull);
      expect(LiveLocationShare.current.value?.rideId, 'r-9');
      sent.clear();
      await _wait(tester, const Duration(seconds: 10));
      final patches = sent.where((r) => r.method == 'PATCH').map((r) => r.url.path).toList();
      expect(patches, ['/api/rides/r-9/messages/location']);
      await LiveLocationShare.stop();
      sent.clear();
      await _wait(tester, const Duration(seconds: 30));
      expect(sent.where((r) => r.method == 'PATCH'), isEmpty, reason: 'no timer left behind');
      await _close(tester);
    });
  });

  group('look', () {
    testWidgets("another ride's share does not show a bar here", (tester) async {
      await _run(tester, () async {
        LiveLocationShare.current.value = LiveShare(rideId: 'r-9', id: 'X', until: now.add(const Duration(minutes: 5)), lastSent: now);
        await _open(tester);
        expect(find.byKey(const ValueKey('live-share-bar')), findsNothing);
        LiveLocationShare.current.value = null;
        await _close(tester);
      });
    });

    testWidgets('Hindi, dark, 320 px: sheet, bar and bubble in Hindi, nothing overflows', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _run(tester, () async {
        await _open(tester, dark: true);
        await tester.tap(find.byKey(const ValueKey('chat-location')));
        await tester.pumpAndSettle();
        expect(find.text('लाइव लोकेशन भेजें'), findsNWidgets(2));
        expect(find.text('आपका पिकअप पॉइंट और किराया नहीं बदलेगा।'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('live-share-go')));
        await tester.pumpAndSettle();
        await _settle(tester);
        expect(find.text('Ramesh को लाइव लोकेशन भेज रहे हैं'), findsOneWidget);
        expect(find.text('लाइव लोकेशन'), findsOneWidget);
        expect(find.text('लाइव · ${chatTime(_iso(now))} पर अपडेट'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _close(tester);
      });
    });
  });

  testWidgets('every message shows the time it was sent; a location shows its own; none while on its way', (tester) async {
    final t1 = _iso(now.subtract(const Duration(minutes: 3)));
    final t2 = _iso(now.subtract(const Duration(minutes: 1)));
    server = [
      {'sender': 'driver', 'text': 'Where are you?', 'createdAt': t1},
      {'sender': 'user', 'text': 'Near the gate', 'createdAt': t2},
      {'sender': 'user', 'kind': 'voice', 'text': '🎤 Voice message', 'audio': '/api/files/1-abcdef123456.m4a', 'durationMs': 4000, 'createdAt': _iso(now)},
      {'_id': 'L1', 'sender': 'user', 'kind': 'location', 'lat': 26.24, 'lng': 73.02, 'live': true, 'locAt': _iso(now), 'createdAt': _iso(now)},
      {'sender': 'driver', 'text': 'no time yet', 'createdAt': ''},
    ];
    await _run(tester, () async {
      await _open(tester);
      final times = tester.widgetList<Text>(find.byKey(const ValueKey('msg-time'))).map((t) => t.data).toList();
      // Newest at the bottom: the list is built from the bottom up.
      expect(times.toSet(), {chatTime(t1), chatTime(t2), chatTime(_iso(now))});
      expect(times, hasLength(3), reason: 'two texts and the voice message; not the location, not the one with no time');
      expect(find.descendant(of: find.byType(LocationBubble), matching: find.byKey(const ValueKey('msg-time'))), findsNothing);
      expect(find.text('Live · updated ${chatTime(_iso(now))}'), findsOneWidget);
      await _close(tester);
    });
  });

  test('chatTime: 12-hour clock on this phone', () {
    expect(chatTime(DateTime(2026, 12, 8, 0, 5)), '12:05 AM');
    expect(chatTime(DateTime(2026, 12, 8, 9, 7)), '9:07 AM');
    expect(chatTime(DateTime(2026, 12, 8, 12, 0)), '12:00 PM');
    expect(chatTime(DateTime(2026, 12, 8, 23, 59)), '11:59 PM');
    expect(chatTime(null), '');
    expect(chatTime('junk'), '');
  });
}
