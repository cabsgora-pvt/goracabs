// Batch D11: back-to-back — the next taxi request near the drop, shown on the
// trip screen while the trip is under way.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/ride/logic/dismissed_requests.dart';
import 'package:gora_driver/features/ride/widgets/next_ride_offer.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/services/driver_api_service.dart';

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;
MockClient _client() => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    });
bool _is(http.Request r, String method, String path) => r.method == method && r.url.path.endsWith(path);
int _n(String method, String path) => _calls.where((r) => _is(r, method, path)).length;

Map<String, dynamic> _row(String id, {bool after = true, int? expiresInSec}) => {
      'id': id,
      'pickupAddress': 'Station Road, Ahmedabad',
      'dropAddress': 'CG Road',
      'pickupLat': 23.02, 'pickupLng': 72.57, 'dropLat': 23.03, 'dropLng': 72.56,
      'fare': 180, 'totalFare': 180, 'service': 'taxi', 'vehicleType': 'Cab',
      'pickupDistance': 2.4,
      if (after) 'afterCurrentTrip': true,
      if (expiresInSec != null) ...{
        'offeredToMe': true,
        'offerExpiresAt': DateTime.now().add(Duration(seconds: expiresInSec)).toUtc().toIso8601String(),
      },
    };

Future<void> _pump(WidgetTester tester, Widget w) => http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: w))));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, _client);

Future<void> _settle(WidgetTester tester, [int ticks = 8]) => http.runWithClient(() async {
      for (var i = 0; i < ticks; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, _client);

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = _client;
    DriverApiService.resetServerClock();
  });

  test('only afterCurrentTrip rows, not declined here, not lapsed', () {
    final now = DateTime.now();
    DismissedRequests.dismiss('gone');
    final list = nextRideRequestsOf({
      'rides': [
        _row('a'),
        _row('plain', after: false),
        _row('gone'),
        _row('lapsed', expiresInSec: -5),
        _row('live', expiresInSec: 20),
        'junk',
      ],
    }, now: now);
    expect(list.map((r) => r['id']), ['a', 'live']);
    expect(nextRideRequestsOf({'rides': null}), isEmpty);
  });

  testWidgets('not under way: the feed is never read, nothing shows', (tester) async {
    await _pump(tester, const NextRideOffer(rideId: 'cur', active: false));
    expect(_n('GET', '/rides/driver/pending'), 0);
    expect(find.byKey(const ValueKey('next_ride_offer')), findsNothing);
  });

  testWidgets('under way: the request shows; Accept queues it and the feed stops', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/rides/driver/pending')) return _json({'rides': [_row('n1', expiresInSec: 25)], 'busy': true, 'backToBack': true});
      if (_is(r, 'POST', '/rides/n1/accept')) return _json({'success': true, 'ride': {'_id': 'n1', 'status': 'accepted'}});
      return null;
    };
    await _pump(tester, const NextRideOffer(rideId: 'cur', active: true, every: Duration(seconds: 1)));
    expect(find.byKey(const ValueKey('next_ride_offer')), findsOneWidget);
    expect(find.text('Next ride request'), findsOneWidget);
    expect(find.text('₹180'), findsOneWidget);
    expect(find.byKey(const ValueKey('next_ride_countdown')), findsOneWidget);
    expect(find.textContaining('after this ride'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('next_ride_accept')));
    await _settle(tester);
    expect(_n('POST', '/rides/n1/accept'), 1);
    expect(find.byKey(const ValueKey('next_ride_offer')), findsNothing);
    expect(find.byKey(const ValueKey('next_ride_queued')), findsOneWidget);
    expect(find.textContaining('Station Road'), findsOneWidget);

    final polls = _n('GET', '/rides/driver/pending');
    await _settle(tester, 30);   // 3 s
    expect(_n('GET', '/rides/driver/pending'), polls, reason: 'one ride queued: no more requests read');
  });

  testWidgets('Decline: the card goes, the server is told, it does not come back', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/rides/driver/pending')) return _json({'rides': [_row('n2')], 'busy': true});
      if (_is(r, 'POST', '/rides/n2/reject')) return _json({'success': true});
      return null;
    };
    await _pump(tester, const NextRideOffer(rideId: 'cur', active: true, every: Duration(seconds: 1)));
    expect(find.byKey(const ValueKey('next_ride_offer')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('next_ride_decline')));
    await _settle(tester, 25);
    expect(_n('POST', '/rides/n2/reject'), 1);
    expect(find.byKey(const ValueKey('next_ride_offer')), findsNothing);
  });

  testWidgets('taken by someone else: told why, the card goes', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/rides/driver/pending')) return _json({'rides': [_row('n3')], 'busy': true});
      if (_is(r, 'POST', '/rides/n3/accept')) return _json({'error': 'Ride already taken', 'code': 'RIDE_TAKEN'}, 409);
      return null;
    };
    await _pump(tester, const NextRideOffer(rideId: 'cur', active: true, every: Duration(seconds: 30)));
    await tester.tap(find.byKey(const ValueKey('next_ride_accept')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('next_ride_failed')), findsOneWidget);
    expect(find.byKey(const ValueKey('next_ride_offer')), findsNothing);
    expect(find.byKey(const ValueKey('next_ride_queued')), findsNothing);
  });

  testWidgets('the offer window runs out: the card goes by itself', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/rides/driver/pending')) return _json({'rides': [_row('n4', expiresInSec: 2)], 'busy': true});
      return null;
    };
    await _pump(tester, const NextRideOffer(rideId: 'cur', active: true, every: Duration(seconds: 30)));
    expect(find.byKey(const ValueKey('next_ride_offer')), findsOneWidget);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2600)));
    await _settle(tester, 15);
    expect(find.byKey(const ValueKey('next_ride_offer')), findsNothing);
  });

  testWidgets('Hindi at 320 px: no overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    L10n.debugSet('hi');
    _api = (r) => _is(r, 'GET', '/rides/driver/pending') ? _json({'rides': [_row('n5', expiresInSec: 25)], 'busy': true}) : null;
    await _pump(tester, const SizedBox(width: 300, child: NextRideOffer(rideId: 'cur', active: true, every: Duration(seconds: 30))));
    expect(tester.takeException(), isNull);
    expect(find.text('अगली राइड का अनुरोध'), findsOneWidget);
  });
}
