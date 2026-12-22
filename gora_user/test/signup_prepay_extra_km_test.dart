import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/login_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/ride_history_screen.dart';
import 'package:customer_app/screens/signup_screen.dart';
import 'package:customer_app/screens/trip_detail_screen.dart';
import 'package:customer_app/screens/welcome_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/outstation_prepay.dart';
import 'package:customer_app/utils/pending_coupon.dart';
import 'package:customer_app/widgets/ride_service_panels.dart';

// ─────────────────────────────────────────────────────────────────────────────
//  R5  Sign-up's back (the arrow and the phone's back) leaves for the phone
//      login, with the welcome screen under it, after ending the half-made
//      session — never an empty (black) navigator.
//  R6  An outstation trip paid at booking with a coupon prepays exactly what
//      /rides/book requires: the coupon is the server's on the fare WITHOUT
//      the toll per km and parking inside the quote, and those are added back.
//  R7  A round trip's extra km: on Trip details opened from Your trips, in its
//      shared text, and on the end-of-trip bill, whose total is what the rider
//      paid in all (as the invoice works it out).
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Future<void> wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

// ── The server's arithmetic, as reference ───────────────────────────────────

/// JavaScript's Math.round.
int _round(num x) => (x + 0.5).floor();

/// goraadmin lib/promo.ts evaluatePromo for a PromoCode row: [percent] of the
/// amount (else [flat]), capped at [cap], refused under [minFare];
/// clampDiscount = max(0, min(round(d), round(amount))).
int _evaluatePromo(num amount, {num percent = 0, num flat = 0, num cap = 0, num minFare = 0}) {
  if (minFare > 0 && amount < minFare) return 0;
  num d = percent > 0 ? amount * percent / 100 : flat;
  if (cap > 0) d = math.min(d, cap);
  return math.max(0, math.min(_round(d), _round(amount)));
}

/// goraadmin app/api/rides/book/route.ts — the prepayment an outstation trip
/// paid at booking (wallet / online) must cover:
///  ~517-523  autoToll = max(0, round(signed.toll)); computedFare = round(computedFare − autoToll)
///            parkingCharge = max(0, round(signed.parking)); computedFare = round(computedFare − parkingCharge)
///  ~550      promo = evaluatePromo(couponCode, fare, …)   (fare = computedFare)
///  ~585      required = max(0, round(fare + tip − couponDiscount + autoToll + parkingCharge))
int serverRequired(num signedFare, {num toll = 0, num parking = 0, num tip = 0, int Function(num fare)? coupon}) {
  num computedFare = signedFare;
  final autoToll = math.max(0, _round(toll));
  if (autoToll > 0) computedFare = _round(computedFare - autoToll);
  final parkingCharge = math.max(0, _round(parking));
  if (parkingCharge > 0) computedFare = _round(computedFare - parkingCharge);
  final fare = computedFare;
  final couponDiscount = coupon == null ? 0 : coupon(fare);
  return math.max(0, _round(fare + tip - couponDiscount + autoToll + parkingCharge));
}

// ── R6 · the outstation screen against a server that books like the real one ──

const _pickup = 'DLF Cyber City, Sector 24, Gurugram, Haryana 122002';
const _drop = 'Hawa Mahal Road, Badi Choupad, Jaipur, Rajasthan 302002';

/// GORA10: 10 % off, up to ₹1000.
int _gora10(num fare) => _evaluatePromo(fare, percent: 10, cap: 1000);

class _Server {
  final requests = <http.Request>[];
  List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();
  num walletPaid = 0;

