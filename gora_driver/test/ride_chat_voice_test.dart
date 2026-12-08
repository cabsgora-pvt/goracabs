import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/features/ride/pages/ride_chat_page.dart';
import 'package:gora_driver/features/ride/widgets/chat_ui.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/services/driver_api_service.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// The in-ride chat, driver side: the driver's "Quick chat" messages, the call
// in the bar (only to the person the chat is with), and voice messages sent
// to /rides/:id/messages/voice and played back with the driver's token.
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

const _rec = [0, 0, 0, 24, 102, 116, 121, 112, 77, 52, 65, 32, 1, 2, 3, 4];
const _voiceUrl = '/api/files/1765180000000-abcdef123456.m4a';

late _Recorder _recorder;
late _Player _player;
late DateTime now;
late List<Map<String, dynamic>> server;
late List<http.Request> sent;

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<http.Response> _handle(http.Request req) async {
  sent.add(req);
  final p = req.url.path;
  if (p == '/api/rides/r1/messages' && req.method == 'GET') return _json({'messages': server});
  if (p == '/api/rides/r1/messages' && req.method == 'POST') {
    server = [...server, {'sender': 'driver', 'text': (jsonDecode(req.body) as Map)['text'], 'createdAt': '2026-12-08T10:00:00Z'}];
    return _json({'success': true, 'messages': server});
  }
  if (p == '/api/rides/r1/messages/voice' && req.method == 'POST') {
    server = [
      ...server,
      {'sender': 'driver', 'kind': 'voice', 'text': '🎤 Voice message', 'audio': _voiceUrl, 'durationMs': 5000, 'createdAt': '2026-12-08T10:00:01Z'},
    ];
    return _json({'success': true, 'messages': server});
  }
  if (p == _voiceUrl) return http.Response.bytes([4, 5, 6], 200);
  return _json({}, 404);
}

