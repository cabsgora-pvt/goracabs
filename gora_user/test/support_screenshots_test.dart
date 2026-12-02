import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/hi_account.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Support tickets with screenshots ("create ticket ma image upload rakho").
//
// Up to 3 gallery images, each uploaded as a PRIVATE file
// (POST /api/upload, private=1, purpose=support, rider Bearer) as soon as it
// is picked; a thumbnail with ×, a spinner while it uploads, the server's
// reason with Retry when it fails; Submit sends their urls as `attachments`.
// The ticket's detail shows them as thumbnails that load with the Bearer
// header and open full screen. Hindi, 320 px and dark mode.
// ─────────────────────────────────────────────────────────────────────────────

/// A real 1×1 PNG, so Image.memory has something to decode.
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

// A path too: on IO an XFile's name comes from its path.
XFile _shot(int i) =>
    XFile.fromData(Uint8List.fromList(_png), name: 'shot$i.png', path: 'shot$i.png', mimeType: 'image/png');

Widget _app(Widget child, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: child,
      ),
    );

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// One multipart upload as the server saw it.
class _Upload {
  final String auth;
  final Map<String, String> fields;
  final String? filename;
  _Upload(this.auth, this.fields, this.filename);
}

/// The fake server: uploads (scripted answers per file name, in order; a
/// null or none left = stored as `/api/files/up-<name>`), tickets created, one
/// ticket's detail.
class _Server {
  final uploads = <_Upload>[];
  final created = <Map<String, dynamic>>[];
  final answers = <String, List<http.Response Function()?>>{};
  Map<String, dynamic>? ticket;

  MockClient get client => MockClient(handle);

  Future<http.Response> handle(http.Request req) async {
    final p = req.url.path;
    if (req.method == 'POST' && p == '/api/upload') {
      final body = latin1.decode(req.bodyBytes);
      final fields = <String, String>{};
      for (final m in RegExp(r'name="(\w+)"\r\n\r\n([^\r]*)\r\n').allMatches(body)) {
        fields[m.group(1)!] = m.group(2)!;
      }
      final fn = RegExp(r'name="file"; filename="([^"]*)"').firstMatch(body)?.group(1) ?? '';
      uploads.add(_Upload(req.headers['authorization'] ?? '', fields, fn));
      final scripted = answers[fn];
      final next = scripted == null || scripted.isEmpty ? null : scripted.removeAt(0);
      if (next != null) return next();
      return _json({'url': '/api/files/up-$fn', 'private': true});
    }
    if (req.method == 'POST' && p == '/api/user/support/tickets') {
      created.add(jsonDecode(req.body) as Map<String, dynamic>);
      return _json({'success': true, 'ticket': {'id': 't1', 'subject': 'x', 'status': 'open', 'messages': []}}, 201);
    }
    if (p.startsWith('/api/user/support/tickets/')) return _json({'ticket': ticket});
    return _json({});
  }
}

