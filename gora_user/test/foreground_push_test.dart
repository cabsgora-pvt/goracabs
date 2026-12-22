import 'dart:convert';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/services/foreground_push.dart';
import 'package:customer_app/services/push_open.dart';
import 'package:customer_app/services/push_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 24 (review 2026-12-22): with the rider app open, an incoming push
// (driver arrived, a support reply, a ride reminder) was not shown at all —
// Android only shows notification messages itself in the background. It is
// now a banner at the top of the open screen, and a tap on it opens what a tap
// on the system notification opens (PushService.openFromTap).
// ─────────────────────────────────────────────────────────────────────────────

final _api = MockClient((req) async {
  if (req.url.path.endsWith('/rides/r1')) {
    return http.Response(jsonEncode({'_id': 'r1', 'status': 'accepted', 'service': 'taxi', 'fare': 120, 'otp': '1234'}), 200);
  }
  return http.Response('{}', 200);
});

Widget _app() => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        navigatorKey: SessionGuard.navigatorKey,
        home: const Scaffold(body: Center(child: Text('Home'))),
      ),
    );

RemoteMessage _push(String title, String body, Map<String, String> data) =>
    RemoteMessage(notification: RemoteNotification(title: title, body: body), data: data);

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> teardown(WidgetTester tester) async {
  ForegroundPush.dismiss();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 12));
  while (tester.takeException() != null) {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    PushOpen.reset();
    ForegroundPush.reset();
    RideChatScreen.open.clear();
  });

  testWidgets('a push with the app open is shown as a banner; it leaves by itself', (tester) async {
    await tester.pumpWidget(_app());
    PushService.showForeground(_push('Your driver has arrived', 'Share OTP 1234 with your driver', {'type': 'driver_arrived', 'rideId': 'r1'}));
    await tester.pump();
    expect(find.text('Your driver has arrived'), findsOneWidget);
    expect(find.text('Share OTP 1234 with your driver'), findsOneWidget);
    await wait(tester, 6500);
    expect(find.text('Your driver has arrived'), findsNothing);
    expect(ForegroundPush.showing, isFalse);
    await teardown(tester);
  });

  testWidgets('tapping the banner opens what a background tap opens (a ride reminder → that ride)', (tester) async {
    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      PushOpen.homeReady(); // home is up, as when the app is open
      PushService.showForeground(_push('Your ride is at 7:30 PM', 'Your captain will reach on time', {'type': 'ride_reminder', 'rideId': 'r1'}));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('foreground-push-tap')));
      await wait(tester, 800);
      expect(ForegroundPush.showing, isFalse);
      expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'r1');
      await teardown(tester);
    }, () => _api);
  });

  testWidgets('the same data tapped in the background opens the same screen', (tester) async {
    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      PushOpen.homeReady();
      await PushService.openFromTap({'type': 'ride_reminder', 'rideId': 'r1'});
      await wait(tester, 800);
      expect(tester.widget<ActiveRideScreen>(find.byType(ActiveRideScreen)).rideId, 'r1');
      await teardown(tester);
    }, () => _api);
  });

  testWidgets('a newer push replaces the banner; ✕ dismisses it and opens nothing', (tester) async {
    await tester.pumpWidget(_app());
    PushOpen.homeReady();
    PushService.showForeground(_push('First', 'one', const {}));
    await tester.pump();
    PushService.showForeground(_push('Support replied', 'We have refunded your fare', {'type': 'support_reply'}));
    await tester.pump();
    expect(find.text('First'), findsNothing);
    expect(find.text('Support replied'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('foreground-push-close')));
    await tester.pump();
    expect(find.text('Support replied'), findsNothing);
    expect(find.byType(ActiveRideScreen), findsNothing);
    await teardown(tester);
  });

  testWidgets('a data-only push shows nothing; a chat message for the open chat needs no banner', (tester) async {
    await tester.pumpWidget(_app());
    PushService.showForeground(const RemoteMessage(data: {'type': 'ride_update', 'rideId': 'r1'}));
    await tester.pump();
    expect(ForegroundPush.showing, isFalse);

    RideChatScreen.open.add('r1');
    PushService.showForeground(_push('Ramesh', 'I am at the gate', {'type': 'ride_message', 'rideId': 'r1'}));
    await tester.pump();
    expect(ForegroundPush.showing, isFalse, reason: 'the message is already on screen');
    PushService.showForeground(_push('Ramesh', 'I am at the gate', {'type': 'ride_message', 'rideId': 'r2'}));
    await tester.pump();
    expect(find.text('I am at the gate'), findsOneWidget, reason: 'another ride\'s chat is not open');
    await teardown(tester);
  });

  test('PushService.init sends pushes that arrive with the app open to the banner', () {
    // Firebase cannot start in a widget test, so the wiring is read from the
    // source: onMessage (app open) → showForeground; both taps → openFromTap.
    final src = File('lib/services/push_service.dart').readAsStringSync();
    final init = src.substring(src.indexOf('static Future<void> init('), src.indexOf('static Future<void> openFromTap('));
    expect(init, contains('FirebaseMessaging.onMessage.listen(showForeground)'));
    expect(init, contains('FirebaseMessaging.onMessageOpenedApp.listen((m) => openFromTap(m.data))'));
    expect(init, contains('await openFromTap(m.data)'), reason: 'the tap that started the app');
  });
}
