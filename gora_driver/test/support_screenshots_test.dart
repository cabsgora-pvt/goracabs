import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/config/app_config.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/support_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/token_store.dart';

// Client item 24: "create ticket me gallery option for image upload" — the
// driver's new support ticket takes up to 3 screenshots from the gallery (or
// the camera), like the rider app: each is uploaded at once as a private file
// (POST /api/upload, multipart file + private=1 + purpose=support, Bearer),
// the ticket is created with `attachments: [url…]`, and the ticket's detail
// shows them (private images load with the Bearer header, Gora's server only).

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

// A real 1×1 PNG, so the thumbnails decode.
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

final _sent = <http.Request>[];
List<http.Request> _calls(String method, String path) =>
    _sent.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

/// The server: uploads answer /api/files/<n>.png (or [uploadFails] times
/// with 413 first); tickets are created and listed.
class _Api {
  int uploads = 0;
  int uploadFails;
  Map<String, dynamic>? ticket;
  _Api({this.uploadFails = 0});

  MockClient client() => MockClient((req) async {
        _sent.add(req);
        final p = req.url.path;
        if (p.endsWith('/upload') && req.method == 'POST') {
          if (uploadFails > 0) {
            uploadFails--;
            return _json({'error': 'File too large (max 5 MB)'}, 413);
          }
          uploads++;
          return _json({'url': '/api/files/1733100000$uploads-abcdef12345$uploads.png', 'private': true});
        }
        if (p.endsWith('/auth/driver/support/tickets') && req.method == 'POST') {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          ticket = {'_id': 't1', 'subject': b['subject'], 'status': 'open', 'attachments': b['attachments'] ?? [],
            'messages': [{'sender': 'driver', 'message': b['message'], 'sentAt': '2026-12-02T10:00:00Z'}],
            'createdAt': '2026-12-02T10:00:00Z', 'updatedAt': '2026-12-02T10:00:00Z'};
          return _json({'success': true, 'ticket': ticket});
        }
        if (p.endsWith('/auth/driver/support/tickets')) return _json({'tickets': [if (ticket != null) ticket]});
        if (p.endsWith('/auth/driver/support/tickets/t1')) return _json({'ticket': ticket});
        return _json({});
      });
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// What the picker was asked for, and what it hands back each time.
final _picks = <(ImageSource, int)>[];
void _picker(List<int> counts) {
  var call = 0;
  TicketScreenshots.pick = (source, limit) async {
    _picks.add((source, limit));
    final n = call < counts.length ? counts[call] : 0;
    call++;
    return [for (var i = 0; i < n; i++) XFile.fromData(_png, name: 'shot_${call}_$i.png', mimeType: 'image/png')];
  };
}

Future<void> _openNewTicket(WidgetTester tester, {ThemeData? theme}) async {
  await tester.pumpWidget(MaterialApp(theme: theme ?? AppTheme.light, home: const SupportPage()));
  await _pumpFor(tester);
  await tester.tap(find.byIcon(Icons.add_rounded));
  await _pumpFor(tester);
}

Future<void> _add(WidgetTester tester, ImageSource source) async {
  await tester.tap(find.byKey(const ValueKey('ticket_add_screenshot')));
  await _pumpFor(tester, 400);
  await tester.tap(find.byKey(ValueKey(source == ImageSource.camera ? 'shot_from_camera' : 'shot_from_gallery')));
  await _pumpFor(tester);
}

String _count(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('ticket_shot_count'))).data!;

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 6));
}

