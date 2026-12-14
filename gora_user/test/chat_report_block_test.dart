import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/chat_block.dart';

import 'active_ride_screen_test.dart' as ride;

// ─────────────────────────────────────────────────────────────────────────────
// The ride chat's ⋮ menu (C3):
//
//  * Report: a reason (abusive / harassment / spam / other) and an optional
//    note → POST /rides/:id/report-issue {kind: 'chat_report', note}. After 5
//    the server answers 429 {code: 'REPORT_LIMIT'}. A sent report offers to
//    block the driver's messages too.
//  * Block messages: on this phone, for this ride. The driver's messages are
//    hidden behind a banner with Unblock, and the live ride screen's chat
//    badge stops counting them.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

final reports = <Map<String, dynamic>>[];
http.Response Function() reportAnswer = () => _json({'success': true, 'reported': true});

final _messages = [
  {'sender': 'driver', 'text': 'Where are you exactly?', 'createdAt': '2026-12-14T10:00:00Z'},
  {'sender': 'user', 'text': 'At gate 2', 'createdAt': '2026-12-14T10:00:05Z'},
  {'sender': 'driver', 'text': 'Pay me extra or I cancel', 'createdAt': '2026-12-14T10:00:09Z'},
];

final _api = MockClient((req) async {
  final p = req.url.path;
  if (p == '/api/rides/r-1/messages') return _json({'messages': _messages});
  if (p == '/api/rides/r-1/report-issue' && req.method == 'POST') {
    reports.add(jsonDecode(req.body) as Map<String, dynamic>);
    return reportAnswer();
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

Future<void> _menu(WidgetTester tester, String item) async {
  await tester.tap(find.byKey(const ValueKey('chat-menu')));
  await _settle(tester);
  await tester.tap(find.byKey(ValueKey(item)));
  await _settle(tester);
}

Future<void> _report(WidgetTester tester, {String reason = 'Harassment', String note = ''}) async {
  await _menu(tester, 'chat-menu-report');
  expect(find.text('Report this chat'), findsOneWidget);
  // Nothing goes without a reason.
  expect(tester.widget<ElevatedButton>(find.byKey(const ValueKey('chat-report-send'))).onPressed, isNull);
  await tester.tap(find.byKey(ValueKey('chat-report-$reason')));
  await tester.pump();
  if (note.isNotEmpty) await tester.enterText(find.byKey(const ValueKey('chat-report-note')), note);
  await tester.tap(find.byKey(const ValueKey('chat-report-send')));
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

Future<List<String>> _savedBlocks() async {
  final raw = (await SharedPreferences.getInstance()).getString(ChatBlockStore.prefsKey);
  return raw == null ? [] : (jsonDecode(raw) as List).cast<String>();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 'rider-token'});
    reports.clear();
    reportAnswer = () => _json({'success': true, 'reported': true});
  });

  group('the report call', () {
    test('kind chat_report; the reason and the note in `note` (≤ 500); a message id when given', () async {
      await http.runWithClient(() async {
        await ApiService.reportChat('r-1', note: chatReportNote('Harassment', '  keeps asking for more money  '));
        await ApiService.reportChat('r-1', note: chatReportNote('Spam', ''), messageId: 'm7');
        await ApiService.reportChat('r-1', note: 'x' * 700);
      }, () => _api);
      expect(reports[0], {'kind': 'chat_report', 'note': 'Harassment — keeps asking for more money'});
      expect(reports[1], {'kind': 'chat_report', 'note': 'Spam', 'messageId': 'm7'});
      expect((reports[2]['note'] as String).length, 500);
      expect(chatReportNote('Other', 'y' * 600).length, 500);
    });

    test('the reasons the sheet offers', () {
      expect(kChatReportReasons.map((r) => r.$1), ['Abusive', 'Harassment', 'Spam', 'Other']);
    });
  });

  group('chat screen', () {
    testWidgets('Report → sent → "also block?" → Block: the driver\'s messages are hidden', (tester) async {
      await http.runWithClient(() async {
        await _open(tester);
        expect(find.text('Pay me extra or I cancel'), findsOneWidget);
        await _report(tester, note: 'keeps asking for more money');
        expect(reports.single, {'kind': 'chat_report', 'note': 'Harassment — keeps asking for more money'});
        expect(find.text('Also block messages from Ramesh for this trip?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chat-report-block')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsOneWidget);
        expect(find.text('You blocked messages from this driver for this trip'), findsOneWidget);
        expect(find.text('Pay me extra or I cancel'), findsNothing);
        expect(find.text('Where are you exactly?'), findsNothing);
        expect(find.text('At gate 2'), findsOneWidget, reason: 'the rider\'s own messages stay');
        expect(await _savedBlocks(), ['r-1']);
        await _close(tester);
      }, () => _api);
    });

    testWidgets('Report → "Not now": nothing blocked', (tester) async {
      await http.runWithClient(() async {
        await _open(tester);
        await _report(tester, reason: 'Abusive');
        expect(reports.single, {'kind': 'chat_report', 'note': 'Abusive'});
        await tester.tap(find.text('Not now'));
        await _settle(tester);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsNothing);
        expect(find.text('Pay me extra or I cancel'), findsOneWidget);
        expect(await _savedBlocks(), isEmpty);
        await _close(tester);
      }, () => _api);
    });

    final refusals = <String, (http.Response Function(), String)>{
      'the 6th report (REPORT_LIMIT)': (
        () => _json({'error': 'You have already reported this ride', 'code': 'REPORT_LIMIT'}, 429),
        'You have already reported this chat. Gora will review it.'
      ),
      'another 429': (() => _json({'error': 'Slow down'}, 429), 'Too many reports. Please try again later.'),
      'an older server (400)': (() => _json({'error': 'Unknown issue kind'}, 400), 'Could not send the report. Please try again.'),
      'offline': (() => throw http.ClientException('offline'), 'No connection — report not sent.'),
    };
    refusals.forEach((name, how) {
      testWidgets('$name: says so, offers no block', (tester) async {
        reportAnswer = how.$1;
        await http.runWithClient(() async {
          await _open(tester);
          await _report(tester, reason: 'Spam');
          expect(find.text(how.$2), findsOneWidget);
          expect(find.text('Also block messages from Ramesh for this trip?'), findsNothing);
          await _close(tester);
        }, () => _api);
      });
    });

    testWidgets('Block from the menu; it stays blocked when the chat is opened again; Unblock brings them back',
        (tester) async {
      await http.runWithClient(() async {
        await _open(tester);
        await _menu(tester, 'chat-menu-block');
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsOneWidget);
        expect(find.text('Pay me extra or I cancel'), findsNothing);
        await _close(tester);

        await _open(tester);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsOneWidget);
        expect(find.text('Pay me extra or I cancel'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('chat-unblock')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsNothing);
        expect(find.text('Pay me extra or I cancel'), findsOneWidget);
        expect(await _savedBlocks(), isEmpty);
        // The menu offers Block again.
        await tester.tap(find.byKey(const ValueKey('chat-menu')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('chat-menu-block')), findsOneWidget);
        await _close(tester);
      }, () => _api);
    });

    testWidgets('reporting an already blocked chat just thanks the rider', (tester) async {
      SharedPreferences.setMockInitialValues({'user_token': 'rider-token', ChatBlockStore.prefsKey: jsonEncode(['r-1'])});
      await http.runWithClient(() async {
        await _open(tester);
        await _report(tester, reason: 'Other', note: 'rude');
        expect(reports.single['note'], 'Other — rude');
        expect(find.text('Also block messages from Ramesh for this trip?'), findsNothing);
        expect(find.text('Thanks. Gora will review this chat.'), findsOneWidget);
        await _close(tester);
      }, () => _api);
    });
  });

  group('block store', () {
    test('per ride, newest 30 kept', () async {
      await ChatBlockStore.block('a');
      await ChatBlockStore.block('b');
      expect(await ChatBlockStore.isBlocked('a'), isTrue);
      expect(await ChatBlockStore.isBlocked('c'), isFalse);
      await ChatBlockStore.unblock('a');
      expect(await ChatBlockStore.isBlocked('a'), isFalse);
      for (var i = 0; i < 40; i++) {
        await ChatBlockStore.block('r$i');
      }
      final saved = await _savedBlocks();
      expect(saved.length, ChatBlockStore.maxRides);
      expect(saved.last, 'r39');
      expect(saved, isNot(contains('b')));
    });
  });

  group('live ride screen badge', () {
    for (final blocked in [false, true]) {
      testWidgets(blocked ? 'blocked: new driver messages are not counted' : 'not blocked: new driver messages show on the badge',
          (tester) async {
        SharedPreferences.setMockInitialValues({
          'user_token': 't',
          if (blocked) ChatBlockStore.prefsKey: jsonEncode(['ride123']),
        });
        var fromDriver = 1;
        await ride.pumpRide(
          tester,
          ride.rideJson(status: 'accepted', uiPhase: 'assigned', uiPhaseLabel: 'Driver on the way'),
          ride.kCommon,
          override: (req) async => req.url.path.endsWith('/ride123/messages')
              ? _json({'messages': [for (var i = 0; i < fromDriver; i++) {'sender': 'driver', 'text': 'm$i'}]})
              : null,
        );
        // The first count is the baseline; then two new ones arrive.
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        fromDriver = 3;
        for (var i = 0; i < 24; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(find.byKey(const ValueKey('chat-unread')), blocked ? findsNothing : findsOneWidget);
        if (!blocked) expect(find.text('2'), findsWidgets);
        await ride.teardown(tester);
      });
    }
  });
}