  static const toll = 450, parking = 30;
  static Map<String, dynamic> suv(bool rt) => {
        'name': 'SUV', 'capacity': 6, 'fare': rt ? 9800 : 5400, 'etaMin': 6, 'imageUrl': '',
        'quoteToken': rt ? 'q-SUV-rt' : 'q-SUV', 'toll': toll, 'parking': parking,
        'parkingLines': [{'name': 'Jaipur Junction', 'side': 'drop', 'fee': parking}],
        'breakdown': {'base': rt ? 9320 : 4920, 'toll': toll, 'tollPerKm': 1.5, 'parking': parking, 'days': 1},
      };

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
          return _json({'available': true, 'oneWayKm': 268, 'oneWayMin': 310, 'vehicles': [suv(rt)]});
        }
        if (p.endsWith('/promos/preview')) {
          // goraadmin app/api/promos/preview: evaluatePromo on the fare sent.
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          final fare = b['fare'] as num;
          final d = _gora10(fare);
          return _json({'valid': d > 0, 'code': 'GORA10', 'discount': d, 'fare': fare, 'tip': 0,
              'payable': math.max(0, _round(fare - d))});
        }
        if (p.endsWith('/wallet/pay')) {
          walletPaid += (jsonDecode(req.body) as Map)['amount'] as num;
          return _json({'success': true, 'balance': 20000});
        }
        if (p.endsWith('/rides/book')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          final rt = b['tripType'] == 'round_trip';
          final required = serverRequired(suv(rt)['fare'] as num, toll: toll, parking: parking,
              coupon: b['couponCode'] == 'GORA10' ? _gora10 : null);
          if (walletPaid < required - 1) {
            return _json({'error': 'Your payment of ₹$walletPaid does not cover the ₹$required fare.',
                'code': 'prepaymentRequired', 'amountDue': required, 'refunded': walletPaid}, 402);
          }
          return _json({'ride': {'id': 'r-out-6', 'otp': '4821'}});
        }
        if (p.endsWith('/rides/r-out-6')) {
          return _json({'_id': 'r-out-6', 'service': 'outstation', 'status': 'pending', 'uiPhase': 'finding',
            'pickupAddress': _pickup, 'dropAddress': _drop, 'fare': 4920, 'paymentMode': 'wallet',
            'pickupLat': 28.4950, 'pickupLng': 77.0895, 'dropLat': 26.9239, 'dropLng': 75.8267});
        }
        return _json({});
      });
}

