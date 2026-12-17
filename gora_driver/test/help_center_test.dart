// Batch D15: Captain Help Center — ask captains nearby for help, or help one.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/account/pages/help_center_page.dart';
import 'package:gora_driver/features/ride/widgets/chat_location.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/push_service.dart';

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;
MockClient _client() => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    });
bool _is(http.Request r, String method, String path) => r.method == method && r.url.path.endsWith(path);
List<http.Request> _posts(String path) => _calls.where((r) => _is(r, 'POST', path)).toList();

const _types = [
  {'key': 'puncture', 'label': 'Flat tyre / puncture', 'fee': 50},
  {'key': 'battery', 'label': 'Battery down (jump start)', 'fee': 0},
  {'key': 'fuel', 'label': 'Out of fuel / CNG', 'fee': 0},
  {'key': 'breakdown', 'label': 'Vehicle breakdown', 'fee': 0},
  {'key': 'accident', 'label': 'Minor accident', 'fee': 0},
  {'key': 'other', 'label': 'Something else', 'fee': 0},
];

Map<String, dynamic> _feed({bool enabled = true, Map? mine, Map? helping, List nearby = const [], num wallet = 120}) => {
      'enabled': enabled, 'radiusKm': 5, 'walletBalance': wallet, 'types': _types,
      'mine': mine, 'helping': helping, 'nearby': nearby,
    };

Map<String, dynamic> _req(String id, {String status = 'open', num fee = 0, String type = 'puncture', Map<String, dynamic> extra = const {}}) => {
      'id': id, 'type': type, 'label': 'Flat tyre / puncture', 'note': 'Near SG highway petrol pump',
      'status': status, 'fee': fee, 'lat': 23.03, 'lng': 72.51, 'askerName': 'Ramesh', 'helperName': '',
      'askerPhone': '', 'helperPhone': '', ...extra,
    };

Future<void> _open(WidgetTester tester) => http.runWithClient(() async {
      // A phone-sized screen (the page is a lazy list).
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: HelpCenterPage()));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, _client);

