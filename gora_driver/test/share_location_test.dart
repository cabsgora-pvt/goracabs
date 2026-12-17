// Batch D7: the captain shares their live / current location.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gora_driver/features/ride/logic/share_location.dart';
import 'package:gora_driver/l10n/l10n.dart';

void main() {
  tearDown(() {
    debugLocate = null;
    debugTrackUrl = null;
    debugShare = null;
    L10n.debugSet('en');
  });

  test('the map link and the tracking page', () {
    expect(currentLocationLink(23.0225, 72.5714), 'https://maps.google.com/?q=23.022500,72.571400');
    expect(trackPageUrl('ab c'), 'https://goracabs.com/track/ab%20c');
  });

  test('the message: live link first, then the spot; empty when nothing is known', () {
    final both = shareLocationText(trackUrl: 'https://goracabs.com/track/t1', lat: 1, lng: 2);
    expect(both.split('\n'), [
      'Track my Gora Captain ride live: https://goracabs.com/track/t1',
      'My current location: https://maps.google.com/?q=1.000000,2.000000',
    ]);
    expect(shareLocationText(lat: 1, lng: 2), 'My current location: https://maps.google.com/?q=1.000000,2.000000');
    expect(shareLocationText(trackUrl: ''), isEmpty);
    expect(shareLocationText(), isEmpty);
    L10n.debugSet('hi');
    final hi = shareLocationText(trackUrl: 'https://goracabs.com/track/t1', lat: 1, lng: 2);
    expect(hi, contains('https://goracabs.com/track/t1'));
    expect(hi, isNot(contains('Track my')));
  });

  Future<void> pumpButton(WidgetTester tester, {String? rideId}) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => ElevatedButton(
        onPressed: () => shareMyLocation(context, rideId: rideId),
        child: const Text('share'),
      ),
    ))));
    await tester.tap(find.text('share'));
    await tester.pumpAndSettle();
  }

  testWidgets('during a ride: the live link of THAT ride and the spot are shared', (tester) async {
    String? asked, shared;
    debugLocate = () async => (lat: 23.0, lng: 72.5);
    debugTrackUrl = (id) async {
      asked = id;
      return 'https://goracabs.com/track/tok';
    };
    debugShare = (t) async => shared = t;
    await pumpButton(tester, rideId: 'r1');
    expect(asked, 'r1');
    expect(shared, contains('https://goracabs.com/track/tok'));
    expect(shared, contains('https://maps.google.com/?q=23.000000,72.500000'));
  });

  testWidgets('off a ride: only the spot, no link is asked for', (tester) async {
    var asked = false;
    String? shared;
    debugLocate = () async => (lat: 23.0, lng: 72.5);
    debugTrackUrl = (id) async {
      asked = true;
      return 'x';
    };
    debugShare = (t) async => shared = t;
    await pumpButton(tester);
    expect(asked, isFalse);
    expect(shared, 'My current location: https://maps.google.com/?q=23.000000,72.500000');
  });

  testWidgets('the link failed but the spot is known: the spot is still shared', (tester) async {
    String? shared;
    debugLocate = () async => (lat: 23.0, lng: 72.5);
    debugTrackUrl = (id) async => null;
    debugShare = (t) async => shared = t;
    await pumpButton(tester, rideId: 'r1');
    expect(shared, startsWith('My current location:'));
  });

  testWidgets('nothing known: no share sheet, the driver is told why', (tester) async {
    var sharedAny = false;
    debugLocate = () async => null;
    debugTrackUrl = (id) async => null;
    debugShare = (t) async => sharedAny = true;
    await pumpButton(tester, rideId: 'r1');
    expect(sharedAny, isFalse);
    expect(find.byKey(const ValueKey('share_location_failed')), findsOneWidget);
  });
}
