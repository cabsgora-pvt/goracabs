import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/inquiry_screen.dart';
import 'package:customer_app/screens/split_requests_screen.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/rental_stops_panel.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 3: a request with no answer (offline, a timeout) makes post()/get()
// throw. These screens used to leave their button spinning for good (or show
// nothing); now each one comes back with the reason and a Retry that works.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

/// Paths that get no answer at all right now.
final offline = <String>{};
final requests = <http.Request>[];
List<http.Request> hits(String suffix) =>
    requests.where((r) => r.url.path.endsWith(suffix) && r.method == 'POST').toList();
List<http.Request> gets(String suffix) =>
    requests.where((r) => r.url.path.endsWith(suffix) && r.method == 'GET').toList();

Map<String, dynamic> _ticket = {
  'id': 't1', '_id': 't1', 'subject': 'Driver was rude', 'status': 'open', 'category': 'driver',
  'messages': [{'sender': 'user', 'message': 'He shouted at me', 'createdAt': '2026-12-01T10:00:00Z'}],
  'createdAt': '2026-12-01T10:00:00Z',
};

final _api = MockClient((req) async {
  requests.add(req);
  final p = req.url.path;
  if (offline.any(p.endsWith)) throw http.ClientException('Connection failed', req.url);
  if (p.endsWith('/places/autocomplete')) {
    return _json({'predictions': [
      {'placeId': 'hawa', 'description': 'Hawa Mahal, Jaipur', 'mainText': 'Hawa Mahal', 'secondaryText': 'Jaipur'},
    ]});
  }
  if (p.endsWith('/places/details')) return _json({'lat': 26.9239, 'lng': 75.8267, 'address': 'Hawa Mahal, Jaipur'});
  if (p.endsWith('/rides/r1/rental')) return _json({'success': true});
  if (p.endsWith('/user/support/tickets') && req.method == 'POST') return _json({'success': true, 'ticket': _ticket}, 201);
  if (p.endsWith('/user/support/tickets')) return _json({'tickets': [_ticket]});
  if (p.endsWith('/user/support/tickets/t1') && req.method == 'POST') {
    return _json({'ticket': {..._ticket, 'messages': [...(_ticket['messages'] as List),
      {'sender': 'user', 'message': jsonDecode(req.body)['message'], 'createdAt': '2026-12-01T11:00:00Z'}]}});
  }
  if (p.endsWith('/user/support/tickets/t1')) return _json({'ticket': _ticket});
  if (p.endsWith('/rides/split-requests')) {
    return _json({'requests': [
      {'rideId': 'r5', 'share': 120, 'fromName': 'Asha', 'pickupAddress': 'MI Road', 'dropAddress': 'Airport'},
    ]});
  }
  if (p.endsWith('/rides/r5/split/pay')) return _json({'success': true});
  return _json({});
});

Future<void> act(Future<void> Function() body) => http.runWithClient(body, () => _api);

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester) {
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
}

/// Taps the Retry of the snack bar with [key].
Future<void> retry(WidgetTester tester, String key) async {
  await tester.tap(find.descendant(of: find.byKey(ValueKey(key)), matching: find.text('Retry')));
  await wait(tester, 600);
}