Future<void> _settle(WidgetTester tester, [int ticks = 8]) => http.runWithClient(() async {
      for (var i = 0; i < ticks; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, _client);

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _settle(tester);
}

Map<String, dynamic> _body(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    DriverApiService.closeSharedClient();
    DriverApiService.sharedClientFactory = _client;
    DriverApiService.resetServerClock();
    HelpCenterPage.every = const Duration(seconds: 30);
    HelpCenterPage.locate = () async => (lat: 23.03, lng: 72.51);
  });
  tearDown(ChatDirections.reset);

  test('helpers: fee text, refusal text by code, push route', () {
    expect(helpFeeText(0), 'Free');
    expect(helpFeeText(50), '₹50');
    expect(helpFeeText(49.5), '₹49.5');
    expect(helpErrorText({'code': 'LOW_WALLET', 'fee': 50}), 'This help costs ₹50 from your wallet. Add money to your wallet first.');
    expect(helpErrorText({'code': 'HELP_TAKEN', 'error': 'x'}), 'Another captain is already helping, or the request was closed.');
    expect(helpErrorText({'error': 'Server said no'}), 'Server said no');
    expect(helpErrorText({}), 'Something went wrong. Please try again.');
    expect(helpTypeLabel('battery'), 'Battery down (jump start)');
    expect(helpTypeLabel('new_kind', 'From server'), 'From server');
    expect(routeForPush({'type': 'help_request', 'helpId': 'h1'}), '/help-center');
    expect(routeForPush({'type': 'help_done'}), '/help-center');
    expect(routeForPush({'type': 'chat'}), isNull);
    expect(routeForPush({}), isNull);
  });

  testWidgets('ask: choose a problem, add a note — sent with my location', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) return _json(_feed());
      if (_is(r, 'POST', '/auth/driver/help')) return _json({'success': true, 'request': _req('h1'), 'notified': 3});
      return null;
    };
    await _open(tester);
    expect(find.byKey(const ValueKey('help_ask')), findsOneWidget);
    expect(find.text('Flat tyre / puncture · ₹50'), findsOneWidget);
    expect(find.text('Battery down (jump start) · Free'), findsOneWidget);
    expect(find.byKey(const ValueKey('help_wallet')), findsOneWidget, reason: 'a paid type: the wallet balance is shown');

    // No problem chosen: nothing is sent.
    await _tap(tester, 'help_send');
    expect(_posts('/auth/driver/help'), isEmpty);
    expect(find.text('Choose what the problem is'), findsOneWidget);

    await _tap(tester, 'help_type_battery');
    await tester.enterText(find.byKey(const ValueKey('help_note')), '  Near the flyover  ');
    await _tap(tester, 'help_send');
    final sent = _posts('/auth/driver/help');
    expect(sent, hasLength(1));
    expect(_body(sent.single), {'type': 'battery', 'note': 'Near the flyover', 'lat': 23.03, 'lng': 72.51});
    expect(find.text('Sent to 3 captains near you'), findsOneWidget);
  });

  testWidgets('ask without a location: nothing sent, told to turn location on', (tester) async {
    HelpCenterPage.locate = () async => null;
    _api = (r) => _is(r, 'GET', '/auth/driver/help') ? _json(_feed()) : null;
    await _open(tester);
    await _tap(tester, 'help_type_fuel');
    await _tap(tester, 'help_send');
    expect(_posts('/auth/driver/help'), isEmpty);
    expect(find.textContaining('Your location is needed'), findsOneWidget);
  });

  testWidgets('ask refused (low wallet): the reason in the app language', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) return _json(_feed(wallet: 10));
      if (_is(r, 'POST', '/auth/driver/help')) return _json({'error': 'x', 'code': 'LOW_WALLET', 'fee': 50, 'walletBalance': 10}, 409);
      return null;
    };
    await _open(tester);
    await _tap(tester, 'help_type_puncture');
    await _tap(tester, 'help_send');
    expect(find.text('This help costs ₹50 from your wallet. Add money to your wallet first.'), findsOneWidget);
  });

  testWidgets('my request, waiting: no ask form, cancel asks first', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) return _json(_feed(mine: _req('m1', extra: {'mine': true})));
      if (_is(r, 'POST', '/auth/driver/help/m1')) return _json({'success': true});
      return null;
    };
    await _open(tester);
    expect(find.text('Asking captains near you…'), findsOneWidget);
    expect(find.byKey(const ValueKey('help_ask')), findsNothing);
    expect(find.byKey(const ValueKey('help_done')), findsNothing, reason: 'nobody accepted yet');

    await _tap(tester, 'help_cancel');
    expect(find.text('Cancel your help request?'), findsOneWidget);
    await _tap(tester, 'help_confirm_yes');
    expect(_body(_posts('/auth/driver/help/m1').single), {'action': 'cancel'});
  });

  testWidgets('helper coming: name, distance, call; "I got help" says the fee first', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) {
        return _json(_feed(mine: _req('m2', status: 'accepted', fee: 50, extra: {
          'mine': true, 'helperName': 'Suresh', 'helperPhone': '9876500000', 'helperKm': 1.24,
        })));
      }
      if (_is(r, 'POST', '/auth/driver/help/m2')) return _json({'success': true});
      return null;
    };
    await _open(tester);
    expect(find.text('Suresh is coming to help'), findsOneWidget);
    expect(find.text('1.2 km away'), findsOneWidget);
    expect(find.byKey(const ValueKey('help_call_helper')), findsOneWidget);

    await _tap(tester, 'help_done');
    expect(find.text('Confirm you got help? ₹50 will go from your wallet to Suresh.'), findsOneWidget);
    await _tap(tester, 'help_confirm_yes');
    expect(_body(_posts('/auth/driver/help/m2').single), {'action': 'done'});
    expect(find.text('Thanks! Help marked as done.'), findsOneWidget);
  });

  testWidgets('nearby: I\'ll help accepts, Not now declines', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) {
        return _json(_feed(nearby: [_req('n1', fee: 50, extra: {'km': 0.8}), _req('n2', type: 'fuel', extra: {'km': 2.5})]));
      }
      if (_is(r, 'POST', '/auth/driver/help/n1')) return _json({'success': true, 'request': _req('n1', status: 'accepted')});
      if (_is(r, 'POST', '/auth/driver/help/n2')) return _json({'success': true});
      return null;
    };
    await _open(tester);
    expect(find.byKey(const ValueKey('help_req_n1')), findsOneWidget);
    expect(find.text('Earn ₹50'), findsOneWidget);
    expect(find.text('Ramesh · 0.8 km away'), findsOneWidget);

    await _tap(tester, 'help_accept_n1');
    expect(_body(_posts('/auth/driver/help/n1').single), {'action': 'accept'});
    await _tap(tester, 'help_decline_n2');
    expect(_body(_posts('/auth/driver/help/n2').single), {'action': 'decline'});
  });

  testWidgets('accept refused (taken): told why', (tester) async {
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) return _json(_feed(nearby: [_req('n3', extra: {'km': 1})]));
      if (_is(r, 'POST', '/auth/driver/help/n3')) return _json({'error': 'x', 'code': 'HELP_TAKEN'}, 409);
      return null;
    };
    await _open(tester);
    await _tap(tester, 'help_accept_n3');
    expect(find.text('Another captain is already helping, or the request was closed.'), findsOneWidget);
  });

  testWidgets('helping: call, navigate, can\'t help — and no second accept', (tester) async {
    final opened = <Uri>[];
    ChatDirections.open = (uri, {external = false}) async { opened.add(uri); return true; };
    _api = (r) {
      if (_is(r, 'GET', '/auth/driver/help')) {
        return _json(_feed(
          helping: _req('g1', status: 'accepted', fee: 50, extra: {'helping': true, 'askerPhone': '9876511111', 'km': 1.5}),
          nearby: [_req('n4', extra: {'km': 2})],
        ));
      }
      if (_is(r, 'POST', '/auth/driver/help/g1')) return _json({'success': true});
      return null;
    };
    await _open(tester);
    expect(find.byKey(const ValueKey('help_helping')), findsOneWidget);
    expect(find.byKey(const ValueKey('help_call_asker')), findsOneWidget);
    expect(find.textContaining('₹50 comes to your wallet'), findsOneWidget);
    final accept = tester.widget<ElevatedButton>(find.byKey(const ValueKey('help_accept_n4')));
    expect(accept.onPressed, isNull, reason: 'one captain at a time');

    await _tap(tester, 'help_navigate');
    expect(opened.single.toString(), 'google.navigation:q=23.03,72.51&mode=d');

    await _tap(tester, 'help_withdraw');
    await _tap(tester, 'help_confirm_yes');
    expect(_body(_posts('/auth/driver/help/g1').single), {'action': 'withdraw'});
  });

  testWidgets('turned off by admin: said so, no ask form', (tester) async {
    _api = (r) => _is(r, 'GET', '/auth/driver/help') ? _json(_feed(enabled: false)) : null;
    await _open(tester);
    expect(find.byKey(const ValueKey('help_off')), findsOneWidget);
    expect(find.byKey(const ValueKey('help_ask')), findsNothing);
  });

  testWidgets('load fails: retry', (tester) async {
    var fail = true;
    _api = (r) => _is(r, 'GET', '/auth/driver/help') ? (fail ? _json({'error': 'down'}, 500) : _json(_feed())) : null;
    await _open(tester);
    expect(find.byKey(const ValueKey('help_retry')), findsOneWidget);
    fail = false;
    await _tap(tester, 'help_retry');
    expect(find.byKey(const ValueKey('help_ask')), findsOneWidget);
  });

  testWidgets('Hindi: the page and its chips are translated', (tester) async {
    L10n.debugSet('hi');
    _api = (r) => _is(r, 'GET', '/auth/driver/help') ? _json(_feed()) : null;
    await _open(tester);
    expect(find.text('Captain Help Center'), findsNothing);
    expect(find.text('Need help on the road?'), findsNothing);
    expect(find.textContaining('Flat tyre'), findsNothing);
  });
}