void _gps() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled': return true;
      case 'checkPermission':
      case 'requestPermission': return 3;
      case 'getCurrentPosition':
      case 'getLastKnownPosition':
        return <String, dynamic>{
          'latitude': 28.4950, 'longitude': 77.0895, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
          'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

/// Where-to form → the SUV (one way) → its booking sheet, paying from the wallet.
Future<void> _toSheet(WidgetTester tester) async {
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
  await tester.tap(find.text('Cash').last);
  await wait(tester, 500);
  await tester.tap(find.text('Gora Wallet'));
  await wait(tester, 500);
}

// ── R7 · a prepaid / cash round trip that ran 68 km over ──

const _twoTolls = [
  {'id': 't1', 'amount': 95, 'at': '2026-09-22T06:30:00.000Z', 'place': 'Kherki Daula Toll Plaza'},
  {'id': 't2', 'amount': 75, 'at': '2026-09-22T07:10:00.000Z', 'place': 'Shahjahanpur Toll Plaza'},
];

/// As GET /rides/:id and /rides/user return a completed round trip (server
/// lib/settlement.ts figuresFor): fare 9320 + extra km 68 × ₹15 = 1020 + toll
/// per km 450 + parking 30 = totalFare 10820; tolls paid to the driver 170.
Map<String, dynamic> _roundTrip({String payment = 'cash', int coupon = 0}) {
  final prepaid = payment != 'cash';
  const totalFare = 9320 + 1020 + 450 + 30;
  final prepaidAmount = prepaid ? 9320 + 450 + 30 - coupon : 0;
  return {
    '_id': 'rt-68', 'service': 'outstation', 'tripType': 'round_trip', 'status': 'completed',
    'paymentStatus': 'paid', 'paymentMode': payment, 'vehicleType': 'SUV',
    'fare': 9320, 'tip': 0, 'autoToll': 450, 'parkingCharge': 30,
    'rtIncludedKm': 600, 'rtExtraKm': 68, 'rtExtraKmRate': 15, 'rtExtraKmCharge': 1020,
    'totalFare': totalFare,
    if (coupon > 0) ...{'couponCode': 'GORA500', 'couponDiscount': coupon},
    if (prepaid) 'prepaidAmount': prepaidAmount,
    // What was still due after the booking: the whole trip (cash), or only
    // the extra km the prepayment did not cover.
    'amountDue': totalFare - coupon - prepaidAmount,
    'tollCharge': 170, 'tolls': _twoTolls,
    'pickupAddress': 'Gurugram', 'dropAddress': 'Jaipur', 'createdAt': '2026-09-22T05:00:00.000Z',
    'pickupLat': 28.45, 'pickupLng': 77.02, 'dropLat': 26.91, 'dropLng': 75.78,
  };
}

/// The texts of the bill row (or fare row) labelled [label].
List<String> _row(WidgetTester tester, String label) {
  final r = find.ancestor(of: find.text(label), matching: find.byType(Row)).first;
  return tester.widgetList<Text>(find.descendant(of: r, matching: find.byType(Text))).map((t) => t.data ?? '').toList();
}

Future<void> _openBill(WidgetTester tester, Map<String, dynamic> ride) async {
  _size(tester, const Size(400, 1400));
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.lightTheme,
    home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
        onPressed: () => showRideBill(c, ride), child: const Text('open'))))),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  final shared = <String>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    shared.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/share'), (call) async {
      final text = (call.arguments as Map?)?['text'];
      if (text is String) shared.add(text);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
  });

  // ── R5 ─────────────────────────────────────────────────────────────────────
  group('R5 · back on the sign-up form', () {
    late List<http.Request> calls;
    MockClient api() => MockClient((req) async {
          calls.add(req);
          final p = req.url.path;
          if (p.endsWith('/auth/logout')) return _json({'success': true, 'revoked': true});
          if (p.endsWith('/app-config')) return _json({'config': {'app': 'user'}});
          return _json({});
        });
    setUp(() => calls = []);

    // The form is the only route, as pushAndRemoveUntil leaves it after the
    // OTP (rider_sign_in.dart) and from home (an account with no name).
    Future<void> openSignup(WidgetTester tester) async {
      _size(tester, const Size(400, 1000));
      await PendingCoupon.save('SAVE50', service: 'taxi');
      await tester.pumpWidget(_app(const SignupScreen(phone: '9876543210')));
      await wait(tester, 300);
      expect(await ApiService.getToken(), 't');
    }

    Future<void> expectAtLogin(WidgetTester tester) async {
      expect(find.byType(SignupScreen), findsNothing);
      expect(find.byType(LoginScreen), findsOneWidget, reason: 'the phone login, not a black screen');
      // The session is over, here and on the server.
      final out = calls.where((c) => c.url.path.endsWith('/auth/logout')).toList();
      expect(out, hasLength(1));
      expect(out.single.headers['Authorization'], 'Bearer t', reason: 'sent before the token is dropped');
      expect(await ApiService.getToken(), isNull);
      expect(await PendingCoupon.load(), isNull);
      // Back from the login: the welcome screen, still not an empty navigator.
      await tester.state<NavigatorState>(find.byType(Navigator).first).maybePop();
      await wait(tester, 600);
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await wait(tester, 500);
    }

    testWidgets('the arrow: the phone login, the session ended', (tester) async {
      await http.runWithClient(() async {
        await openSignup(tester);
        await tester.tap(find.byKey(const ValueKey('signup-back')));
        await wait(tester, 1200);
        await expectAtLogin(tester);
      }, api);
    });

    testWidgets("the phone's back does the same", (tester) async {
      await http.runWithClient(() async {
        await openSignup(tester);
        // What the system back runs: maybePop on the app's navigator.
        await tester.state<NavigatorState>(find.byType(Navigator).first).maybePop();
        await wait(tester, 1200);
        await expectAtLogin(tester);
      }, api);
    });
  });

  // ── R6 ─────────────────────────────────────────────────────────────────────
  group('R6 · outstation paid at booking: exactly what /rides/book requires', () {
    test('the booking split and the prepayment match the server in every case', () {
      final coupons = <String, int Function(num)?>{
        'no coupon': null,
        '10% capped': (f) => _evaluatePromo(f, percent: 10, cap: 1000),
        '15% cap 500': (f) => _evaluatePromo(f, percent: 15, cap: 500),
        'flat 400': (f) => _evaluatePromo(f, flat: 400),
        'min fare 5000': (f) => _evaluatePromo(f, flat: 300, minFare: 5000),
        'odd percent': (f) => _evaluatePromo(f, percent: 7.5),
      };
      // One way and round trip; nothing, toll only, parking only, both; a
      // fractional toll as an older server could sign one.
      final quotes = <(num, num, num)>[
        (5400, 0, 0), (5400, 450, 0), (5400, 0, 30), (5400, 450, 30),
        (9800, 0, 0), (9800, 450, 0), (9800, 0, 60), (9800, 450, 60),
        (5017, 202.5, 35), (12345, 0.4, 0),
      ];
      for (final (quoted, toll, parking) in quotes) {
        for (final e in coupons.entries) {
          final b = OutstationBooking.of(quoted, toll: toll, parking: parking);
          final discount = e.value == null ? 0 : e.value!(b.fare);
          expect(b.prepay(couponDiscount: discount), serverRequired(quoted, toll: toll, parking: parking, coupon: e.value),
              reason: '$quoted / toll $toll / parking $parking / ${e.key}');
        }
      }
    });

    test('the coupon is checked on the fare without the toll and parking', () {
      final b = OutstationBooking.of(9800, toll: 450, parking: 30);
      expect((b.fare, b.autoToll, b.parking), (9320, 450, 30));
      // 10 % of 9320, not of 9800: the app used to prepay ₹8820 and get 402.
      expect(b.prepay(couponDiscount: _gora10(b.fare)), 8868);
      expect(b.prepay(), 9800, reason: 'no coupon: the quote itself');
      // A minimum fare the quote meets but the booked fare does not.
      final one = OutstationBooking.of(5400, toll: 450, parking: 30);
      expect(_evaluatePromo(one.fare, flat: 300, minFare: 5000), 0);
    });

    test('toll and parking are read from the row, else its breakdown', () {
      expect(quoteTollOf({'toll': 450, 'breakdown': {'toll': 1}}), 450);
      expect(quoteTollOf({'breakdown': {'toll': 450}}), 450);
      expect(quoteParkingOf({'parking': 30}), 30);
      expect(quoteParkingOf({'breakdown': {'parking': 60}}), 60);
      expect(quoteTollOf(null), 0);
      expect(quoteParkingOf({'parking': -5}), 0);
    });

    testWidgets('wallet + coupon + toll + parking: the preview is on the booked fare, the wallet pays the required amount, the booking goes through',
        (tester) async {
      _size(tester, const Size(412, 2600));
      _gps();
      final server = _Server();
      // One way SUV: quoted 5400 = fare 4920 + toll 450 + parking 30.
      final required = serverRequired(5400, toll: 450, parking: 30, coupon: _gora10);
      expect(required, 4908);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _toSheet(tester);
        await tester.tap(find.text('Coupon'));
        await wait(tester, 500);
        await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'gora10');
        await tester.tap(find.text('Apply'));
        await wait(tester, 800);
        expect((jsonDecode(server.hits('/promos/preview').single.body) as Map)['fare'], 4920,
            reason: 'the fare /rides/book checks the coupon on');
        expect(find.text('Coupon applied: −₹492 · you pay ₹4908'), findsOneWidget);
        expect(tester.widgetList<Text>(find.descendant(of: find.byKey(const ValueKey('price-total')), matching: find.byType(Text)))
            .map((t) => t.data).join(' | '), 'Total price | ₹4908');
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
        await wait(tester, 300);
        await tester.tap(find.text('Confirm Booking'));
        await wait(tester, 3000);
      }, () => server.client);
      final previews = server.hits('/promos/preview');
      expect(previews, hasLength(2), reason: 'checked again at Confirm');
      expect((jsonDecode(previews.last.body) as Map)['fare'], 4920);
      final pays = server.hits('/wallet/pay');
      expect(pays, hasLength(1));
      expect((jsonDecode(pays.single.body) as Map)['amount'], required);
      final books = server.hits('/rides/book');
      expect(books, hasLength(1));
      final body = jsonDecode(books.single.body) as Map<String, dynamic>;
      expect(body['fare'], 5400, reason: 'the quoted fare, as signed');
      expect(body['couponCode'], 'GORA10');
      expect(body['paymentMode'], 'wallet');
      expect(find.byType(ActiveRideScreen), findsOneWidget, reason: 'booked, no 402');
      await tester.pumpWidget(const SizedBox.shrink());
      await wait(tester, 1000);
      while (tester.takeException() != null) {}
    });
  });

  // ── R7 ─────────────────────────────────────────────────────────────────────
  group('R7 · round trip extra km', () {
    test('every field the receipt reads is copied onto the history row', () {
      final receipt = File('lib/utils/receipt.dart').readAsStringSync();
      final from = receipt.substring(receipt.indexOf('static List<String> parkingPlacesOf'), receipt.indexOf('bool get isCancelled'));
      final keys = RegExp(r"ride\['(\w+)'\]").allMatches(from).map((m) => m.group(1)!).toSet();
      expect(keys, containsAll(['rtExtraKmCharge', 'rtExtraKm', 'rtExtraKmRate', 'waitingChargeTotal', 'autoToll',
          'parkingCharge', 'parkingLines', 'tip', 'couponDiscount', 'tollCharge']));
      final history = File('lib/screens/ride_history_screen.dart').readAsStringSync();
      // Kept under another name on the row: fare → baseFare, totalFare →
      // total, deliveryStops → merged into stops.
      const renamed = {'fare': "'baseFare':", 'totalFare': "'total':", 'deliveryStops': "'stops': TripReceipt.stopsOf(r)"};
      for (final k in keys) {
        expect(history.contains(renamed[k] ?? "'$k':"), isTrue, reason: k);
      }
    });

    testWidgets('Your trips → Trip details: the extra km row, and the shared text has it', (tester) async {
      _size(tester, const Size(400, 2400));
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme, home: const RideHistoryScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
      }, () => MockClient((req) async => req.url.path.endsWith('/rides/user')
          ? _json({'rides': [_roundTrip()]})
          : _json({})));
      await tester.tap(find.byKey(const ValueKey('trip-rt-68')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(TripDetailScreen), findsOneWidget);
      expect(_row(tester, 'Extra km (68 km × ₹15)'), ['Extra km (68 km × ₹15)', '₹1020']);
      // fare + extra km + toll per km + parking, then the tolls paid to the driver.
      expect(_row(tester, 'Total Paid'), ['Total Paid', '₹${10820 + 170}']);

      await tester.tap(find.byIcon(Icons.share_outlined));
      await tester.pump();
      expect(shared, hasLength(1));
      expect(shared.single, contains('Extra km (68 km × ₹15): ₹1020'));
      expect(shared.single, contains('Total Paid: ₹10990'));
    });

    testWidgets('the bill, cash: the extra km row, and the rows add up to the total', (tester) async {
      await _openBill(tester, _roundTrip());
      expect(_row(tester, 'Fare'), ['Fare', '₹9320']);
      expect(_row(tester, 'Extra km (68 km × ₹15)'), ['Extra km (68 km × ₹15)', '₹1020']);
      expect(_row(tester, 'Toll charges'), ['Toll charges', '₹450']);
      expect(_row(tester, 'Parking charges'), ['Parking charges', '₹30']);
      expect(_row(tester, 'Tolls (2) · paid to driver'), ['Tolls (2) · paid to driver', '₹170']);
      expect(_row(tester, 'Total'), ['Total', '₹10990']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the bill, paid at booking: the extra km paid after the trip is in the total', (tester) async {
      await _openBill(tester, _roundTrip(payment: 'online'));
      expect(_row(tester, 'Fare (paid at booking)'), ['Fare (paid at booking)', '₹9320']);
      expect(_row(tester, 'Extra km (68 km × ₹15)'), ['Extra km (68 km × ₹15)', '₹1020']);
      // Paid: 9800 at booking + 1020 after the trip, + 170 tolls to the driver.
      expect(_row(tester, 'Total'), ['Total', '₹10990']);
      expect(find.text('₹9970'), findsNothing, reason: 'the prepayment alone (+ tolls) left the extra km out');
      expect(tester.takeException(), isNull);
    });

    testWidgets('the bill, paid at booking with a coupon: the same total as the invoice', (tester) async {
      await _openBill(tester, _roundTrip(payment: 'wallet', coupon: 500));
      expect(_row(tester, 'Coupon'), ['Coupon', '−₹500']);
      // 9300 at booking + 1020 after the trip + 170 tolls.
      expect(_row(tester, 'Total'), ['Total', '₹10490']);
      expect(tester.takeException(), isNull);
    });
  });
}