Iterable<http.Request> _to(String path, [String method = 'POST']) =>
    sent.where((r) => r.url.path == path && r.method == method);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(WidgetTester tester, {String phone = '98250 12345'}) async {
  await tester.pumpWidget(MaterialApp(home: RideChatPage(rideId: 'r1', otherName: 'Manjeet', phone: phone)));
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _run(Future<void> Function() body) => http.runWithClient(body, () => MockClient(_handle));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    AppColors.dark = false;
    _recorder = _Recorder();
    _player = _Player();
    now = DateTime(2026, 12, 8, 10);
    server = [];
    sent = [];
    ChatVoiceKit.recorder = () => _recorder;
    ChatVoiceKit.player = () => _player;
    ChatVoiceKit.now = () => now;
    ChatVoiceKit.newRecordingPath = () async => '/tmp/chat_1.m4a';
    ChatVoiceKit.readFile = (p) async => _rec;
    ChatVoiceKit.deleteFile = (p) async {};
    ChatVoiceKit.keepDownload = (name, bytes) async => '/tmp/voice_$name';
  });
  tearDown(() {
    ChatVoiceKit.reset();
    AppColors.dark = false;
  });

  testWidgets("the driver's quick chat: the six messages; one tap sends it", (tester) async {
    await _run(() async {
      await _open(tester);
      expect(find.text('Quick chat'), findsOneWidget);
      for (final t in [
        'Is your pickup as per the map?',
        "On my way, please don't cancel",
        "I'll be there soon, please wait",
        'Heavy traffic on my way 🚦',
        'Running a bit late, please wait ⏳',
        'I have arrived',
      ]) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      await tester.tap(find.byKey(const ValueKey('quick-1')));
      await _settle(tester);
      expect(_to('/api/rides/r1/messages').map((r) => jsonDecode(r.body)), [
        {'text': "On my way, please don't cancel"},
      ]);
      expect(find.byKey(const ValueKey('quick-0')), findsNothing, reason: 'folded once the chat has begun');
      await _close(tester);
    });
  });

  testWidgets('the call button: only with a phone', (tester) async {
    await _run(() async {
      await _open(tester);
      expect(find.byKey(const ValueKey('chat-call')), findsOneWidget);
      await _close(tester);
      await _open(tester, phone: '');
      expect(find.byKey(const ValueKey('chat-call')), findsNothing);
      await _close(tester);
    });
  });

  test("the chat's call rings the person the chat is with, never someone else", () {
    expect(chatCallPhone(const RideContact(name: 'Manjeet', phone: '98250 12345', role: 'Rider'), 'Manjeet'), '98250 12345');
    expect(chatCallPhone(const RideContact(name: 'Asha', phone: '90000 11111', role: 'Passenger', bookedBy: 'Manjeet'), 'Manjeet'), '',
        reason: 'a passenger booked for: the chat is with the booker');
    expect(chatCallPhone(const RideContact(name: 'Manjeet', phone: '90000 33333', role: 'Passenger', bookedBy: 'Manjeet'), 'Manjeet'), '',
        reason: 'booked for someone of the same name: the chat is with the booker, not this passenger');
    expect(chatCallPhone(const RideContact(name: 'Ravi', phone: '90000 22222', role: 'Receiver'), 'Manjeet'), '',
        reason: "a parcel's receiver");
  });

  testWidgets('mic → record → send: the file goes with its length; it shows as a voice message', (tester) async {
    await _run(() async {
      await _open(tester);
      await tester.tap(find.byKey(const ValueKey('chat-mic')));
      await tester.pump();
      expect(_recorder.calls, ['start']);
      now = now.add(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('0:05'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-send')));
      await _settle(tester);
      final up = _to('/api/rides/r1/messages/voice').single;
      expect(up.headers['Authorization'], 'Bearer t');
      final body = latin1.decode(up.bodyBytes);
      expect(body, contains('name="durationMs"\r\n\r\n5000\r\n'));
      expect(body, contains('filename="voice.m4a"'));
      expect(find.byType(VoiceBubble), findsOneWidget);
      await _close(tester);
    });
  });

  testWidgets("a rider's voice message plays with the driver's token", (tester) async {
    server = [
      {'sender': 'user', 'kind': 'voice', 'text': '🎤 Voice message', 'audio': _voiceUrl, 'durationMs': 9000, 'createdAt': '2026-12-08T09:59:00Z'},
    ];
    await _run(() async {
      await _open(tester);
      expect(find.text('0:09'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('voice-play-$_voiceUrl')));
      await _settle(tester);
      expect(_to(_voiceUrl, 'GET').single.headers['Authorization'], 'Bearer t');
      expect(_player.calls, ['play /tmp/voice_1765180000000-abcdef123456.m4a']);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      await _close(tester);
    });
  });

  testWidgets('dark, 320 px: the chat and the recording bar fit', (tester) async {
    AppColors.dark = true;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _run(() async {
      await _open(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('chat-mic')));
      await tester.pump();
      now = now.add(const Duration(seconds: 12));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('voice-cancel')));
      await tester.pump();
      expect(_recorder.calls, ['start', 'cancel']);
      await _close(tester);
    });
  });

  test('why a voice message did not go', () {
    expect(chatSendError({'code': 'VOICE_TOO_SHORT', '_status': 400}), 'Voice message too short');
    expect(chatSendError({'code': 'VOICE_TOO_LONG', '_status': 400}), 'Voice message is too long (60 seconds at most)');
    expect(chatSendError({'code': 'VOICE_TOO_LARGE', '_status': 413}), 'Voice message is too long (60 seconds at most)');
    expect(chatSendError({'offline': true, 'error': 'No connection'}), 'No connection — message not sent.');
    expect(chatSendError({'code': 'CHAT_CLOSED'}), 'Chat is closed for this ride.');
  });

  test('a voice message is fetched only from our own /api/files/', () async {
    sent = [];
    await _run(() async {
      expect(await DriverApiService.rideVoiceBytes('https://evil.example/a.m4a'), isNull);
      expect(await DriverApiService.rideVoiceBytes('/api/files/../a.m4a'), isNull);
      expect(sent, isEmpty);
      expect(await DriverApiService.rideVoiceBytes(_voiceUrl), [4, 5, 6]);
    });
  });

  testWidgets('from the ride screen: the chat opens with the rider, and its call rings the rider', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
    await shell.openScreen(tester, onRide: shell.ride());
    await shell.act(() async {
      await tester.tap(find.byKey(const Key('trip-chat')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
    });
    final page = tester.widget<RideChatPage>(find.byType(RideChatPage));
    expect(page.otherName, 'Chandrashekhar Balasubramanian');
    expect(page.phone, '+91 98765 43210');
    expect(find.byKey(const ValueKey('chat-call')), findsOneWidget);
    await shell.teardown(tester);
  });

  test('the app may use the microphone (voice messages)', () {
    expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
        contains('<uses-permission android:name="android.permission.RECORD_AUDIO" />'));
  });
}
