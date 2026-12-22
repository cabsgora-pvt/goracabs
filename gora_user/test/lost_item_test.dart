import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/lost_item_screen.dart';
import 'package:customer_app/screens/ride_history_screen.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/screens/trip_detail_screen.dart';
import 'package:customer_app/services/push_open.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/server_errors.dart';

// ─────────────────────────────────────────────────────────────────────────────
// "Lost an item?" on Trip details (GET/POST /api/rides/:id/lost-item), the
// captain's answer on the card and in the ticket, and what a tapped ride
// reminder / lost-item push opens. Hindi, 320 px and dark mode.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

Widget _app(Widget child, {bool dark = false, GlobalKey<NavigatorState>? navKey}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        navigatorKey: navKey,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: child,
      ),
    );

Future<void> _pump(WidgetTester tester, [int frames = 8]) async {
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

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _pump(tester, 10);
}

/// A history row as ride_history_screen builds it (the fields the card reads).
Map<String, dynamic> _row({String id = 'r1', String status = 'Completed', String service = 'taxi', Duration ago = const Duration(days: 2)}) => {
      'id': id,
      'status': status,
      'rawStatus': status.toLowerCase(),
      'service': service,
      'completedAt': DateTime.now().subtract(ago).toUtc().toIso8601String(),
      'from': 'Law Garden',
      'to': 'Airport',
      'driver': 'Ramesh',
      'fare': '₹120',
      'baseFare': 120,
    };

/// The fake server.
class _Server {
  final calls = <http.Request>[];
  Map<String, dynamic> lostGet = {'canReport': true, 'maxDescription': 300, 'lostItem': null, 'windowEndsAt': '2031-01-01T00:00:00Z'};
  http.Response Function(Map<String, dynamic> body)? onReport;
  bool offline = false;
  Map<String, dynamic>? ticket;

  MockClient get client => MockClient((req) async {
        calls.add(req);
        final p = req.url.path;
        if (offline) throw http.ClientException('offline');
        if (req.method == 'GET' && p.endsWith('/lost-item')) return _json(lostGet);
        if (req.method == 'POST' && p.endsWith('/lost-item')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          if (onReport != null) return onReport!(b);
          final item = {'ticketId': 't9', 'status': 'reported', 'open': true, 'description': b['description'], 'note': ''};
          // Like the real server: the ride's GET now returns the open report.
          lostGet = {...lostGet, 'canReport': false, 'lostItem': item};
          return _json({'success': true, 'created': true, 'lostItem': item}, 201);
        }
        if (req.method == 'POST' && p == '/api/upload') return _json({'url': '/api/files/up-photo.png', 'private': true});
        if (p.startsWith('/api/user/support/tickets/')) return _json({'ticket': ticket});
        if (p.endsWith('/rides/user')) {
          return _json({'rides': [
            {'_id': 'h1', 'service': 'taxi', 'status': 'completed', 'fare': 120, 'totalFare': 120, 'pickupAddress': 'Law Garden',
             'dropAddress': 'Airport', 'createdAt': DateTime.now().subtract(const Duration(days: 1, hours: 1)).toUtc().toIso8601String(),
             'completedAt': DateTime.now().subtract(const Duration(days: 1)).toUtc().toIso8601String(), 'paymentMode': 'cash'},
          ], 'hasMore': false});
        }
        return _json({});
      });

  List<http.Request> sent(String method, String suffix) =>
      calls.where((r) => r.method == method && r.url.path.endsWith(suffix)).toList();
}

