import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/features/ride/pages/ride_chat_page.dart';
import 'package:gora_driver/features/ride/widgets/chat_location.dart';
import 'package:gora_driver/features/ride/widgets/map_styles.dart';
import 'package:gora_driver/l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The rider's live location in the ride chat, driver side: a map card with
// the rider's pin, Live / Ended, when it last moved, and Navigate (Google Maps
// directions). Each 3 s poll brings the newest place.
// ─────────────────────────────────────────────────────────────────────────────

late List<Map<String, dynamic>> server;
late List<Uri> opened;
bool appOpens = true;

const _at = '2026-12-08T04:30:00.000Z';
const _later = '2026-12-08T04:31:20.000Z';

Map<String, dynamic> _loc({double lat = 26.2401, double lng = 73.0212, bool live = true, String locAt = _at, Object? accuracy = 9}) => {
      '_id': 'L1', 'sender': 'user', 'kind': 'location', 'lat': lat, 'lng': lng, 'accuracy': accuracy, 'live': live,
      'ended': !live, 'locAt': locAt, 'createdAt': _at, 'liveUntil': '2026-12-08T05:00:00.000Z',
      'text': '📍 Live location: https://maps.google.com/?q=$lat,$lng',
    };

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<http.Response> _handle(http.Request req) async {
  if (req.url.path == '/api/rides/r1/messages' && req.method == 'GET') return _json({'messages': server});
  return _json({}, 404);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: RideChatPage(rideId: 'r1', otherName: 'Manjeet', phone: '98250 12345')));
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _run(Future<void> Function() body) => http.runWithClient(body, () => MockClient(_handle));