Future<void> _pump(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Picks hand back [batches] in turn and record the limit asked for.
List<int> _fakePicker(List<List<XFile>> batches) {
  final limits = <int>[];
  TicketScreenshots.pick = (limit) async {
    limits.add(limit);
    return batches.isEmpty ? const [] : batches.removeAt(0);
  };
  return limits;
}

Future<void> _fillForm(WidgetTester tester) async {
  await tester.enterText(find.byKey(const ValueKey('ticket-subject')), 'Charged twice');
  await tester.enterText(find.byKey(const ValueKey('ticket-message')), 'The fare was taken from my wallet and in cash.');
}

Future<void> _tapKey(WidgetTester tester, String key, [int frames = 6]) async {
  final f = find.byKey(ValueKey(key));
  if (key == 'ticket-submit') {
    // An earlier notice ("up to 3 screenshots") sits over the pinned button
    // for a few seconds; the rider would wait it out.
    ScaffoldMessenger.of(tester.element(f)).clearSnackBars();
    await _pump(tester, 4);
  }
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _pump(tester, frames);
}

/// The NetworkImage behind an Image (Image.network with cacheWidth wraps it).
NetworkImage _network(Image img) {
  final p = img.image;
  return (p is ResizeImage ? p.imageProvider : p) as NetworkImage;
}

void main() {
  final realPick = TicketScreenshots.pick;
  setUp(() => SharedPreferences.setMockInitialValues({'user_token': 'rider-token'}));
  tearDown(() => TicketScreenshots.pick = realPick);

  group('create ticket with screenshots', () {
    testWidgets('each pick uploads privately for support; Submit sends the urls', (tester) async {
      _size(tester, const Size(400, 900));
      final server = _Server();
      final limits = _fakePicker([
        [_shot(1), _shot(2)],
      ]);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen(rideId: 'r42')));
        await _pump(tester);
        expect(find.text('0/3'), findsOneWidget);
        await _fillForm(tester);
        await _tapKey(tester, 'ticket-add-screenshot');
        expect(limits, [3], reason: 'room for three');
        expect(find.byKey(const ValueKey('shot-0')), findsOneWidget);
        expect(find.byKey(const ValueKey('shot-1')), findsOneWidget);
        expect(find.byKey(const ValueKey('shot-done-0')), findsOneWidget);
        expect(find.byKey(const ValueKey('shot-done-1')), findsOneWidget);
        expect(find.text('2/3'), findsOneWidget);
        await _tapKey(tester, 'ticket-submit');
      }, () => server.client);

      expect(server.uploads, hasLength(2));
      for (final u in server.uploads) {
        expect(u.auth, 'Bearer rider-token');
        expect(u.fields, {'private': '1', 'purpose': 'support'});
      }
      expect(server.uploads.map((u) => u.filename).toSet(), {'shot1.png', 'shot2.png'});
      expect(server.created, hasLength(1));
      expect(server.created.single['attachments'], ['/api/files/up-shot1.png', '/api/files/up-shot2.png'],
          reason: 'in the order shown');
      expect(server.created.single['rideId'], 'r42');
      expect(server.created.single['subject'], 'Charged twice');
    });

    testWidgets('no screenshots: the body has no attachments, as before', (tester) async {
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await _pump(tester);
        await _fillForm(tester);
        await _tapKey(tester, 'ticket-submit');
      }, () => server.client);
      expect(server.uploads, isEmpty);
      expect(server.created.single.containsKey('attachments'), isFalse);
    });

    testWidgets('at most 3: extras dropped, the add tile goes, × frees a slot', (tester) async {
      _size(tester, const Size(400, 900));
      final server = _Server();
      final limits = _fakePicker([
        [_shot(1), _shot(2), _shot(3), _shot(4)], // a gallery that ignored the limit
        [_shot(5)],
      ]);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await _pump(tester);
        await _fillForm(tester);
        await _tapKey(tester, 'ticket-add-screenshot');
        expect(find.text('You can attach up to 3 screenshots'), findsOneWidget);
        expect(find.byKey(const ValueKey('shot-2')), findsOneWidget);
        expect(find.byKey(const ValueKey('shot-3')), findsNothing);
        expect(find.byKey(const ValueKey('ticket-add-screenshot')), findsNothing, reason: 'full');
        expect(server.uploads, hasLength(3), reason: 'the 4th never uploads');

        // Remove the middle one; one slot opens and the picker is asked for 1.
        await _tapKey(tester, 'shot-remove-1');
        expect(find.text('2/3'), findsOneWidget);
        await _tapKey(tester, 'ticket-add-screenshot');
        expect(limits, [3, 1]);
        await _tapKey(tester, 'ticket-submit');
      }, () => server.client);
      expect(server.created.single['attachments'],
          ['/api/files/up-shot1.png', '/api/files/up-shot3.png', '/api/files/up-shot5.png'],
          reason: 'the removed one is not sent; the 4th was never kept; at most 3');
    });

    testWidgets('a failed upload shows the server\'s reason; Retry or remove, then Submit', (tester) async {
      _size(tester, const Size(400, 900));
      final server = _Server()
        ..answers['shot1.png'] = [() => _json({'error': 'File too large (max 8 MB)'}, 413)]
        ..answers['shot2.png'] = [
          () => _json({'error': 'Too many uploads. Please try again in a while.', 'code': 'UPLOAD_RATE_LIMIT'}, 429),
        ];
      _fakePicker([
        [_shot(1)],
        [_shot(2)],
      ]);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await _pump(tester);
        await _fillForm(tester);
        await _tapKey(tester, 'ticket-add-screenshot');
        expect(find.byKey(const ValueKey('shot-error-0')), findsOneWidget);
        expect(find.text('Screenshot 1: File too large (max 8 MB)'), findsOneWidget);
        expect(find.byKey(const ValueKey('shot-done-0')), findsNothing);

        // Submit is refused while a screenshot is not up.
        await _tapKey(tester, 'ticket-submit');
        expect(find.text('A screenshot did not upload. Retry it or remove it.'), findsOneWidget);
        expect(server.created, isEmpty);

        // Retry: this time the server takes it.
        await _tapKey(tester, 'shot-retry-0');
        expect(find.byKey(const ValueKey('shot-error-0')), findsNothing);
        expect(find.byKey(const ValueKey('shot-done-0')), findsOneWidget);

        // A second one is refused (rate limit) and removed instead.
        await _tapKey(tester, 'ticket-add-screenshot');
        expect(find.text('Screenshot 2: Too many uploads. Please try again in a while.'), findsOneWidget);
        await _tapKey(tester, 'shot-error-remove-1');
        expect(find.byKey(const ValueKey('shot-error-1')), findsNothing);
        expect(find.byKey(const ValueKey('shot-1')), findsNothing);

        await _tapKey(tester, 'ticket-submit');
      }, () => server.client);
      expect(server.uploads, hasLength(3));
      expect(server.created.single['attachments'], ['/api/files/up-shot1.png']);
    });

    testWidgets('offline: says so, and Retry works once back', (tester) async {
      _size(tester, const Size(400, 900));
      var offline = true;
      final server = _Server();
      _fakePicker([
        [_shot(1)],
      ]);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await _pump(tester);
        await _tapKey(tester, 'ticket-add-screenshot');
        expect(find.text('Screenshot 1: Could not reach Gora. Check your connection.'), findsOneWidget);
        offline = false;
        await _tapKey(tester, 'shot-retry-0');
        expect(find.byKey(const ValueKey('shot-done-0')), findsOneWidget);
      }, () => MockClient((req) async {
            if (offline) throw http.ClientException('Failed host lookup');
            return server.handle(req);
          }));
    });

    testWidgets('while uploading: a spinner on the thumbnail and Submit waits', (tester) async {
      _size(tester, const Size(400, 900));
      final server = _Server();
      _fakePicker([
        [_shot(1)],
      ]);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await _pump(tester);
        await _fillForm(tester);
        await tester.tap(find.byKey(const ValueKey('ticket-add-screenshot')));
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const ValueKey('shot-uploading-0')), findsOneWidget);
        expect(find.text('Uploading screenshots…'), findsOneWidget);
        final submit = tester.widget<ElevatedButton>(find.byKey(const ValueKey('ticket-submit')));
        expect(submit.onPressed, isNull);
        await _pump(tester, 10);
        expect(find.byKey(const ValueKey('shot-uploading-0')), findsNothing);
        expect(find.text('Submit Ticket'), findsOneWidget);
      }, () => MockClient((req) async {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            return server.handle(req);
          }));
    });

    testWidgets('a picker that fails (no permission) says so', (tester) async {
      TicketScreenshots.pick = (_) async => throw Exception('photo access denied');
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await _pump(tester);
        await _tapKey(tester, 'ticket-add-screenshot');
      }, () => _Server().client);
      expect(find.text('Could not open your gallery'), findsOneWidget);
      expect(find.byKey(const ValueKey('shot-0')), findsNothing);
    });
  });

  group('ticket detail', () {
    const a1 = '/api/files/1764000000000-0123456789ab.png';
    const a2 = '/api/files/1764000000001-0123456789ab.jpg';
    Map<String, dynamic> ticket({List<String>? attachments}) => {
          'id': 't9',
          'subject': 'Charged twice',
          'status': 'open',
          'attachments': ?attachments,
          'messages': [
            {'sender': 'user', 'message': 'Please refund', 'sentAt': '2026-12-01T10:00:00.000Z'},
          ],
        };

    testWidgets('thumbnails load with the Bearer header; a tap opens them full screen', (tester) async {
      _size(tester, const Size(400, 800));
      final server = _Server()..ticket = ticket(attachments: [a1, a2]);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const TicketDetailScreen(ticketId: 't9')));
        await _pump(tester);
      }, () => server.client);
      expect(find.byKey(const ValueKey('ticket-attachments')), findsOneWidget);
      expect(find.text('Your screenshots (2)'), findsOneWidget);
      final imgs = tester.widgetList<Image>(find.descendant(
          of: find.byKey(const ValueKey('ticket-attachments')), matching: find.byType(Image))).toList();
      expect(imgs, hasLength(2));
      expect(imgs.map((i) => _network(i).url), ['https://goracabs.com$a1', 'https://goracabs.com$a2']);
      for (final i in imgs) {
        expect(_network(i).headers, {'Authorization': 'Bearer rider-token'});
      }

      await tester.tap(find.byKey(const ValueKey('ticket-attachment-1')));
      await _pump(tester, 5);
      expect(find.byKey(const ValueKey('ticket-attachment-viewer')), findsOneWidget);
      expect(find.text('Screenshot 2 of 2'), findsOneWidget);
      final big = tester.widget<Image>(find.descendant(
          of: find.byKey(const ValueKey('ticket-attachment-viewer')), matching: find.byType(Image)).first);
      expect(_network(big).headers, {'Authorization': 'Bearer rider-token'});
      // Swipe back to the first.
      await tester.drag(find.byType(PageView), const Offset(400, 0));
      await _pump(tester, 5);
      expect(find.text('Screenshot 1 of 2'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await _pump(tester, 10);
      expect(find.byKey(const ValueKey('ticket-attachment-viewer')), findsNothing);
      expect(find.byKey(const ValueKey('ticket-attachments')), findsOneWidget, reason: 'back on the ticket');
    });

    testWidgets('an older ticket without attachments shows none', (tester) async {
      final server = _Server()..ticket = ticket();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const TicketDetailScreen(ticketId: 't9')));
        await _pump(tester);
      }, () => server.client);
      expect(find.text('Please refund'), findsOneWidget);
      expect(find.byKey(const ValueKey('ticket-attachments')), findsNothing);
    });

    test('attachments read safely; the token goes only to Gora', () {
      expect(ticketAttachments({}), isEmpty);
      expect(ticketAttachments({'attachments': null}), isEmpty);
      expect(ticketAttachments({'attachments': 'x'}), isEmpty);
      expect(ticketAttachments({'attachments': [a1, '', 3, ' $a2 ']}), [a1, a2]);
      expect(ticketImageHeaders('https://goracabs.com/api/files/x.png', 'tok'), {'Authorization': 'Bearer tok'});
      expect(ticketImageHeaders('https://evil.example/x.png', 'tok'), isEmpty);
      expect(ticketImageHeaders('https://goracabs.com.evil.example/x.png', 'tok'), isEmpty);
      expect(ticketImageHeaders('https://goracabs.com/api/files/x.png', null), isEmpty);
    });
  });

  group('Hindi, 320 px, dark', () {
    tearDown(() => L10n.debugSet('en'));

    /// Opaque light fills of panel size on the dark theme.
    List<String> lightFills(WidgetTester tester) {
      bool light(Color? c) => c != null && c.a > 0.5 && c.computeLuminance() > 0.8;
      final bad = <String>[];
      for (final e in find.byWidgetPredicate((_) => true).evaluate()) {
        final w = e.widget;
        Color? c;
        if (w is DecoratedBox && w.decoration is BoxDecoration) c = (w.decoration as BoxDecoration).color;
        if (w is ColoredBox) c = w.color;
        if (w is Material && w.type != MaterialType.button && w.type != MaterialType.transparency) c = w.color;
        if (w is Scaffold) c = w.backgroundColor;
        if (!light(c)) continue;
        final r = e.renderObject;
        if (r is RenderBox && r.hasSize && (r.size.width < 60 || r.size.height < 40)) continue;
        bad.add('${w.runtimeType} ${c!.toARGB32().toRadixString(16)}');
      }
      return bad;
    }

    for (final dark in [false, true]) {
      testWidgets('create ticket with 3 screenshots, one failed (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 640));
        final server = _Server()..answers['shot1.png'] = [() => _json({'error': 'File too large (max 8 MB)'}, 413)];
        _fakePicker([
          [_shot(1), _shot(2), _shot(3)],
        ]);
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const CreateTicketScreen(), dark: dark));
          await _pump(tester);
          expect(find.text(hiAccount['Screenshots (optional)']!), findsOneWidget);
          expect(find.text(hiAccount['Add screenshot']!), findsOneWidget);
          await _tapKey(tester, 'ticket-add-screenshot');
        }, () => server.client);
        expect(find.textContaining('स्क्रीनशॉट 1: File too large'), findsOneWidget);
        expect(find.text(hiAccount['Retry']!), findsOneWidget);
        expect(find.text('Screenshots (optional)'), findsNothing);
        expect(tester.takeException(), isNull, reason: 'no overflow at 320 px');
        if (dark) expect(lightFills(tester), isEmpty);
      });

      testWidgets('ticket detail with screenshots (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 568));
        final server = _Server()
          ..ticket = {
            'id': 't9', 'subject': 'Charged twice', 'status': 'in_progress',
            'attachments': ['/api/files/1764000000000-0123456789ab.png', '/api/files/1764000000001-0123456789ab.png',
              '/api/files/1764000000002-0123456789ab.png'],
            'messages': [{'sender': 'user', 'message': 'Please refund'}],
          };
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const TicketDetailScreen(ticketId: 't9'), dark: dark));
          await _pump(tester);
        }, () => server.client);
        expect(find.text('आपके स्क्रीनशॉट (3)'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (dark) expect(lightFills(tester), isEmpty);
        await tester.tap(find.byKey(const ValueKey('ticket-attachment-2')));
        await _pump(tester, 5);
        expect(find.text('स्क्रीनशॉट 3 / 3'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
