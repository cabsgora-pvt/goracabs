// Batch D16: the admin's "how to use the app" videos for captains.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/account/pages/training_videos_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/services/driver_api_service.dart';

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;
MockClient _client() => MockClient((r) async =>
    await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404));

Future<void> _open(WidgetTester tester) => http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: TrainingVideosPage()));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, _client);

const _v1 = {
  'id': 'aaaaaaaaaaaa', 'title': 'How to go online', 'description': 'Turn on GO and wait for rides',
  'url': 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', 'youtubeId': 'dQw4w9WgXcQ', 'thumbnail': null,
};
const _v2 = {'id': 'bbbbbbbbbbbb', 'title': 'Taking cash', 'description': '', 'url': 'https://cdn.example.com/cash.mp4', 'thumbnail': null};

void main() {
  late List<Uri> opened;
  setUp(() {
    _api = (_) => null;
    opened = [];
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = _client;
    TrainingVideosPage.open = (u) async { opened.add(u); return true; };
  });

  testWidgets('lists the videos in order; a tap opens the link', (tester) async {
    _api = (r) => r.url.path.endsWith('/auth/driver/training-videos')
        ? _json({'videos': [_v1, _v2, {'id': 'x', 'title': 'Bad', 'url': 'javascript:alert(1)'}]})
        : null;
    await _open(tester);
    expect(find.text('1. How to go online'), findsOneWidget);
    expect(find.text('Turn on GO and wait for rides'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('2. Taking cash'), 300);
    expect(find.text('2. Taking cash'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pump();
    expect(find.textContaining('Bad'), findsNothing, reason: 'only https links are shown');
    await tester.drag(find.byType(ListView), const Offset(0, 4000));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('training_video_aaaaaaaaaaaa')));
    await tester.pump();
    expect(opened.single.toString(), 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
  });

  testWidgets('nothing opens: told so', (tester) async {
    TrainingVideosPage.open = (u) async => false;
    _api = (r) => _json({'videos': [_v1]});
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('training_video_aaaaaaaaaaaa')));
    await tester.pump();
    expect(find.byKey(const ValueKey('training_open_failed')), findsOneWidget);
  });

  testWidgets('none yet: says so', (tester) async {
    _api = (r) => _json({'videos': []});
    await _open(tester);
    expect(find.byKey(const ValueKey('training_empty')), findsOneWidget);
  });

  testWidgets('load fails: retry works', (tester) async {
    var fail = true;
    _api = (r) => fail ? _json({'error': 'down'}, 500) : _json({'videos': [_v2]});
    await _open(tester);
    expect(find.byKey(const ValueKey('training_retry')), findsOneWidget);
    fail = false;
    await http.runWithClient(() async {
      await tester.tap(find.byKey(const ValueKey('training_retry')));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, _client);
    expect(find.text('1. Taking cash'), findsOneWidget);
  });

  testWidgets('Hindi', (tester) async {
    L10n.debugSet('hi');
    _api = (r) => _json({'videos': []});
    await _open(tester);
    expect(find.text('ट्रेनिंग वीडियो'), findsOneWidget);
  });
}
