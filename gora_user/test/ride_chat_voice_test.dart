import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/ride_ui/chat_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The in-ride chat, rider side: the "Quick chat" card, the bar (call, send,
// mic) and voice messages — recorded, sent to /rides/:id/messages/voice, and
// played back from the private file with the rider's token.
// ─────────────────────────────────────────────────────────────────────────────

class _Recorder implements ChatRecorder {
  bool permission = true;
  final calls = <String>[];
  String? path;
  @override
  Future<bool> hasPermission() async => permission;
  @override
  Future<void> start(String p) async {
    calls.add('start');
    path = p;
  }

  @override
  Future<String?> stop() async {
    calls.add('stop');
    return path;
  }

  @override
  Future<void> cancel() async => calls.add('cancel');
  @override
  Future<void> dispose() async => calls.add('dispose');
}

class _Player implements ChatPlayer {
  final pos = StreamController<Duration>.broadcast();
  final done = StreamController<void>.broadcast();
  final calls = <String>[];
  @override
  Stream<Duration> get onPosition => pos.stream;
  @override
  Stream<void> get onComplete => done.stream;
  @override
  Future<void> playFile(String path) async => calls.add('play $path');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> resume() async => calls.add('resume');
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> dispose() async => calls.add('dispose');
}

const _rec = [0, 0, 0, 24, 102, 116, 121, 112, 77, 52, 65, 32, 1, 2, 3, 4]; // "....ftypM4A ...."
const _voiceUrl = '/api/files/1765180000000-abcdef123456.m4a';

late _Recorder _recorder;
late _Player _player;
late DateTime now;
late List<Map<String, dynamic>> server;
late List<http.Request> sent;
late List<String> deleted;
late Map<String, List<int>> kept;
Map<String, dynamic>? voiceAnswer; // null: success
int fileStatus = 200;

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<http.Response> _handle(http.Request req) async {
  sent.add(req);
  final p = req.url.path;
  if (p == '/api/rides/r-1/messages' && req.method == 'GET') return _json({'messages': server}, 200);
  if (p == '/api/rides/r-1/messages' && req.method == 'POST') {
    final text = (jsonDecode(req.body) as Map)['text'];
    server = [...server, {'sender': 'user', 'text': text, 'createdAt': '2026-12-08T10:00:00Z'}];
    return _json({'success': true, 'messages': server}, 200);
  }
  if (p == '/api/rides/r-1/messages/voice' && req.method == 'POST') {
    if (voiceAnswer != null) return _json(voiceAnswer!, voiceAnswer!['status'] as int);
    server = [
      ...server,
      {'sender': 'user', 'kind': 'voice', 'text': '🎤 Voice message', 'audio': _voiceUrl, 'durationMs': 7000, 'createdAt': '2026-12-08T10:00:01Z'},
    ];
    return _json({'success': true, 'messages': server}, 200);
  }
  if (p == _voiceUrl) {
    return fileStatus == 200
        ? http.Response.bytes([9, 8, 7], 200, headers: {'content-type': 'audio/mp4'})
        : http.Response('{"error":"Not found"}', fileStatus);
  }
  return http.Response('{}', 404);
}

final _api = MockClient(_handle);
Iterable<http.Request> _to(String path, [String method = 'POST']) =>
    sent.where((r) => r.url.path == path && r.method == method);

Future<void> _open(WidgetTester tester, {String phone = '98250 12345', bool dark = false}) async {
  await tester.pumpWidget(MaterialApp(
    theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
    home: RideChatScreen(rideId: 'r-1', otherName: 'Ramesh', phone: phone),
  ));
  await _settle(tester);
}

/// Lets the network round trips (token, request, answer) finish.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _run(WidgetTester tester, Future<void> Function() body) =>
    http.runWithClient(body, () => _api);

Future<void> _tick(WidgetTester tester, Duration d) async {
  now = now.add(d);
  await tester.pump(const Duration(milliseconds: 300));
  await _settle(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 'rider-token'});
    _recorder = _Recorder();
    _player = _Player();
    now = DateTime(2026, 12, 8, 10);
    server = [];
    sent = [];
    deleted = [];
    kept = {};
    voiceAnswer = null;
    fileStatus = 200;
    ChatVoiceKit.recorder = () => _recorder;
    ChatVoiceKit.player = () => _player;
    ChatVoiceKit.now = () => now;
    ChatVoiceKit.newRecordingPath = () async => '/tmp/chat_1.m4a';
    ChatVoiceKit.readFile = (p) async => _rec;
    ChatVoiceKit.deleteFile = (p) async => deleted.add(p);
    ChatVoiceKit.keepDownload = (name, bytes) async {
      kept[name] = bytes;
      return '/tmp/voice_$name';
    };
  });
  tearDown(ChatVoiceKit.reset);

  group('quick chat', () {
    testWidgets('an empty chat: the card is open with the six ready messages; one tap sends it', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        expect(find.text('Quick chat'), findsOneWidget);
        for (var i = 0; i < 6; i++) {
          expect(find.byKey(ValueKey('quick-$i')), findsOneWidget);
        }
        expect(find.text('Where are you?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('quick-2')));
        await _settle(tester);
        expect(_to('/api/rides/r-1/messages').map((r) => jsonDecode(r.body)), [
          {'text': 'Where are you?'},
        ]);
        expect(find.text('Where are you?'), findsOneWidget, reason: 'the bubble; the card folded away');
        expect(find.byKey(const ValueKey('quick-0')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('quick-chat-toggle')));
        await tester.pump();
        expect(find.byKey(const ValueKey('quick-0')), findsOneWidget, reason: 'the header opens it again');
        await _close(tester);
      });
    });

    testWidgets('a chat with messages starts folded; the header opens it', (tester) async {
      server = [{'sender': 'driver', 'text': 'Reaching in 2 minutes', 'createdAt': '2026-12-08T09:59:00Z'}];
      await _run(tester, () async {
        await _open(tester);
        expect(find.text('Reaching in 2 minutes'), findsOneWidget);
        expect(find.text('Quick chat'), findsOneWidget);
        expect(find.byKey(const ValueKey('quick-0')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('quick-chat-toggle')));
        await tester.pump();
        expect(find.byKey(const ValueKey('quick-5')), findsOneWidget);
        await _close(tester);
      });
    });
  });

  group('the bar', () {
    testWidgets("the call button: with the driver's phone only", (tester) async {
      await _run(tester, () async {
        await _open(tester);
        expect(find.byKey(const ValueKey('chat-call')), findsOneWidget);
        await _close(tester);
        await _open(tester, phone: '');
        expect(find.byKey(const ValueKey('chat-call')), findsNothing);
        await _close(tester);
      });
    });

    testWidgets('send does nothing while the box is empty, then sends what was typed', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        ChatRoundButton send() => tester.widget<ChatRoundButton>(find.byKey(const ValueKey('chat-send')));
        expect(send().onTap, isNull, reason: 'grey and off while empty');
        await tester.tap(find.byKey(const ValueKey('chat-send')));
        await tester.pump();
        expect(_to('/api/rides/r-1/messages'), isEmpty);
        await tester.enterText(find.byKey(const ValueKey('chat-input')), '   ');
        await tester.pump();
        expect(send().onTap, isNull, reason: 'spaces are not a message');
        await tester.enterText(find.byKey(const ValueKey('chat-input')), '  Gate 2  ');
        await tester.pump();
        expect(send().onTap, isNotNull);
        await tester.tap(find.byKey(const ValueKey('chat-send')));
        await _settle(tester);
        expect(_to('/api/rides/r-1/messages').map((r) => jsonDecode(r.body)), [
          {'text': 'Gate 2'},
        ]);
        await _close(tester);
      });
    });

    testWidgets('dark theme: everything fits at 320 px', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _run(tester, () async {
        await _open(tester, dark: true);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(seconds: 3));
        expect(tester.takeException(), isNull, reason: 'the recording bar fits too');
        await tester.tap(find.byKey(const ValueKey('voice-cancel')));
        await tester.pump();
        await _close(tester);
      });
    });
  });

  group('voice messages: recording and sending', () {
    testWidgets('mic → the recording bar and its clock; send → the file goes with its length', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        expect(_recorder.calls, ['start']);
        expect(_recorder.path, '/tmp/chat_1.m4a');
        expect(find.byKey(const ValueKey('voice-recording')), findsOneWidget);
        expect(find.byKey(const ValueKey('chat-input')), findsNothing);
        await _tick(tester, const Duration(seconds: 7));
        expect(find.text('0:07'), findsOneWidget);
        expect(find.text('Recording…'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('voice-send')));
        await _settle(tester);
        expect(_recorder.calls, ['start', 'stop']);
        final up = _to('/api/rides/r-1/messages/voice').single;
        expect(up.headers['Authorization'], 'Bearer rider-token');
        expect(up.headers['content-type'], startsWith('multipart/form-data'));
        final body = latin1.decode(up.bodyBytes);
        expect(body, contains('name="durationMs"\r\n\r\n7000\r\n'));
        expect(body, contains('name="file"; filename="voice.m4a"'));
        expect(body, contains(latin1.decode(_rec)));
        expect(deleted, ['/tmp/chat_1.m4a'], reason: 'the recording is not kept on the phone');
        expect(find.byType(VoiceBubble), findsOneWidget);
        expect(find.text('0:07'), findsOneWidget, reason: 'the bubble shows its length');
        expect(find.text('🎤 Voice message'), findsNothing, reason: 'that line is for old apps');
        expect(find.byKey(const ValueKey('chat-input')), findsOneWidget);
        await _close(tester);
      });
    });

    testWidgets('while it uploads: a "Sending…" bubble', (tester) async {
      final gate = Completer<void>();
      await http.runWithClient(() async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(seconds: 3));
        await tester.tap(find.byKey(const ValueKey('voice-send')));
        await _settle(tester);
        expect(find.text('Sending…'), findsOneWidget);
        expect(find.byType(VoiceBubble), findsOneWidget);
        gate.complete();
        await _settle(tester);
        expect(find.text('Sending…'), findsNothing);
        await _close(tester);
      }, () => MockClient((req) async {
            if (req.url.path.endsWith('/voice')) await gate.future;
            return _handle(req);
          }));
    });

    testWidgets('shorter than a second: not sent', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(milliseconds: 600));
        await tester.tap(find.byKey(const ValueKey('voice-send')));
        await _settle(tester);
        expect(_to('/api/rides/r-1/messages/voice'), isEmpty);
        expect(find.text('Voice message too short'), findsOneWidget);
        expect(deleted, ['/tmp/chat_1.m4a']);
        await _close(tester);
      });
    });

    testWidgets('cancel throws it away', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(seconds: 4));
        await tester.tap(find.byKey(const ValueKey('voice-cancel')));
        await tester.pump();
        expect(_recorder.calls, ['start', 'cancel']);
        expect(_to('/api/rides/r-1/messages/voice'), isEmpty);
        expect(find.byKey(const ValueKey('chat-input')), findsOneWidget);
        await _close(tester);
      });
    });

    testWidgets('no microphone permission: says so, records nothing', (tester) async {
      _recorder.permission = false;
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        expect(_recorder.calls, isEmpty);
        expect(find.text('Allow the microphone to send a voice message.'), findsOneWidget);
        expect(find.byKey(const ValueKey('voice-recording')), findsNothing);
        await _close(tester);
      });
    });

    testWidgets('a minute at most: then it sends by itself', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(seconds: 59));
        expect(_to('/api/rides/r-1/messages/voice'), isEmpty);
        await _tick(tester, const Duration(seconds: 2));
        final up = _to('/api/rides/r-1/messages/voice').single;
        expect(latin1.decode(up.bodyBytes), contains('name="durationMs"\r\n\r\n60000\r\n'));
        await _close(tester);
      });
    });

    testWidgets('refused by the server: the bubble goes and the reason shows', (tester) async {
      voiceAnswer = {'status': 409, 'error': 'Chat is closed for this ride', 'code': 'CHAT_CLOSED'};
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(seconds: 3));
        await tester.tap(find.byKey(const ValueKey('voice-send')));
        await _settle(tester);
        expect(find.byType(VoiceBubble), findsNothing);
        expect(find.text('Chat is closed — it is open only while your ride is live.'), findsOneWidget);
        await _close(tester);
      });
    });

    testWidgets('too long for the server: its own words', (tester) async {
      voiceAnswer = {'status': 400, 'error': 'Voice message is too long', 'code': 'VOICE_TOO_LONG'};
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        await _tick(tester, const Duration(seconds: 3));
        await tester.tap(find.byKey(const ValueKey('voice-send')));
        await _settle(tester);
        expect(find.text('Voice message is too long (60 seconds at most)'), findsOneWidget);
        await _close(tester);
      });
    });

    testWidgets('the app goes to the background: the recording is thrown away', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(_recorder.calls, ['start', 'cancel']);
        expect(find.byKey(const ValueKey('voice-recording')), findsNothing);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _close(tester);
      });
    });
  });

  group('voice messages: playing', () {
    setUp(() => server = [
          {'sender': 'driver', 'kind': 'voice', 'text': '🎤 Voice message', 'audio': _voiceUrl, 'durationMs': 12000, 'createdAt': '2026-12-08T09:59:00Z'},
        ]);

    testWidgets("play: fetched with the rider's token, played from the phone; pause, resume, the end", (tester) async {
      await _run(tester, () async {
        await _open(tester);
        expect(find.text('0:12'), findsOneWidget);
        expect(find.text('🎤 Voice message'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
        await _settle(tester);
        final get = _to(_voiceUrl, 'GET').single;
        expect(get.url.toString(), 'https://goracabs.com$_voiceUrl');
        expect(get.headers['Authorization'], 'Bearer rider-token');
        expect(kept, {'1765180000000-abcdef123456.m4a': [9, 8, 7]});
        expect(_player.calls, ['play /tmp/voice_1765180000000-abcdef123456.m4a']);
        expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
        _player.pos.add(const Duration(seconds: 3));
        await tester.pump();
        expect(find.text('0:03'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
        await tester.pump();
        expect(_player.calls.last, 'pause');
        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
        await tester.pump();
        expect(_player.calls.last, 'resume');
        _player.done.add(null);
        await tester.pump();
        expect(find.text('0:12'), findsOneWidget, reason: 'back to its length');
        // Played again: from the phone, not downloaded twice.
        await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
        await _settle(tester);
        expect(_to(_voiceUrl, 'GET'), hasLength(1));
        expect(_player.calls.where((c) => c.startsWith('play ')), hasLength(2));
        await _close(tester);
      });
    });

    testWidgets("the file does not come: \"Can't play\"", (tester) async {
      fileStatus = 404;
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
        await _settle(tester);
        expect(find.text("Can't play"), findsOneWidget);
        expect(_player.calls, isEmpty);
        await _close(tester);
      });
    });

    testWidgets('recording stops what plays', (tester) async {
      await _run(tester, () async {
        await _open(tester);
        await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
        await _settle(tester);
        await tester.tap(find.byKey(const ValueKey('chat-mic')));
        await tester.pump();
        expect(_player.calls.last, 'stop');
        await tester.tap(find.byKey(const ValueKey('voice-cancel')));
        await tester.pump();
        await _close(tester);
      });
    });

    testWidgets('a plain message (and one from an old app) stays text', (tester) async {
      server = [
        {'sender': 'driver', 'text': 'Reaching', 'createdAt': '2026-12-08T09:59:00Z'},
        {'sender': 'driver', 'kind': 'voice', 'text': '🎤 Voice message', 'createdAt': '2026-12-08T09:59:30Z'},
      ];
      await _run(tester, () async {
        await _open(tester);
        expect(find.text('Reaching'), findsOneWidget);
        expect(find.text('🎤 Voice message'), findsOneWidget, reason: 'no file to play: its words');
        expect(find.byType(VoiceBubble), findsNothing);
        await _close(tester);
      });
    });
  });

  group('the API', () {
    test('a voice message is fetched only from our own /api/files/', () async {
      await http.runWithClient(() async {
        expect(await ApiService.rideVoiceBytes('https://evil.example/a.m4a'), isNull);
        expect(await ApiService.rideVoiceBytes('/uploads/1-abc.m4a'), isNull);
        expect(await ApiService.rideVoiceBytes('/api/files/../x.m4a'), isNull);
        expect(sent, isEmpty, reason: 'the token went nowhere');
        expect(await ApiService.rideVoiceBytes(_voiceUrl), [9, 8, 7]);
      }, () => _api);
    });

    test('a refused voice message brings back the code and the status', () async {
      voiceAnswer = {'status': 429, 'error': 'Too many voice messages', 'code': 'RATE_LIMITED'};
      await http.runWithClient(() async {
        final res = await ApiService.sendRideVoice('r-1', _rec, 3000);
        expect(res['code'], 'RATE_LIMITED');
        expect(res['httpStatus'], 429);
      }, () => _api);
    });
  });
}