void main() {
  setUp(() {
    offline.clear();
    requests.clear();
    SharedPreferences.setMockInitialValues({'user_token': 't'});
  });

  testWidgets('rental: adding a stop with no answer says so, the button comes back, Retry adds it', (tester) async {
    _size(tester);
    var added = 0;
    offline.add('/rides/r1/rental');
    await act(() async {
      await tester.pumpWidget(_app(Scaffold(body: SingleChildScrollView(child: RentalStopsPanel(
          rideId: 'r1', ride: const {'status': 'ongoing', 'pickupLat': 26.9, 'pickupLng': 75.8},
          onAdded: () => added++)))));
      await tester.tap(find.text('Add destination'));
      await wait(tester, 500);
      await tester.enterText(find.byType(TextField), 'Hawa');
      await wait(tester, 600);
      await tester.tap(find.text('Hawa Mahal, Jaipur'));
      await wait(tester, 600);
    });
    expect(find.byKey(const ValueKey('stop-failed')), findsOneWidget);
    expect(find.text(ApiService.offlineMessage), findsOneWidget);
    final button = tester.widget<OutlinedButton>(find.byType(OutlinedButton));
    expect(button.onPressed, isNotNull, reason: 'not left spinning');
    expect(added, 1, reason: 'the ride is read again: the stop may have arrived');

    offline.clear();
    await act(() => retry(tester, 'stop-failed'));
    expect(find.byKey(const ValueKey('stop-added')), findsOneWidget);
    expect(hits('/rides/r1/rental'), hasLength(2));
    expect(jsonDecode(hits('/rides/r1/rental').last.body),
        {'action': 'addStop', 'address': 'Hawa Mahal, Jaipur', 'lat': 26.9239, 'lng': 75.8267});
    await _teardown(tester);
  });

  group('support', () {
    testWidgets('a new ticket with no answer: reason + Retry; Submit comes back', (tester) async {
      _size(tester);
      offline.add('/user/support/tickets');
      await act(() async {
        await tester.pumpWidget(_app(const CreateTicketScreen()));
        await wait(tester, 300);
        await tester.enterText(find.byKey(const ValueKey('ticket-subject')), 'Driver was rude');
        await tester.enterText(find.byKey(const ValueKey('ticket-message')), 'He shouted at me');
        await tester.tap(find.byKey(const ValueKey('ticket-submit')));
        await wait(tester, 600);
      });
      expect(find.byKey(const ValueKey('ticket-send-failed')), findsOneWidget);
      expect(find.text(ApiService.offlineMessage), findsOneWidget);

      offline.clear();
      await act(() => retry(tester, 'ticket-send-failed'));
      expect(hits('/user/support/tickets'), hasLength(2));
      expect(find.byType(CreateTicketScreen), findsNothing, reason: 'sent: the form closes');
      await _teardown(tester);
    });

    testWidgets('My Tickets with no answer: the reason and Retry, not a spinner for good', (tester) async {
      _size(tester);
      offline.add('/user/support/tickets');
      await act(() async {
        await tester.pumpWidget(_app(const MyTicketsScreen()));
        await wait(tester, 500);
      });
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(ApiService.offlineMessage), findsOneWidget);
      offline.clear();
      await act(() async {
        await tester.tap(find.text('Retry'));
        await wait(tester, 500);
      });
      expect(find.text('Driver was rude'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('a reply with no answer stays in the box; Retry sends it', (tester) async {
      _size(tester);
      await act(() async {
        await tester.pumpWidget(_app(const TicketDetailScreen(ticketId: 't1')));
        await wait(tester, 500);
      });
      offline.add('/user/support/tickets/t1');
      await act(() async {
        await tester.enterText(find.byKey(const ValueKey('ticket-reply')), 'Any update?');
        await tester.tap(find.byIcon(Icons.send).last);
        await wait(tester, 500);
      });
      expect(find.byKey(const ValueKey('reply-failed')), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('ticket-reply'))).controller!.text, 'Any update?');

      offline.clear();
      await act(() => retry(tester, 'reply-failed'));
      expect(hits('/user/support/tickets/t1'), hasLength(2));
      expect(find.text('Any update?'), findsOneWidget, reason: 'now in the conversation');
      await _teardown(tester);
    });
  });

  testWidgets('inquiry with no answer: reason + Retry, then sent', (tester) async {
    _size(tester);
    offline.add('/user/support/tickets');
    Finder field(String hint) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == hint);
    await act(() async {
      await tester.pumpWidget(_app(const InquiryScreen()));
      await wait(tester, 300);
      await tester.enterText(field('Enter your full name'), 'Asha');
      await tester.enterText(field('Enter your email'), 'asha@example.com');
      await tester.enterText(field('Enter your mobile number'), '9000000001');
      final dropdowns = find.byType(DropdownButtonFormField<String>);
      await tester.ensureVisible(dropdowns.at(0));
      await tester.tap(dropdowns.at(0));
      await wait(tester, 400);
      await tester.tap(find.text('Family tour package').last);
      await wait(tester, 400);
      await tester.ensureVisible(dropdowns.at(1));
      await tester.tap(dropdowns.at(1));
      await wait(tester, 400);
      await tester.tap(find.text('Personal').last);
      await wait(tester, 400);
      await tester.ensureVisible(field('What do you need?'));
      await tester.enterText(field('What do you need?'), 'A cab for a family trip');
      await tester.enterText(field('How long do you need it for?'), '2 days');
      await tester.tap(find.text('Request Inquiry'));
      await wait(tester, 600);
    });
    expect(find.byKey(const ValueKey('inquiry-failed')), findsOneWidget);
    expect(find.text('Request Inquiry'), findsOneWidget, reason: 'not left on "Sending…"');

    offline.clear();
    await act(() => retry(tester, 'inquiry-failed'));
    expect(hits('/user/support/tickets'), hasLength(2));
    expect(find.text('Inquiry Submitted'), findsOneWidget);
    await _teardown(tester);
  });

  group('split requests', () {
    testWidgets('no answer on load: the reason and Retry', (tester) async {
      _size(tester);
      offline.add('/rides/split-requests');
      await act(() async {
        await tester.pumpWidget(_app(const SplitRequestsScreen()));
        await wait(tester, 500);
      });
      expect(find.byKey(const ValueKey('split-load-error')), findsOneWidget);
      expect(find.text('No pending split requests'), findsNothing, reason: 'an outage is not "nothing to pay"');
      offline.clear();
      await act(() async {
        await tester.tap(find.text('Retry'));
        await wait(tester, 500);
      });
      expect(find.byKey(const ValueKey('split-load-error')), findsNothing);
      expect(find.textContaining('120'), findsWidgets);
      await _teardown(tester);
    });

    testWidgets('no answer on Pay: never paid twice — Retry reloads, it does not pay again', (tester) async {
      _size(tester);
      await act(() async {
        await tester.pumpWidget(_app(const SplitRequestsScreen()));
        await wait(tester, 500);
      });
      offline.add('/rides/r5/split/pay');
      final pay = find.widgetWithText(ElevatedButton, 'Pay from Wallet');
      expect(pay, findsOneWidget);
      await act(() async {
        await tester.tap(pay);
        await wait(tester, 500);
      });
      expect(find.byKey(const ValueKey('split-pay-offline')), findsOneWidget);
      expect(hits('/rides/r5/split/pay'), hasLength(1));
      final loadsBefore = gets('/rides/split-requests').length;
      offline.clear();
      await act(() => retry(tester, 'split-pay-offline'));
      expect(hits('/rides/r5/split/pay'), hasLength(1), reason: 'the pay may have gone through');
      expect(gets('/rides/split-requests').length, greaterThan(loadsBefore));
      await _teardown(tester);
    });
  });
}
