import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/ride_ui/chat_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The in-ride chat with no connection, and a microphone refused for good:
//
//  * A text message that got no answer is no longer left "on its way"
//    forever: it is marked "Not sent · Tap to retry", and a tap sends it again.
//  * When the message did reach the server (only the answer was lost), the
//    next read shows it once — the "not sent" copy goes.
//  * Microphone refused: the snack bar offers "Open settings".
// ─────────────────────────────────────────────────────────────────────────────

class _NoMic implements ChatRecorder {
  @override
  Future<bool> hasPermission() async => false;
  @override
  Future<void> start(String p) async {}
  @override
  Future<String?> stop() async => null;
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async {}
}

late List<Map<String, dynamic>> server;
late List<String> posted;
// How the next POSTs go: 'offline' (no answer), 'lost' (stored, answer lost),
// or 'ok'.
late List<String> outcomes;

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

final _api = MockClient((req) async {
  final p = req.url.path;
  if (p == '/api/rides/r-1/messages' && req.method == 'GET') return _json({'messages': server});
  if (p == '/api/rides/r-1/messages' && req.method == 'POST') {
    final text = (jsonDecode(req.body) as Map)['text'] as String;
    posted.add(text);
    final how = outcomes.isEmpty ? 'ok' : outcomes.removeAt(0);
    if (how == 'offline') throw http.ClientException('offline');
    server = [...server, {'sender': 'user', 'text': text, 'createdAt': '2026-12-08T10:00:0${server.length}Z'}];
    if (how == 'lost') throw http.ClientException('connection reset');
    return _json({'success': true, 'messages': server});
  }
  return http.Response('{}', 404);
});

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme,
    home: const RideChatScreen(rideId: 'r-1', otherName: 'Ramesh', phone: '98250 12345'),
  ));
  await _settle(tester);
}

Future<void> _send(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const ValueKey('chat-input')), text);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('chat-send')));
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 'rider-token'});
    server = [];
    posted = [];
    outcomes = [];
  });
  tearDown(ChatVoiceKit.reset);

  testWidgets('no answer: "Not sent · Tap to retry", and a tap sends it again', (tester) async {
    await http.runWithClient(() async {
      await _open(tester);
      outcomes = ['offline'];
      await _send(tester, 'I am at gate 2');
      expect(find.text('I am at gate 2'), findsOneWidget);
      expect(find.text('Not sent · Tap to retry'), findsOneWidget);
      // The 3 s reads keep it (the server does not have it).
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      expect(find.text('Not sent · Tap to retry'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('msg-not-sent')));
      await _settle(tester);
      expect(posted, ['I am at gate 2', 'I am at gate 2']);
      expect(find.text('Not sent · Tap to retry'), findsNothing);
      expect(find.text('I am at gate 2'), findsOneWidget);
      await _close(tester);
    }, () => _api);
  });

  testWidgets('the answer was lost, not the message: the next read shows it once', (tester) async {
    await http.runWithClient(() async {
      await _open(tester);
      outcomes = ['lost'];
      await _send(tester, 'Coming');
      expect(find.text('Not sent · Tap to retry'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      expect(find.text('Not sent · Tap to retry'), findsNothing);
      expect(find.text('Coming'), findsOneWidget);
      expect(posted, ['Coming'], reason: 'nothing was sent twice');
      await _close(tester);
    }, () => _api);
  });

  testWidgets('a repeated text that did not go is still told apart from the copy already sent', (tester) async {
    await http.runWithClient(() async {
      server = [{'sender': 'user', 'text': 'Okay', 'createdAt': '2026-12-08T09:59:00Z'}];
      await _open(tester);
      outcomes = ['offline'];
      await _send(tester, 'Okay');
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      expect(find.text('Okay'), findsNWidgets(2));
      expect(find.text('Not sent · Tap to retry'), findsOneWidget);
      await _close(tester);
    }, () => _api);
  });

  testWidgets('microphone refused: "Open settings" opens the app\'s settings', (tester) async {
    var opened = 0;
    ChatVoiceKit.recorder = () => _NoMic();
    ChatVoiceKit.openSettings = () async {
      opened++;
      return true;
    };
    await http.runWithClient(() async {
      await _open(tester);
      await tester.tap(find.byKey(const ValueKey('chat-mic')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Allow the microphone to send a voice message.'), findsOneWidget);
      await tester.tap(find.text('Open settings'));
      await tester.pump();
      expect(opened, 1);
      expect(find.byKey(const ValueKey('voice-recording')), findsNothing);
      await _close(tester);
    }, () => _api);
  });
}