GoogleMap _map(WidgetTester tester) => tester.widget<GoogleMap>(find.byType(GoogleMap));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    AppColors.dark = false;
    server = [{'_id': 't1', 'sender': 'driver', 'text': 'I have arrived', 'createdAt': _at}, _loc()];
    opened = [];
    appOpens = true;
    ChatDirections.open = (uri, {bool external = false}) async {
      opened.add(uri);
      return uri.scheme == 'google.navigation' ? appOpens : true;
    };
  });
  tearDown(() {
    ChatDirections.reset();
    AppColors.dark = false;
  });

  testWidgets("the rider's location: a map with their pin, LIVE, the time it last moved, Navigate", (tester) async {
    await _run(() async {
      await _open(tester);
      expect(find.byType(LocationBubble), findsOneWidget);
      final map = _map(tester);
      expect(map.liteModeEnabled, isTrue, reason: 'a picture, light in a list');
      expect(map.initialCameraPosition.target, const LatLng(26.2401, 73.0212));
      expect(map.markers.single.position, const LatLng(26.2401, 73.0212));
      expect(map.style, isNull, reason: 'the day map');
      expect(find.text("Manjeet's live location"), findsOneWidget);
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.text('Live · updated ${chatTime(_at)}'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-navigate')), findsOneWidget);
      expect(find.textContaining('maps.google.com'), findsNothing, reason: 'the card, not the old-app link text');
      expect(find.textContaining('Accurate to'), findsNothing, reason: 'a good fix says nothing');
      await _close(tester);
    });
  });

  testWidgets('Navigate: Google Maps directions to the spot; no Maps app → the browser', (tester) async {
    await _run(() async {
      await _open(tester);
      await tester.tap(find.byKey(const ValueKey('chat-navigate')));
      await _settle(tester);
      expect(opened, [Uri.parse('google.navigation:q=26.2401,73.0212&mode=d')]);
      appOpens = false;
      opened.clear();
      await tester.tap(find.byKey(const ValueKey('chat-map-tap')));
      await _settle(tester);
      expect(opened, [
        Uri.parse('google.navigation:q=26.2401,73.0212&mode=d'),
        Uri.parse('https://www.google.com/maps/dir/?api=1&destination=26.2401,73.0212&travelmode=driving'),
      ], reason: 'a tap on the map too');
      await _close(tester);
    });
  });

  testWidgets('the rider moves: the next poll moves the pin and the time', (tester) async {
    await _run(() async {
      await _open(tester);
      server = [server[0], _loc(lat: 26.2420, lng: 73.0250, locAt: _later)];
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      expect(_map(tester).markers.single.position, const LatLng(26.2420, 73.0250));
      expect(_map(tester).initialCameraPosition.target, const LatLng(26.2420, 73.0250), reason: 'a new picture');
      expect(find.text('Live · updated ${chatTime(_later)}'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-navigate')));
      await _settle(tester);
      expect(opened.single, Uri.parse('google.navigation:q=26.242,73.025&mode=d'), reason: 'to the new spot');
      await _close(tester);
    });
  });

  testWidgets('ended: no LIVE, "Ended · last updated", Navigate still goes to the last spot', (tester) async {
    server = [_loc(live: false)];
    await _run(() async {
      await _open(tester);
      expect(find.text('LIVE'), findsNothing);
      expect(find.text('Ended · last updated ${chatTime(_at)}'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-navigate')));
      await _settle(tester);
      expect(opened, hasLength(1));
      await _close(tester);
    });
  });

  testWidgets('a rough fix says how rough', (tester) async {
    server = [_loc(accuracy: 180.4)];
    await _run(() async {
      await _open(tester);
      expect(find.text('Accurate to about 180 m'), findsOneWidget);
      await _close(tester);
    });
  });

  testWidgets('a location message without a place stays text; text and voice untouched', (tester) async {
    server = [
      {'sender': 'user', 'kind': 'location', 'text': '📍 Live location', 'createdAt': _at},
      {'sender': 'user', 'text': 'Near the temple gate', 'createdAt': _at},
    ];
    await _run(() async {
      await _open(tester);
      expect(find.byType(LocationBubble), findsNothing);
      expect(find.text('📍 Live location'), findsOneWidget);
      expect(find.text('Near the temple gate'), findsOneWidget);
      await _close(tester);
    });
  });

  testWidgets('Hindi, dark, 320 px: the card in Hindi on the night map, nothing overflows', (tester) async {
    AppColors.dark = true;
    L10n.debugSet('hi');
    addTearDown(() => L10n.debugSet('en'));
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server = [_loc(accuracy: 120)];
    await _run(() async {
      await _open(tester);
      expect(_map(tester).style, kMapStyleNight);
      expect(find.text('Manjeet की लाइव लोकेशन'), findsOneWidget);
      expect(find.text('लाइव · ${chatTime(_at)} पर अपडेट'), findsOneWidget);
      expect(find.text('रास्ता देखें'), findsOneWidget);
      expect(find.text('लगभग 120 मीटर तक सटीक'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _close(tester);
    });
  });

  testWidgets('every message shows the time it was sent; the location card shows its own', (tester) async {
    const t1 = '2026-12-08T04:20:00.000Z';
    server = [
      {'sender': 'user', 'text': 'Near the gate', 'createdAt': t1},
      {'sender': 'driver', 'text': 'I have arrived', 'createdAt': _at},
      {'sender': 'driver', 'kind': 'voice', 'text': '🎤 Voice message', 'audio': '/api/files/1-abcdef123456.m4a', 'durationMs': 4000, 'createdAt': _later},
      _loc(),
      {'sender': 'user', 'text': 'no time yet', 'createdAt': ''},
    ];
    // Tall enough for every bubble to be built.
    tester.view.physicalSize = const Size(400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _run(() async {
      await _open(tester);
      final times = tester.widgetList<Text>(find.byKey(const ValueKey('msg-time'))).map((t) => t.data).toList();
      expect(times.toSet(), {chatTime(t1), chatTime(_at), chatTime(_later)});
      expect(times, hasLength(3));
      expect(find.descendant(of: find.byType(LocationBubble), matching: find.byKey(const ValueKey('msg-time'))), findsNothing);
      await _close(tester);
    });
  });

  test('chatTime: 12-hour clock on this phone', () {
    expect(chatTime(DateTime(2026, 12, 8, 0, 5)), '12:05 AM');
    expect(chatTime(DateTime(2026, 12, 8, 9, 7)), '9:07 AM');
    expect(chatTime(DateTime(2026, 12, 8, 12, 0)), '12:00 PM');
    expect(chatTime(DateTime(2026, 12, 8, 23, 59)), '11:59 PM');
    expect(chatTime(null), '');
    expect(chatTime('junk'), '');
  });

  test('isLocationMessage: a location with a place', () {
    expect(isLocationMessage(_loc()), isTrue);
    expect(isLocationMessage({'kind': 'location', 'lat': '26.1', 'lng': '73.1'}), isTrue);
    expect(isLocationMessage({'kind': 'location'}), isFalse);
    expect(isLocationMessage({'kind': 'voice', 'lat': 1, 'lng': 1}), isFalse);
    expect(isLocationMessage({'text': 'hi'}), isFalse);
  });
}
