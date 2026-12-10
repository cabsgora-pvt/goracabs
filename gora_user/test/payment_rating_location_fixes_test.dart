import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/location_service.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  9  location: Settings never opens without a word first ("Not now" keeps
//     it closed); a last-known fix older than 2 minutes is not the pickup;
//  10 outstation: one Confirm runs at a time (a second tap cannot pay again);
//     a wallet payment with no answer reads the wallet before saying anything,
//     so the rider is never told to pay twice for money already taken;
//  11 rating: a rating with no answer stays, with Retry (and Skip); a double
//     tap sends it once.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home, {GlobalKey<NavigatorState>? navigatorKey}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home, navigatorKey: navigatorKey),
    );

void _size(WidgetTester tester, [Size s = const Size(412, 900)]) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
  while (tester.takeException() != null) {}
}

// ── Geolocator stand-in ──
const _geo = MethodChannel('flutter.baseflow.com/geolocator');
final geoCalls = <String>[];

Map<String, dynamic> _pos(double lat, double lng, DateTime at) => {
      'latitude': lat, 'longitude': lng, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0, 'speed': 0.0,
      'speed_accuracy': 1.0, 'timestamp': at.millisecondsSinceEpoch, 'is_mocked': false,
    };

/// [service] GPS on/off; [permission] 0 denied, 1 denied for good, 3 always;
/// [fresh] answers getCurrentPosition (null: it fails); [last] the phone's
/// last known fix.
void _gps({bool service = true, int permission = 3, Map<String, dynamic>? fresh, Map<String, dynamic>? last}) {
  geoCalls.clear();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_geo, (call) async {
    geoCalls.add(call.method);
    switch (call.method) {
      case 'isLocationServiceEnabled': return service;
      case 'checkPermission':
      case 'requestPermission': return permission;
      case 'getCurrentPosition':
        if (fresh == null) throw PlatformException(code: 'TIMEOUT', message: 'no fix in time');
        return fresh;
      case 'getLastKnownPosition': return last;
      case 'openLocationSettings':
      case 'openAppSettings': return true;
    }
    return null;
  });
}

// ── Outstation, from the where-to form to Confirm Booking ──
const _pickup = 'DLF Cyber City, Sector 24, Gurugram, Haryana 122002';
const _drop = 'Hawa Mahal Road, Badi Choupad, Jaipur, Rajasthan 302002';

class _Outstation {
  final requests = <http.Request>[];
  Duration walletDelay = Duration.zero;
  /// How long POST /promos/preview takes to answer.
  Duration promoDelay = Duration.zero;
  List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/places/reverse')) return _json({'address': _pickup});
        if (p.endsWith('/places/autocomplete')) {
          return _json({'predictions': [
            {'placeId': 'hawa', 'description': _drop, 'mainText': 'Hawa Mahal', 'secondaryText': 'Badi Choupad, Jaipur'},
          ]});
        }
        if (p.endsWith('/places/details')) return _json({'lat': 26.9239, 'lng': 75.8267, 'address': _drop});
        if (p.endsWith('/payment/config')) return _json({'razorpay': {'enabled': false}, 'walletEnabled': true});
        if (p.endsWith('/fare/estimate')) {
          final rt = (jsonDecode(req.body) as Map)['tripType'] == 'round_trip';
          return _json({'available': true, 'oneWayKm': 268, 'oneWayMin': 310, 'vehicles': [
            {'name': 'SUV', 'capacity': 6, 'fare': rt ? 9800 : 5400, 'etaMin': 6, 'imageUrl': '',
              'quoteToken': rt ? 'q-SUV-rt' : 'q-SUV', 'breakdown': {'base': rt ? 9800 : 5400, 'days': 1}},
          ]});
        }
        if (p.endsWith('/promos/preview')) {
          await Future<void>.delayed(promoDelay);
          return _json({'valid': true, 'code': 'SAVE400', 'discount': 400, 'payable': 5000});
        }
        if (p.endsWith('/wallet/pay')) {
          await Future<void>.delayed(walletDelay);
          return _json({'success': true, 'balance': 600});
        }
        if (p.endsWith('/rides/book')) return _json({'ride': {'id': 'r-out-1', 'otp': '4821'}});
        if (p.endsWith('/rides/r-out-1')) {
          return _json({'_id': 'r-out-1', 'service': 'outstation', 'status': 'pending', 'uiPhase': 'finding',
            'pickupAddress': _pickup, 'dropAddress': _drop, 'fare': 5400, 'paymentMode': 'wallet',
            'pickupLat': 28.4950, 'pickupLng': 77.0895, 'dropLat': 26.9239, 'dropLng': 75.8267});
        }
        return _json({});
      });
}