Future<void> _card(WidgetTester tester, _Server s, Map<String, dynamic> ride, {bool dark = false}) async {
  await http.runWithClient(() async {
    await tester.pumpWidget(_app(Scaffold(body: ListView(children: [LostItemCard(ride: ride)])), dark: dark));
    await _pump(tester);
  }, () => s.client);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 'rider-token'});
    L10n.debugSet('en');
    PushOpen.reset();
  });
  tearDown(() => L10n.debugSet('en'));

  group('which rides offer it', () {
    test('completed taxi / rental / outstation within 7 days', () {
      final now = DateTime.now();
      expect(lostItemOffered(_row(), now: now), isTrue);
      expect(lostItemOffered(_row(service: 'rental'), now: now), isTrue);
      expect(lostItemOffered(_row(service: 'outstation'), now: now), isTrue);
      expect(lostItemOffered(_row(ago: const Duration(days: 6, hours: 23)), now: now), isTrue);
      expect(lostItemOffered(_row(ago: const Duration(days: 7, minutes: 5)), now: now), isFalse);
      expect(lostItemOffered(_row(service: 'delivery'), now: now), isFalse, reason: 'parcels: the rider was not in the vehicle');
      expect(lostItemOffered(_row(service: 'hire_driver'), now: now), isFalse, reason: 'the captain drove the rider\'s car');
      expect(lostItemOffered(_row(status: 'Cancelled'), now: now), isFalse);
      expect(lostItemOffered({..._row(), 'completedAt': ''}, now: now), isFalse, reason: 'unknown end: not offered');
    });

    testWidgets('cancelled rides, parcels and hires do not ask the server', (tester) async {
      final s = _Server();
      for (final r in [_row(status: 'Cancelled'), _row(service: 'delivery'), _row(service: 'hire_driver')]) {
        await _card(tester, s, r);
        expect(find.byKey(const ValueKey('lost-item-card')), findsNothing);
      }
      expect(s.calls, isEmpty);
      await _teardown(tester);
    });

    testWidgets('the server says no (past 7 days, no report): nothing shown', (tester) async {
      final s = _Server()..lostGet = {'canReport': false, 'code': 'LOST_WINDOW_PASSED', 'lostItem': null};
      await _card(tester, s, _row(ago: const Duration(days: 9)));
      expect(s.sent('GET', '/rides/r1/lost-item'), hasLength(1));
      expect(find.byKey(const ValueKey('lost-item-card')), findsNothing);
      await _teardown(tester);
    });

    testWidgets('server unreachable: offered by the app\'s own rule only', (tester) async {
      final s = _Server()..offline = true;
      await _card(tester, s, _row());
      expect(find.byKey(const ValueKey('lost-item-report')), findsOneWidget);
      await _card(tester, s, _row(id: 'r2', ago: const Duration(days: 8)));
      expect(find.byKey(const ValueKey('lost-item-card')), findsNothing);
      await _teardown(tester);
    });
  });

  group('report', () {
    testWidgets('Report → form → required text → POST → the card shows "asked your captain"', (tester) async {
      _size(tester, const Size(400, 900));
      final s = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Scaffold(body: ListView(children: [LostItemCard(ride: _row())]))));
        await _pump(tester);
        expect(find.text('Lost an item?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lost-item-report')));
        await _pump(tester);
        expect(find.text('Report a lost item'), findsOneWidget);
        expect(find.textContaining('Your phone number is not shared'), findsOneWidget);
        // Empty: refused in the app, nothing sent.
        await tester.tap(find.byKey(const ValueKey('lost-item-submit')));
        await _pump(tester);
        expect(find.text('Please say what you lost'), findsOneWidget);
        expect(s.sent('POST', '/lost-item'), isEmpty);
        await tester.enterText(find.byKey(const ValueKey('lost-item-text')), '  Black backpack on the back seat ');
        await tester.tap(find.byKey(const ValueKey('lost-item-submit')));
        await _pump(tester, 12);
      }, () => s.client);
      final posts = s.sent('POST', '/rides/r1/lost-item');
      expect(posts, hasLength(1));
      expect(jsonDecode(posts.single.body), {'description': 'Black backpack on the back seat'});
      expect(posts.single.headers['authorization'], 'Bearer rider-token');
      expect(find.text('Report a lost item'), findsNothing, reason: 'back on the trip');
      expect(find.text("Report sent. We've asked your captain to check."), findsOneWidget);
      expect(find.byKey(const ValueKey('lost-item-status-reported')), findsOneWidget);
      expect(find.text('"Black backpack on the back seat"'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('the text field stops at the server\'s limit (300)', (tester) async {
      await tester.pumpWidget(_app(const LostItemReportScreen(rideId: 'r1')));
      await tester.enterText(find.byKey(const ValueKey('lost-item-text')), 'x' * 400);
      await tester.pump();
      final tf = tester.widget<TextField>(find.byKey(const ValueKey('lost-item-text')));
      expect(tf.maxLength, 300);
      expect(tf.controller!.text.length, 300);
      await _teardown(tester);
    });

    testWidgets('one photo: uploaded privately for support, sent with the report', (tester) async {
      _size(tester, const Size(400, 900));
      final real = TicketScreenshots.pick;
      final limits = <int>[];
      TicketScreenshots.pick = (limit) async {
        limits.add(limit);
        return [XFile.fromData(Uint8List.fromList(_png), name: 'bag.png', path: 'bag.png', mimeType: 'image/png')];
      };
      addTearDown(() => TicketScreenshots.pick = real);
      final s = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const LostItemReportScreen(rideId: 'r1')));
        await tester.enterText(find.byKey(const ValueKey('lost-item-text')), 'Grey umbrella');
        await tester.tap(find.byKey(const ValueKey('lost-item-photo')));
        await _pump(tester);
        expect(limits, [1]);
        expect(find.text('Photo added'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lost-item-submit')));
        await _pump(tester);
      }, () => s.client);
      final up = s.calls.where((r) => r.url.path == '/api/upload').toList();
      expect(up, hasLength(1));
      final body = latin1.decode(up.single.bodyBytes);
      expect(body, contains('name="private"\r\n\r\n1'));
      expect(body, contains('name="purpose"\r\n\r\nsupport'));
      expect(jsonDecode(s.sent('POST', '/lost-item').single.body), {'description': 'Grey umbrella', 'photo': '/api/files/up-photo.png'});
      await _teardown(tester);
    });

    testWidgets('refused (past the window): the reason stays on the form with Retry', (tester) async {
      final s = _Server()
        ..onReport = (_) => _json({'error': 'Lost items can be reported up to 7 days after the ride. Please contact support.', 'code': 'LOST_WINDOW_PASSED'}, 409);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const LostItemReportScreen(rideId: 'r1')));
        await tester.enterText(find.byKey(const ValueKey('lost-item-text')), 'Wallet');
        await tester.tap(find.byKey(const ValueKey('lost-item-submit')));
        await _pump(tester);
      }, () => s.client);
      expect(find.text('Lost items can be reported up to 7 days after the ride. Please contact support.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Report a lost item'), findsOneWidget, reason: 'the form stays');
      await _teardown(tester);
    });

    testWidgets('already reported: the open report comes back, said so', (tester) async {
      final s = _Server()
        ..onReport = (_) => _json({'success': true, 'created': false, 'lostItem': {'ticketId': 't1', 'status': 'reported', 'open': true, 'description': 'Phone'}});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Scaffold(body: ListView(children: [LostItemCard(ride: _row())]))));
        await _pump(tester);
        await tester.tap(find.byKey(const ValueKey('lost-item-report')));
        await _pump(tester);
        await tester.enterText(find.byKey(const ValueKey('lost-item-text')), 'Phone');
        await tester.tap(find.byKey(const ValueKey('lost-item-submit')));
        await _pump(tester, 12);
      }, () => s.client);
      expect(find.text('You already reported an item for this ride. Your captain has been asked.'), findsOneWidget);
      await _teardown(tester);
    });
  });

  group('the captain\'s answer', () {
    testWidgets('found: green line, the captain\'s note, View ticket opens the ticket', (tester) async {
      final s = _Server()
        ..lostGet = {
          'canReport': false,
          'lostItem': {'ticketId': 't1', 'status': 'found', 'open': true, 'description': 'Black backpack', 'note': 'Kept it at home'},
        }
        ..ticket = {
          'id': 't1', 'subject': 'Lost item · Black backpack', 'status': 'open', 'category': 'lost_item',
          'messages': [
            {'sender': 'user', 'message': 'Black backpack', 'sentAt': '2026-12-17T10:00:00Z'},
            {'sender': 'driver', 'message': 'I found it in my vehicle.\nNote: Kept it at home', 'sentAt': '2026-12-17T10:30:00Z'},
          ],
        };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Scaffold(body: ListView(children: [LostItemCard(ride: _row())]))));
        await _pump(tester);
        expect(find.byKey(const ValueKey('lost-item-status-found')), findsOneWidget);
        expect(find.text('Your captain found it. Our support team will help you get it back.'), findsOneWidget);
        expect(find.text("Captain's note: Kept it at home"), findsOneWidget);
        expect(find.byKey(const ValueKey('lost-item-report')), findsNothing, reason: 'one open report per ride');
        await tester.tap(find.byKey(const ValueKey('lost-item-ticket')));
        await _pump(tester);
      }, () => s.client);
      expect(find.byType(TicketDetailScreen), findsOneWidget);
      expect(find.text('Your captain'), findsOneWidget, reason: 'the captain\'s message is labelled as theirs');
      expect(find.text('Gora Support'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('not found, report closed: says so, and a new report can be made', (tester) async {
      final s = _Server()
        ..lostGet = {
          'canReport': true,
          'lostItem': {'ticketId': 't1', 'status': 'not_found', 'open': false, 'description': 'Umbrella', 'note': ''},
        };
      await _card(tester, s, _row());
      expect(find.text('Your captain did not find it in the vehicle. Our support team will follow up.'), findsOneWidget);
      expect(find.text('Closed'), findsOneWidget);
      expect(find.text('Lost something else?'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('My Tickets: "Your captain replied" when the last answer is the captain\'s', (tester) async {
      final s = _Server();
      final client = MockClient((req) async {
        if (req.url.path == '/api/user/support/tickets') {
          return _json({'tickets': [
            {'id': 't1', 'subject': 'Lost item · Bag', 'status': 'open', 'updatedAt': '2026-12-17T10:00:00Z',
             'messages': [{'sender': 'user', 'message': 'Bag'}, {'sender': 'driver', 'message': 'It is not in my vehicle.'}]},
            {'id': 't2', 'subject': 'Charged twice', 'status': 'in_progress', 'updatedAt': '2026-12-16T10:00:00Z',
             'messages': [{'sender': 'user', 'message': 'x'}, {'sender': 'admin', 'message': 'Looking'}]},
          ]});
        }
        return s.client.send(req).then(http.Response.fromStream);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const MyTicketsScreen()));
        await _pump(tester);
      }, () => client);
      expect(find.text('Your captain replied — tap to read'), findsOneWidget);
      expect(find.text('Support replied — tap to read'), findsOneWidget);
      await _teardown(tester);
    });
  });

  testWidgets('Your trips → a completed ride → Trip details asks about lost items', (tester) async {
    _size(tester, const Size(412, 1400));
    final s = _Server();
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(const RideHistoryScreen()));
      await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('trip-h1')));
      await _pump(tester);
      expect(find.byType(TripDetailScreen), findsOneWidget);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('lost-item-card')), 200, scrollable: find.byType(Scrollable).last);
      await _pump(tester, 2);
    }, () => s.client);
    expect(s.sent('GET', '/rides/h1/lost-item'), hasLength(1));
    expect(find.text('Lost an item?'), findsOneWidget);
    await _teardown(tester);
  });

  group('Hindi, 320 px, dark', () {
    test('every new line has Hindi', () {
      const lines = [
        'Lost an item?', 'Lost something else?', "Tell us what you left behind and we'll ask your captain.", 'Lost item report',
        'Your captain found it. Our support team will help you get it back.',
        'Your captain did not find it in the vehicle. Our support team will follow up.',
        "We've asked your captain to check the vehicle. You'll get a notification when they answer.",
        "Captain's note: {note}", 'View ticket', 'Report a lost item', 'What did you leave in the vehicle?',
        'e.g. Black backpack on the back seat', 'Add a photo (optional)',
        'Your phone number is not shared. Your captain answers in the app, and our support team helps you get it back.',
        'Uploading…', 'Photo added', 'Could not upload the photo', 'Please say what you lost', 'Please wait for the photo to upload',
        'The photo did not upload. Retry it or remove it.',
        'You already reported an item for this ride. Your captain has been asked.',
        "Report sent. We've asked your captain to check.", 'Could not send the report. Please try again.',
        'Your captain replied — tap to read', 'Your captain', 'Send report', 'Report', 'Closed', 'Remove',
      ];
      for (final l in lines) {
        expect(hiStrings[l], isNotNull, reason: l);
      }
      for (final code in ['LOST_NOT_COMPLETED', 'LOST_NOT_AVAILABLE', 'LOST_NO_DRIVER', 'LOST_WINDOW_PASSED',
          'LOST_DESCRIPTION_REQUIRED', 'LOST_DESCRIPTION_TOO_LONG', 'LOST_BAD_PHOTO']) {
        expect(kServerErrorText[code], isNotNull, reason: code);
        expect(hiStrings[kServerErrorText[code]!], isNotNull, reason: code);
      }
      L10n.debugSet('hi');
      expect('Lost an item?'.tr, 'कोई सामान छूट गया?');
      expect(serverErrorText({'code': 'LOST_WINDOW_PASSED'}), 'छूटे सामान की रिपोर्ट राइड के 7 दिन बाद तक ही हो सकती है। कृपया सपोर्ट से संपर्क करें।');
    });

    for (final dark in [false, true]) {
      testWidgets('card + form at 320 px in Hindi${dark ? ', dark' : ''}: no overflow', (tester) async {
        _size(tester, const Size(320, 640));
        L10n.debugSet('hi');
        final s = _Server()
          ..lostGet = {
            'canReport': true,
            'lostItem': {'ticketId': 't1', 'status': 'not_found', 'open': false, 'description': 'काला बैग ' * 20, 'note': 'नोट ' * 30},
          };
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(Scaffold(body: ListView(children: [LostItemCard(ride: _row())])), dark: dark));
          await _pump(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('कुछ और छूट गया?'), findsOneWidget);
          await tester.ensureVisible(find.byKey(const ValueKey('lost-item-report')));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('lost-item-report')));
          await _pump(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('छूटे सामान की रिपोर्ट करें'), findsOneWidget);
          await tester.ensureVisible(find.byKey(const ValueKey('lost-item-submit')));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('lost-item-submit')));
          await _pump(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('कृपया बताइए कि क्या छूट गया'), findsOneWidget);
        }, () => s.client);
        await _teardown(tester);
      });
    }
  });

  group('tapped pushes', () {
    test('ride reminder → the ride; lost-item answer / support reply → the ticket; others → nothing', () {
      expect(pushTargetFor({'type': 'ride_reminder', 'rideId': 'r7'}), const PushTarget('ride', 'r7'));
      expect(pushTargetFor({'type': 'lost_item', 'rideId': 'r7', 'ticketId': 't3'}), const PushTarget('ticket', 't3'));
      expect(pushTargetFor({'type': 'ride_reminder'}), isNull);
      // Review 2026-12-22 round 3: a support reply opens its ticket too
      // (late_pay_fare_freeze_push_sos_test covers every rider push type).
      expect(pushTargetFor({'type': 'support_reply', 'ticketId': 't3'}), const PushTarget('ticket', 't3'));
      expect(pushTargetFor({'type': 'broadcast', 'id': 'n1'}), isNull, reason: 'just opens the app');
      expect(pushTargetFor({}), isNull);
    });

    testWidgets('a tap that started the app waits for home, then opens the ticket', (tester) async {
      final s = _Server()
        ..ticket = {'id': 't3', 'subject': 'Lost item · Bag', 'status': 'open', 'messages': [{'sender': 'driver', 'message': 'It is not in my vehicle.'}]};
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('home')), navKey: SessionGuard.navigatorKey));
        PushOpen.open({'type': 'lost_item', 'ticketId': 't3', 'rideId': 'r7'});
        await _pump(tester);
        expect(find.byType(TicketDetailScreen), findsNothing, reason: 'home is not up yet');
        expect(PushOpen.pending, const PushTarget('ticket', 't3'));
        PushOpen.homeReady();
        await _pump(tester);
        expect(find.byType(TicketDetailScreen), findsOneWidget);
        expect(PushOpen.pending, isNull);
        // Home up: a later tap opens at once.
        Navigator.of(tester.element(find.byType(TicketDetailScreen))).pop();
        await _pump(tester);
        PushOpen.open({'type': 'lost_item', 'ticketId': 't3'});
        await _pump(tester);
        expect(find.byType(TicketDetailScreen), findsOneWidget);
      }, () => s.client);
      await _teardown(tester);
    });
  });
}
