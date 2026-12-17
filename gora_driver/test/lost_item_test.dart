import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/history/lost_item.dart';
import 'package:gora_driver/features/history/pages/trip_detail_page.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/notifications/pages/notification_page.dart';
import 'package:gora_driver/features/ride/pages/invoice_page.dart';
import 'package:gora_driver/features/ride/pages/on_ride_page.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/push_open.dart';
import 'package:gora_driver/services/push_service.dart';
import 'package:gora_driver/services/session.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Lost item (driver side) and the ride reminder's tap:
//   · a rider's report shows on the ride's details (completed taxi / rental /
//     outstation rides), with "I found it" / "Not in my vehicle" + a note
//   · the answer is sent once, the card shows it, it can be changed while open
//   · a closed report cannot be answered; refusals in the driver's words
//   · the notification opens the report; a tapped push opens it (after home)
//   · a ride reminder's tap opens the accepted ride, never over another screen
//   · Hindi for every new line, no "trip"; 320 px, dark
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    }));

List<http.Request> _sent(String method, String path) =>
    _calls.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

bool _is(http.Request r, String method, String path) => r.method == method && r.url.path.endsWith(path);

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _phone(WidgetTester tester, [Size size = const Size(420, 1400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget home, {Map<String, WidgetBuilder> routes = const {}, bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>(create: (_) => DriverProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          navigatorKey: Session.navigatorKey,
          theme: dark ? AppTheme.dark : AppTheme.light,
          routes: {...AppRoutes.routes, ...routes},
          home: home,
        ),
      ),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// The server's report, as GET /rides/:id/lost-item gives it to the driver.
Map<String, dynamic> _report({String status = 'reported', bool open = true, String note = '', String description = 'Black backpack'}) => {
      'ticketId': 't1', 'rideId': 'ride-9', 'status': status, 'ticketStatus': open ? 'open' : 'closed', 'open': open,
      'description': description, 'riderName': 'Priya', 'reportedAt': '2026-12-16T10:00:00.000Z',
      'answer': status == 'reported' ? null : status, 'note': note,
      'answeredAt': status == 'reported' ? null : '2026-12-16T11:00:00.000Z',
    };

Map<String, dynamic> _ride({String service = 'taxi', String status = 'completed', Duration ago = const Duration(hours: 3)}) => {
      '_id': 'ride-9', 'status': status, 'service': service, 'paymentMode': 'online',
      'completedAt': DateTime.now().subtract(ago).toUtc().toIso8601String(),
      'createdAt': DateTime.now().subtract(ago + const Duration(minutes: 30)).toUtc().toIso8601String(),
      'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar', 'totalFare': 120, 'fare': 120,
    };

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    PushOpen.reset();
    RideShell.debugSetOpen(0);
  });

  group('rules', () {
    test('which rides look for a report', () {
      final now = DateTime(2026, 12, 17, 12);
      bool look(String service, Duration ago, {bool completed = true}) =>
          lostItemLookup(completed: completed, service: service, completedAt: now.subtract(ago), now: now);
      expect(look('taxi', const Duration(days: 1)), isTrue);
      expect(look('rental', const Duration(days: 20)), isTrue, reason: 'answered after the rider\'s 7 days');
      expect(look('outstation', const Duration(days: 31)), isFalse);
      expect(look('delivery', const Duration(hours: 1)), isFalse, reason: 'the sender was not in the vehicle');
      expect(look('hire_driver', const Duration(hours: 1)), isFalse);
      expect(look('taxi', const Duration(hours: 1), completed: false), isFalse);
      expect(lostItemLookup(completed: true, service: 'taxi'), isTrue, reason: 'unknown end: the server decides');
    });

    test('refusals in the driver\'s words', () {
      expect(lostItemError({'error': 'x', 'code': 'LOST_REPORT_CLOSED'}), 'This report is closed. Contact support if you need help.');
      expect(lostItemError({'error': 'x', 'code': 'RATE_LIMITED'}), 'Too many answers. Please wait a few minutes.');
      expect(lostItemError({'error': 'Server error'}), 'Something went wrong. Please try again.');
      expect(lostItemError({'_status': 500}), 'Could not send your answer. Please try again.');
    });

    test('what a tapped push opens', () {
      expect(pushTargetFor({'type': 'lost_item', 'rideId': 'r1', 'ticketId': 't1'}), const PushTarget('lost_item', 'r1'));
      expect(pushTargetFor({'type': 'ride_reminder', 'rideId': 'r2'}), const PushTarget('ride', 'r2'));
      expect(pushTargetFor({'type': 'lost_item'}), isNull, reason: 'no ride: just the app');
      expect(pushTargetFor({'type': 'help_request'}), const PushTarget('route', '/help-center'));
      expect(pushTargetFor({'type': 'chat'}), isNull);
      expect(routeForPush({'type': 'lost_item', 'rideId': 'r1'}), isNull, reason: 'not a named screen');
    });
  });

  group('ride details card', () {
    testWidgets('a report: the rider\'s words, then "I found it" with a note → POST → the card says so', (tester) async {
      _phone(tester);
      var report = _report();
      _api = (r) {
        if (_is(r, 'GET', '/rides/ride-9/lost-item')) return _json({'lostItem': report});
        if (_is(r, 'POST', '/rides/ride-9/lost-item/answer')) {
          final b = jsonDecode(r.body) as Map<String, dynamic>;
          report = _report(status: b['answer'] as String, note: (b['note'] ?? '') as String);
          return _json({'success': true, 'changed': true, 'lostItem': report});
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride()))));
        await _pumpFor(tester, 300);
        await tester.ensureVisible(find.byKey(const ValueKey('lost_item_found')));
        await tester.pump();
        expect(find.text('Lost item report'), findsOneWidget);
        expect(find.text('Priya may have left this in your vehicle:'), findsOneWidget);
        expect(find.text('"Black backpack"'), findsOneWidget);
        expect(find.text('Waiting for your answer'), findsOneWidget);
        expect(find.textContaining('Phone numbers are not shared'), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('lost_item_card')), matching: find.textContaining(RegExp(r'\d{10}'))),
            findsNothing, reason: 'no phone number anywhere on the card');
        await tester.enterText(find.byKey(const ValueKey('lost_item_note')), '  Under the back seat ');
        await tester.tap(find.byKey(const ValueKey('lost_item_found')));
        await _pumpFor(tester, 400);
      });
      final posts = _sent('POST', '/rides/ride-9/lost-item/answer');
      expect(posts, hasLength(1));
      expect(jsonDecode(posts.single.body), {'answer': 'found', 'note': 'Under the back seat'});
      expect(posts.single.headers['Authorization'] ?? posts.single.headers['authorization'], 'Bearer t');
      expect(find.text('Thanks! We have told the rider you found it.'), findsOneWidget);
      expect(find.text('You said you found it.'), findsOneWidget);
      expect(find.text('Your note: Under the back seat'), findsOneWidget);
      expect(find.byKey(const ValueKey('lost_item_found')), findsNothing, reason: 'answered');
      expect(find.byKey(const ValueKey('lost_item_status_found')), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('"Not in my vehicle" without a note; then changed to found while open', (tester) async {
      _phone(tester);
      var report = _report();
      _api = (r) {
        if (_is(r, 'GET', '/lost-item')) return _json({'lostItem': report});
        if (_is(r, 'POST', '/lost-item/answer')) {
          final b = jsonDecode(r.body) as Map<String, dynamic>;
          report = _report(status: b['answer'] as String, note: (b['note'] ?? '') as String);
          return _json({'success': true, 'changed': true, 'lostItem': report});
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const LostItemPage(rideId: 'ride-9')));
        await _pumpFor(tester, 300);
        await tester.tap(find.byKey(const ValueKey('lost_item_not_found')));
        await _pumpFor(tester, 400);
        expect(find.text('You said it was not in your vehicle.'), findsOneWidget);
        expect(find.text('Thanks. We have told the rider.'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('lost_item_change')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('lost_item_found')));
        await _pumpFor(tester, 400);
      });
      final posts = _sent('POST', '/lost-item/answer');
      expect(posts.map((p) => jsonDecode(p.body)).toList(), [
        {'answer': 'not_found'},
        {'answer': 'found'},
      ]);
      expect(find.text('You said you found it.'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('closed by support meanwhile: the refusal, then the closed report', (tester) async {
      _phone(tester);
      var closed = false;
      _api = (r) {
        if (_is(r, 'GET', '/lost-item')) return _json({'lostItem': _report(open: !closed)});
        if (_is(r, 'POST', '/lost-item/answer')) {
          closed = true;
          return _json({'error': 'This report is closed. Contact support if you need help.', 'code': 'LOST_REPORT_CLOSED'}, 409);
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const LostItemPage(rideId: 'ride-9')));
        await _pumpFor(tester, 300);
        await tester.tap(find.byKey(const ValueKey('lost_item_found')));
        await _pumpFor(tester, 600);
      });
      expect(find.descendant(of: find.byType(SnackBar), matching: find.text('This report is closed. Contact support if you need help.')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('lost_item_closed')), findsOneWidget);
      expect(find.byKey(const ValueKey('lost_item_found')), findsNothing);
      expect(find.text('Closed'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('no report: nothing on the ride; parcels and hires do not ask', (tester) async {
      _phone(tester);
      _api = (r) => _is(r, 'GET', '/lost-item') ? _json({'lostItem': null}) : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride()))));
        await _pumpFor(tester, 300);
      });
      expect(_sent('GET', '/rides/ride-9/lost-item'), hasLength(1));
      expect(find.byKey(const ValueKey('lost_item_card')), findsNothing);
      for (final raw in [_ride(service: 'delivery'), _ride(service: 'hire_driver'), _ride(status: 'cancelled'), _ride(ago: const Duration(days: 40))]) {
        _calls.clear();
        await _withApi(() async {
          await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(raw))));
          await _pumpFor(tester, 300);
        });
        expect(_sent('GET', '/lost-item'), isEmpty, reason: '$raw');
      }
      await _teardown(tester);
    });

    testWidgets('its own page: says when there is no report; offline → Retry', (tester) async {
      _phone(tester);
      var up = false;
      _api = (r) => _is(r, 'GET', '/lost-item') ? (up ? _json({'lostItem': null}) : _json({'error': 'down'}, 503)) : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const LostItemPage(rideId: 'ride-9')));
        await _pumpFor(tester, 300);
        expect(find.text('Could not load the report. Check your internet and try again.'), findsOneWidget);
        up = true;
        await tester.tap(find.byKey(const ValueKey('lost_item_retry')));
        await _pumpFor(tester, 300);
      });
      expect(find.text('There is no lost item report for this ride.'), findsOneWidget);
      await _teardown(tester);
    });
  });

  group('opening it', () {
    testWidgets('the notification opens the report', (tester) async {
      _phone(tester);
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/notifications')) {
          return _json({'notifications': [
            {'id': 'n1', 'title': 'A rider may have left something in your vehicle', 'body': 'From your ride on 16 Dec',
             'type': 'personal', 'source': 'lost_item', 'rideId': 'ride-9', 'sentAt': DateTime.now().toIso8601String()},
            {'id': 'n2', 'title': 'Welcome', 'body': 'Hello', 'type': 'broadcast'},
          ]});
        }
        if (_is(r, 'GET', '/rides/ride-9/lost-item')) return _json({'lostItem': _report()});
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const NotificationPage()));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('notif_lost_item_n2')), findsNothing, reason: 'only the report is a link');
        await tester.tap(find.byKey(const ValueKey('notif_lost_item_n1')));
        await _pumpFor(tester, 600);
      });
      expect(find.byType(LostItemPage), findsOneWidget);
      expect(find.text('"Black backpack"'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('a tapped report push waits for home, then opens once', (tester) async {
      _phone(tester);
      _api = (r) => _is(r, 'GET', '/lost-item') ? _json({'lostItem': _report()}) : null;
      final home = Object();
      await _withApi(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('home'))));
        PushOpen.open({'type': 'lost_item', 'rideId': 'ride-9', 'ticketId': 't1'});
        await _pumpFor(tester, 300);
        expect(find.byType(LostItemPage), findsNothing, reason: 'the app is still starting');
        expect(PushOpen.pending, const PushTarget('lost_item', 'ride-9'));
        PushOpen.homeReady(home);
        await _pumpFor(tester, 600);
        expect(find.byType(LostItemPage), findsOneWidget);
        // The same push again: not a second copy.
        PushOpen.open({'type': 'lost_item', 'rideId': 'ride-9'});
        await _pumpFor(tester, 600);
      });
      expect(find.byType(LostItemPage), findsOneWidget);
      PushOpen.homeGone(home);
      await _teardown(tester);
    });

    testWidgets('a ride reminder opens the accepted ride; not another ride, not over the invoice', (tester) async {
      _phone(tester);
      var active = {'id': 'ride-5', 'status': 'accepted', 'service': 'taxi', 'pickupAddress': 'Law Garden', 'dropAddress': 'Airport'};
      _api = (r) => _is(r, 'GET', '/rides/driver/active') ? _json({'ride': active}) : null;
      final routes = <String, WidgetBuilder>{
        OnRidePage.route: (c) => Scaffold(body: Text('ride ${(ModalRoute.of(c)!.settings.arguments as RideRequestModel).id}')),
        InvoicePage.route: (_) => const Scaffold(body: Text('invoice')),
      };
      final home = Object();
      await _withApi(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('home')), routes: routes));
        PushOpen.homeReady(home);
        // Another ride's reminder: nothing (home's banner shows the active one).
        PushOpen.open({'type': 'ride_reminder', 'rideId': 'ride-4'});
        await _pumpFor(tester, 300);
        expect(find.text('ride ride-4'), findsNothing);
        expect(find.text('ride ride-5'), findsNothing);
        // A ride screen already up: not even asked.
        _calls.clear();
        RideShell.debugSetOpen(1);
        PushOpen.open({'type': 'ride_reminder', 'rideId': 'ride-5'});
        await _pumpFor(tester, 300);
        expect(_calls, isEmpty);
        RideShell.debugSetOpen(0);
        // Over the end of another ride: left alone.
        Session.navigatorKey.currentState!.pushNamed(InvoicePage.route);
        await _pumpFor(tester, 400);
        PushOpen.open({'type': 'ride_reminder', 'rideId': 'ride-5'});
        await _pumpFor(tester, 300);
        expect(find.text('ride ride-5'), findsNothing);
        Session.navigatorKey.currentState!.pop();
        await _pumpFor(tester, 400);
        // From home: the ride opens.
        PushOpen.open({'type': 'ride_reminder', 'rideId': 'ride-5'});
        await _pumpFor(tester, 600);
        expect(find.text('ride ride-5'), findsOneWidget);
        // Started meanwhile (not accepted): not opened again from a reminder.
        Session.navigatorKey.currentState!.pop();
        await _pumpFor(tester, 400);
        active = {...active, 'status': 'ongoing'};
        PushOpen.open({'type': 'ride_reminder', 'rideId': 'ride-5'});
        await _pumpFor(tester, 600);
      });
      expect(find.text('ride ride-5'), findsNothing);
      PushOpen.homeGone(home);
      await _teardown(tester);
    });

    testWidgets('a ride reminder at a cold start waits for nothing: home opens the ride itself', (tester) async {
      PushOpen.open({'type': 'ride_reminder', 'rideId': 'ride-5'});
      expect(PushOpen.pending, isNull);
      expect(_calls, isEmpty);
    });
  });

  group('Hindi, 320 px, dark', () {
    const lines = [
      'Lost item', 'Lost item report', '{name} may have left this in your vehicle:', 'Reported {when}', 'Waiting for your answer',
      'You found it', 'Not in your vehicle', 'Please check your vehicle and answer.', 'Note for the rider (optional)',
      'e.g. Found it under the back seat', lostItemFoundLabel, lostItemNotFoundLabel, 'You said you found it.',
      'You said it was not in your vehicle.', 'Your note: {note}', 'Change answer', 'This report is closed.', lostItemPrivacyText,
      'Thanks! We have told the rider you found it.', 'Thanks. We have told the rider.', 'There is no lost item report for this ride.',
      'Could not send your answer. Please try again.', 'Could not load the report. Check your internet and try again.',
    ];

    test('every new line has Hindi, and none says "trip"', () {
      for (final l in [...lines, ...lostItemErrorText.values]) {
        expect(hiStrings[l], isNotNull, reason: l);
        expect(hiStrings[l]!.contains('ट्रिप') || hiStrings[l]!.contains('यात्रा'), isFalse, reason: l);
        expect(RegExp(r'\btrips?\b', caseSensitive: false).hasMatch(l), isFalse, reason: l);
      }
    });

    for (final dark in [false, true]) {
      testWidgets('the report and its answer fit 320 px in Hindi (${dark ? 'dark' : 'light'})', (tester) async {
        _phone(tester, const Size(320, 1400));
        L10n.debugSet('hi');
        AppColors.dark = dark;
        addTearDown(() {
          L10n.debugSet('en');
          AppColors.dark = false;
        });
        var report = _report(description: 'काला बैग जिसमें लैपटॉप और चार्जर था ' * 6);
        _api = (r) {
          if (_is(r, 'GET', '/lost-item')) return _json({'lostItem': report});
          if (_is(r, 'POST', '/lost-item/answer')) {
            report = _report(status: 'not_found', note: 'पूरी गाड़ी देख ली, कुछ नहीं मिला ' * 4, description: report['description'] as String);
            return _json({'success': true, 'changed': true, 'lostItem': report});
          }
          return null;
        };
        await _withApi(() async {
          await tester.pumpWidget(_app(const LostItemPage(rideId: 'ride-9'), dark: dark));
          await _pumpFor(tester, 300);
          expect(tester.takeException(), isNull);
          expect(find.text('छूटा हुआ सामान'), findsOneWidget);
          expect(find.text('मुझे मिल गया'), findsOneWidget);
          expect(find.text('मेरी गाड़ी में नहीं है'), findsOneWidget);
          expect(find.text('Priya का यह सामान शायद आपकी गाड़ी में छूट गया है:'), findsOneWidget);
          await tester.ensureVisible(find.byKey(const ValueKey('lost_item_not_found')));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('lost_item_not_found')));
          await _pumpFor(tester, 400);
        });
        expect(tester.takeException(), isNull);
        expect(find.text('आपने बताया कि सामान आपकी गाड़ी में नहीं है।'), findsOneWidget);
        expect(find.text('धन्यवाद। हमने राइडर को बता दिया है।'), findsOneWidget);
        await _teardown(tester);
      });
    }
  });
}