Future<void> _toConfirm(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).at(1), 'Hawa Mahal');
  await wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal'));
  await wait(tester, 400);
  await tester.tap(find.text('Confirm Location'));
  await wait(tester, 1500);
  final sheet = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
  await tester.drag(sheet, const Offset(0, -600), warnIfMissed: false);
  await wait(tester, 400);
  await tester.scrollUntilVisible(find.text('₹5400'), 150, scrollable: sheet);
  await wait(tester, 300);
  await tester.tap(find.text('₹5400').first);
  await wait(tester, 500);
  await tester.tap(find.text('Book Trip'));
  await wait(tester, 800);
  // Pay from the Gora wallet.
  await tester.tap(find.text('Cash').last);
  await wait(tester, 500);
  await tester.tap(find.text('Gora Wallet'));
  await wait(tester, 500);
}

/// A widget whose context the payment code can use (for its snack bars).
class _Host extends StatelessWidget {
  final void Function(BuildContext) onContext;
  const _Host(this.onContext);
  @override
  Widget build(BuildContext context) => Scaffold(body: Builder(builder: (c) {
        onContext(c);
        return const SizedBox.expand();
      }));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't'});
  });

  // ── 9 · location ──
  group('9 · location', () {
    test('a last-known fix counts only while it is under 2 minutes old', () {
      final now = DateTime(2026, 12, 10, 10, 0);
      expect(LocationService.isRecent(now.subtract(const Duration(seconds: 70)), now: now), isTrue);
      expect(LocationService.isRecent(now.subtract(const Duration(minutes: 3)), now: now), isFalse);
      expect(LocationService.isRecent(now.subtract(const Duration(hours: 5)), now: now), isFalse);
    });

    test('no fresh fix: an old last-known one is not the pickup; a recent one is', () async {
      LocationService.explain = (_) async => false;
      _gps(last: _pos(28.49, 77.08, DateTime.now().subtract(const Duration(hours: 3))));
      expect(await LocationService.getCurrentLocation(), isNull);
      _gps(last: _pos(28.49, 77.08, DateTime.now().subtract(const Duration(seconds: 40))));
      final p = await LocationService.getCurrentLocation();
      expect(p?.latitude, 28.49);
    });

    test('location off: explained first; "Not now" never opens Settings', () async {
      final asked = <LocationBlock>[];
      LocationService.explain = (why) async {
        asked.add(why);
        return false;
      };
      _gps(service: false);
      expect(await LocationService.getCurrentLocation(), isNull);
      expect(asked, [LocationBlock.serviceOff]);
      expect(geoCalls, isNot(contains('openLocationSettings')));

      LocationService.explain = (why) async => true;
      _gps(service: false);
      await LocationService.getCurrentLocation();
      expect(geoCalls, contains('openLocationSettings'), reason: '"Open settings" opens it');
    });

    test('permission refused for good: explained first, Settings only on "Open settings"', () async {
      final asked = <LocationBlock>[];
      LocationService.explain = (why) async {
        asked.add(why);
        return false;
      };
      _gps(permission: 1);
      expect(await LocationService.getCurrentLocation(), isNull);
      expect(asked, [LocationBlock.deniedForever]);
      expect(geoCalls, isNot(contains('openAppSettings')));
    });

    testWidgets('the real explanation: a dialog; "Not now" answers no, "Open settings" yes', (tester) async {
      await tester.pumpWidget(_app(const Scaffold(body: SizedBox()), navigatorKey: SessionGuard.navigatorKey));
      Future<bool>? answer;
      answer = LocationService.explain(LocationBlock.serviceOff);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('location-explain')), findsOneWidget);
      expect(find.text('Turn on location'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(await answer, isFalse);

      answer = LocationService.explain(LocationBlock.deniedForever);
      await tester.pumpAndSettle();
      expect(find.text('Allow location access'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('location-explain-open')));
      await tester.pumpAndSettle();
      expect(await answer, isTrue);
    });
  });

  // ── 10 · outstation wallet ──
  group('10 · outstation', () {
    late BuildContext ctx;
    Future<PaymentResult> prepay(WidgetTester tester, MockClient client) async {
      await tester.pumpWidget(_app(_Host((c) => ctx = c)));
      late PaymentResult out;
      await http.runWithClient(() async {
        out = await PaymentService.prepayOutstation(ctx, method: 'wallet', amount: 5400);
      }, () => client);
      await tester.pump();
      return out;
    }

    MockClient walletServer(List<http.Request> log, {required Object? wallet}) => MockClient((req) async {
          log.add(req);
          if (req.url.path.endsWith('/wallet/pay')) throw http.ClientException('timed out', req.url);
          if (req.url.path.endsWith('/wallet')) {
            if (wallet == null) throw http.ClientException('offline', req.url);
            return _json(wallet);
          }
          return _json({});
        });

    testWidgets('no answer, but the wallet shows the debit: paid (once), the booking goes on', (tester) async {
      final log = <http.Request>[];
      final now = DateTime.now().toUtc();
      final out = await prepay(tester, walletServer(log, wallet: {'balance': 600, 'transactions': [
        {'type': 'debit', 'source': 'ride', 'ref': '', 'amount': 5400, 'createdAt': now.toIso8601String()},
        {'type': 'debit', 'source': 'ride', 'ref': 'r-old', 'amount': 5400, 'createdAt': now.toIso8601String()},
      ]}));
      expect(out.success, isTrue);
      expect(log.where((r) => r.url.path.endsWith('/wallet/pay')), hasLength(1), reason: 'never paid twice');
    });

    testWidgets('no answer and no debit in the wallet: "no money was taken"', (tester) async {
      final log = <http.Request>[];
      final out = await prepay(tester, walletServer(log, wallet: {'balance': 6000, 'transactions': [
        // An old, linked one does not count.
        {'type': 'debit', 'source': 'ride', 'ref': 'r-old', 'amount': 5400,
          'createdAt': DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String()},
      ]}));
      expect(out.success, isFalse);
      expect(out.error, 'Could not reach Gora. No money was taken from your wallet. Please try again.');
      expect(find.text(out.error!), findsOneWidget);
    });

    testWidgets('no answer and the wallet cannot be read: told to check it before paying again', (tester) async {
      final log = <http.Request>[];
      final out = await prepay(tester, walletServer(log, wallet: null));
      expect(out.success, isFalse);
      expect(out.error, startsWith('Could not confirm the wallet payment. Check your wallet before you try again'));
    });

    testWidgets('Confirm tapped twice: one wallet payment, one booking, under a spinner', (tester) async {
      _size(tester, const Size(412, 2600));
      _gps(fresh: _pos(28.4950, 77.0895, DateTime.now()), last: null);
      final server = _Outstation()..walletDelay = const Duration(seconds: 2);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toConfirm(tester);
        final confirm = find.text('Confirm Booking');
        expect(confirm, findsOneWidget);
        await tester.tap(confirm);
        await tester.tap(confirm, warnIfMissed: false);
        await tester.pump();
        expect(find.byKey(const ValueKey('os-paying')), findsOneWidget);
        await wait(tester, 3500);
      }, () => server.client);
      expect(server.hits('/wallet/pay'), hasLength(1));
      expect(server.hits('/rides/book'), hasLength(1));
      expect(find.byKey(const ValueKey('os-paying')), findsNothing);
      await _teardown(tester);
    });

    // With a coupon, Confirm first asks the server for the price (no spinner
    // yet): the rider can open the sheet again and confirm a second time.
    testWidgets('Confirm again while the coupon price is being checked: still one payment, one booking', (tester) async {
      _size(tester, const Size(412, 2600));
      _gps(fresh: _pos(28.4950, 77.0895, DateTime.now()), last: null);
      // A slow wallet too: the first payment is still out when the second
      // confirm's price check comes back.
      final server = _Outstation()..walletDelay = const Duration(seconds: 4);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toConfirm(tester);
        await tester.tap(find.text('Coupon'));
        await wait(tester, 500);
        await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'SAVE400');
        await tester.tap(find.text('Apply'));
        await wait(tester, 800);
        expect(find.text('−₹400'), findsWidgets, reason: 'the coupon is on (chip and fare line)');
        server.promoDelay = const Duration(seconds: 3);
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 700);
        // The sheet is gone and nothing covers the screen yet: Book Trip, Confirm.
        expect(find.byKey(const ValueKey('os-paying')), findsNothing);
        // The "Coupon applied" note would sit over the button.
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
        await wait(tester, 300);
        await tester.tap(find.text('Book Trip'));
        await wait(tester, 800);
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 10000);
      }, () => server.client);
      expect(server.hits('/wallet/pay'), hasLength(1), reason: 'never two wallet payments for one trip');
      expect(server.hits('/rides/book'), hasLength(1));
      await _teardown(tester);
    });
  });

  // ── 11 · rating ──
  group('11 · rating', () {
    late List<http.Request> rates;
    late bool down;
    late Duration delay;
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/rate')) {
        rates.add(req);
        await Future<void>.delayed(delay);
        if (down) throw http.ClientException('offline', req.url);
        return _json({'success': true, 'rated': 'driver', 'rating': 5});
      }
      return _json({});
    });
    setUp(() {
      rates = [];
      down = false;
      delay = Duration.zero;
    });

    Future<void> open(WidgetTester tester) async {
      _size(tester);
      await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ravi', vehicleName: 'Cab', rideId: 'r1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('rating-star-5')));
      await tester.pump();
    }

    testWidgets('no answer: stays with Retry and Skip; Retry sends it and goes home', (tester) async {
      down = true;
      await http.runWithClient(() async {
        await open(tester);
        await tester.tap(find.byKey(const ValueKey('rating-submit')));
        await wait(tester, 500);
        expect(find.byType(RatingScreen), findsOneWidget, reason: 'not lost on the way home');
        expect(find.byKey(const ValueKey('rating-failed')), findsOneWidget);
        expect(find.text(ApiService.offlineMessage), findsOneWidget);
        expect(find.byKey(const ValueKey('rating-skip')), findsOneWidget);

        down = false;
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('rating-failed')), matching: find.text('Retry')));
        await wait(tester, 800);
      }, () => client);
      expect(rates, hasLength(2));
      expect(jsonDecode(rates.last.body)['rating'], 5);
      expect(find.byType(HomeScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('a double tap on Submit sends one rating', (tester) async {
      delay = const Duration(seconds: 1);
      await http.runWithClient(() async {
        await open(tester);
        // Two taps before a frame: the button has not rebuilt disabled yet.
        await tester.tap(find.byKey(const ValueKey('rating-submit')));
        await tester.tap(find.byKey(const ValueKey('rating-submit')), warnIfMissed: false);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('rating-submit')), warnIfMissed: false);
        await wait(tester, 1500);
      }, () => client);
      expect(rates, hasLength(1));
      await _teardown(tester);
    });
  });
}