void main() {
  late Future<List<XFile>> Function(ImageSource, int) realPick;
  setUpAll(() => realPick = TicketScreenshots.pick);
  setUp(() {
    _sent.clear();
    _picks.clear();
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 'drv-token'});
  });
  tearDown(() => TicketScreenshots.pick = realPick);

  group('API', () {
    test('upload: multipart file + private=1 + purpose=support with the Bearer; the server link as is', () async {
      final api = _Api();
      final res = await http.runWithClient(() => DriverApiService.uploadSupportScreenshot(_png, filename: 'a.png'), api.client);
      expect(res, {'url': '/api/files/17331000001-abcdef123451.png'}, reason: 'relative, as the ticket takes it');
      final r = _calls('POST', '/upload').single;
      expect(r.url.toString(), '${AppConfig.apiBaseUrl}/upload');
      expect(r.headers['Authorization'], 'Bearer drv-token');
      final body = latin1.decode(r.bodyBytes);
      expect(body, contains('name="private"\r\n\r\n1'));
      expect(body, contains('name="purpose"\r\n\r\nsupport'));
      expect(body, contains('name="file"; filename="a.png"'));
    });

    test('upload refused → the server\'s words; no answer → offline', () async {
      final bad = await http.runWithClient(() => DriverApiService.uploadSupportScreenshot(_png), _Api(uploadFails: 1).client);
      expect(bad, {'error': 'File too large (max 5 MB)', 'httpStatus': 413});
      final off = await http.runWithClient(() => DriverApiService.uploadSupportScreenshot(_png),
          () => MockClient((_) async => throw http.ClientException('no network')));
      expect(off, {'offline': true});
    });

    test('create: attachments only when there are some, at most 3', () async {
      final api = _Api();
      await http.runWithClient(() async {
        await DriverApiService.createSupportTicket('S', 'M');
        await DriverApiService.createSupportTicket('S', 'M', attachments: ['/api/files/1', '/api/files/2', '/api/files/3', '/api/files/4']);
      }, api.client);
      final posts = _calls('POST', '/auth/driver/support/tickets');
      expect(jsonDecode(posts.first.body).containsKey('attachments'), isFalse, reason: 'an old server never sees the field empty');
      expect(jsonDecode(posts.last.body)['attachments'], ['/api/files/1', '/api/files/2', '/api/files/3']);
    });

    test('screenshot headers: the Bearer to Gora\'s server only', () {
      TokenStore.lastKnown = 'drv-token';
      expect(ticketImageHeaders('${AppConfig.serverBaseUrl}/api/files/a.png'), {'Authorization': 'Bearer drv-token'});
      expect(ticketImageHeaders('https://evil.example/api/files/a.png'), isNull);
      TokenStore.lastKnown = null;
      expect(ticketImageHeaders('${AppConfig.serverBaseUrl}/api/files/a.png'), isNull);
      expect(ticketAttachments({'attachments': [' /api/files/a.png ', '', 3]}), ['/api/files/a.png']);
      expect(ticketAttachments({}), isEmpty, reason: 'old tickets have none');
    });
  });

  group('new ticket', () {
    testWidgets('gallery + camera, up to 3: thumbnails, remove, then the ticket carries the links', (tester) async {
      _size(tester, const Size(400, 900));
      final api = _Api();
      _picker([2, 1, 1]);
      await http.runWithClient(() async {
        await _openNewTicket(tester);
        expect(find.text('Screenshots (optional)'), findsOneWidget);
        expect(_count(tester), '0/3');

        await _add(tester, ImageSource.gallery);
        expect(_picks.last, (ImageSource.gallery, 3), reason: 'room for 3');
        expect(find.byKey(const ValueKey('shot_0')), findsOneWidget);
        expect(find.byKey(const ValueKey('shot_1')), findsOneWidget);
        expect(find.byKey(const ValueKey('shot_done_1')), findsOneWidget, reason: 'uploaded at once');
        expect(_count(tester), '2/3');

        await _add(tester, ImageSource.camera);
        expect(_picks.last, (ImageSource.camera, 1));
        expect(_count(tester), '3/3');
        expect(find.byKey(const ValueKey('ticket_add_screenshot')), findsNothing, reason: 'full');

        await tester.tap(find.byKey(const ValueKey('shot_remove_0')));
        await tester.pump();
        expect(_count(tester), '2/3');
        expect(find.byKey(const ValueKey('ticket_add_screenshot')), findsOneWidget);

        await tester.enterText(find.byKey(const ValueKey('ticket_subject')), 'Fare wrong');
        await tester.enterText(find.byKey(const ValueKey('ticket_message')), 'See the screenshots');
        await tester.tap(find.byKey(const ValueKey('ticket_submit')));
        await _pumpFor(tester);
        final body = jsonDecode(_calls('POST', '/auth/driver/support/tickets').single.body) as Map;
        expect(body['subject'], 'Fare wrong');
        expect(body['attachments'], ['/api/files/17331000002-abcdef123452.png', '/api/files/17331000003-abcdef123453.png']);
        expect(find.text('Ticket created'), findsOneWidget);
        expect(find.byKey(const ValueKey('ticket_shots_t1')), findsOneWidget, reason: 'the list shows the count');
        await _close(tester);
      }, api.client);
    });

    testWidgets('a gallery that ignores the limit: the first 3 kept, with a message', (tester) async {
      _size(tester, const Size(400, 900));
      _picker([5]);
      await http.runWithClient(() async {
        await _openNewTicket(tester);
        await _add(tester, ImageSource.gallery);
        expect(_count(tester), '3/3');
        expect(find.text('You can attach up to 3 screenshots'), findsOneWidget);
        expect(_calls('POST', '/upload'), hasLength(3));
        await _close(tester);
      }, _Api().client);
    });

    testWidgets('an upload refused: the reason, Submit blocked, Retry uploads it', (tester) async {
      _size(tester, const Size(400, 900));
      final api = _Api(uploadFails: 1);
      _picker([1]);
      await http.runWithClient(() async {
        await _openNewTicket(tester);
        await _add(tester, ImageSource.gallery);
        expect(find.byKey(const ValueKey('shot_error_0')), findsOneWidget);
        expect(find.text('Screenshot 1: File too large (max 5 MB)'), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('ticket_subject')), 'S');
        await tester.enterText(find.byKey(const ValueKey('ticket_message')), 'M');
        await tester.tap(find.byKey(const ValueKey('ticket_submit')));
        await _pumpFor(tester);
        expect(find.text('A screenshot did not upload. Retry it or remove it.'), findsOneWidget);
        expect(_calls('POST', '/auth/driver/support/tickets'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('shot_retry_0')));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('shot_error_0')), findsNothing);
        expect(find.byKey(const ValueKey('shot_done_0')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('ticket_submit')));
        await _pumpFor(tester);
        expect(jsonDecode(_calls('POST', '/auth/driver/support/tickets').single.body)['attachments'], hasLength(1));
        await _close(tester);
      }, api.client);
    });

    testWidgets('no screenshots: the ticket is sent as before (no attachments field)', (tester) async {
      _size(tester, const Size(400, 900));
      await http.runWithClient(() async {
        await _openNewTicket(tester);
        await tester.enterText(find.byKey(const ValueKey('ticket_subject')), 'S');
        await tester.enterText(find.byKey(const ValueKey('ticket_message')), 'M');
        await tester.tap(find.byKey(const ValueKey('ticket_submit')));
        await _pumpFor(tester);
        expect(jsonDecode(_calls('POST', '/auth/driver/support/tickets').single.body).containsKey('attachments'), isFalse);
        await _close(tester);
      }, _Api().client);
    });

    testWidgets('320 px, dark, Hindi: three screenshots and a failed one fit', (tester) async {
      L10n.debugSet('hi');
      AppColors.dark = true;
      addTearDown(() {
        L10n.debugSet('en');
        AppColors.dark = false;
      });
      _size(tester, const Size(320, 640));
      _picker([3]);
      await http.runWithClient(() async {
        await _openNewTicket(tester, theme: AppTheme.dark);
        expect(find.text('स्क्रीनशॉट (ज़रूरी नहीं)'), findsOneWidget);
        await _add(tester, ImageSource.gallery);
        expect(tester.takeException(), isNull);
        expect(find.textContaining('स्क्रीनशॉट 1: '), findsOneWidget, reason: 'the first upload was refused');
        expect(_count(tester), '3/3');
        await _close(tester);
      }, _Api(uploadFails: 1).client);
    });
  });

  group('ticket detail', () {
    Map<String, dynamic> ticket({List<String>? shots}) => {
          '_id': 't1', 'subject': 'Fare wrong', 'status': 'open',
          if (shots != null) 'attachments': shots,
          'messages': [{'sender': 'driver', 'message': 'See the screenshots', 'sentAt': '2026-12-02T10:00:00Z'}],
        };

    testWidgets('the screenshots as thumbnails with the Bearer; a tap opens them full screen', (tester) async {
      _size(tester, const Size(400, 900));
      final api = _Api()..ticket = ticket(shots: ['/api/files/a.png', '/api/files/b.png']);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(theme: AppTheme.light, home: const SupportTicketDetailPage(ticketId: 't1')));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('ticket_attachments')), findsOneWidget);
        expect(find.text('Your screenshots (2)'), findsOneWidget);
        final img = tester.widget<Image>(find.byKey(const ValueKey('ticket_image_/api/files/a.png')));
        final net = img.image is ResizeImage ? (img.image as ResizeImage).imageProvider as NetworkImage : img.image as NetworkImage;
        expect(net.url, '${AppConfig.serverBaseUrl}/api/files/a.png');
        expect(net.headers, {'Authorization': 'Bearer drv-token'});
        await tester.tap(find.byKey(const ValueKey('ticket_attachment_1')));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('ticket_attachment_viewer')), findsOneWidget);
        expect(find.text('Screenshot 2 of 2'), findsOneWidget);
        await _close(tester);
      }, api.client);
    });

    testWidgets('an older ticket without screenshots: no strip', (tester) async {
      _size(tester, const Size(400, 900));
      final api = _Api()..ticket = ticket();
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(theme: AppTheme.light, home: const SupportTicketDetailPage(ticketId: 't1')));
        await _pumpFor(tester);
        expect(find.text('See the screenshots'), findsOneWidget);
        expect(find.byKey(const ValueKey('ticket_attachments')), findsNothing);
        await _close(tester);
      }, api.client);
    });
  });
}
