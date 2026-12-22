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
import 'package:customer_app/screens/active_ride_screen.dart';
import 'package:customer_app/screens/hire_driver_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/ride_booking.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Stale fare quotes (review 2026-12-22, bug 1) and the outstation pick after
// the price list reloads (bug 4).
//
// /rides/book refuses a signed quote older than 20 minutes (goraadmin
// lib/quote.ts). Outstation, parcel and hire loaded their prices once: a rider
// who waited on the screen was refused with "Please refresh" — and on
// outstation only AFTER the wallet / Razorpay payment, the money went back to
// the wallet and every new Confirm repeated it.
//
// Now each quote keeps when it was asked for. Older than kQuoteMaxAge, it is
// asked again before anything is paid or booked: the same price books with the
// new token; another price is put to the rider ("₹X → ₹Y") and nothing is paid
// or booked until they say so. A kept payment's retry is re-quoted too, and a
// booking refused for an expired quote is priced again instead of a dead
// error. Coming back to the app after a while asks for the prices again.
//
// Outstation: a vehicle the reloaded list no longer offers is not kept as the
// pick, and Book Trip is off until the rider picks one.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

const _pickup = 'DLF Cyber City, Sector 24, Gurugram, Haryana 122002';
const _drop = 'Hawa Mahal Road, Badi Choupad, Jaipur, Rajasthan 302002';
const _expired = 'Fare quote rejected: Quote expired. Please refresh and try again.';

/// The clock quotes are timed on, moved by [later].
var clockNow = DateTime(2026, 12, 22, 10);
void later(Duration d) => clockNow = clockNow.add(d);

/// One server for the three screens. Every quote token carries [generation],
/// so a test can tell a new quote from the one first loaded.
class _Api {
  final requests = <http.Request>[];
  int generation = 0;
  num outstationFare = 5400;
  num parcelFare = 110;
  num hireFare = 760;
  bool offerSuv = true;
  bool outstationAvailable = true;

  /// Answers /rides/book, in turn; the last one repeats. A null answer is a
  /// request that never gets one (a dropped connection). Empty: booked.
  List<http.Response? Function()> bookAnswers = [];
  int _book = 0;

  List<http.Request> hits(String suffix) => requests.where((r) => r.url.path.endsWith(suffix)).toList();
  List<Map<String, dynamic>> get booked =>
      [for (final r in hits('/rides/book')) jsonDecode(r.body) as Map<String, dynamic>];

  /// The index of the first request to [suffix] from [from] on (-1: none).
  int at(String suffix, {int from = 0}) {
    for (var i = from; i < requests.length; i++) {
      if (requests[i].url.path.endsWith(suffix)) return i;
    }
    return -1;
  }

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/auth/user/send-otp')) fail('send-otp must never be called from tests');
        if (p.endsWith('/app-config')) return _json({'config': {'services': []}});
        if (p.endsWith('/places/reverse')) return _json({'address': _pickup});
        if (p.endsWith('/places/autocomplete')) {
          return _json({'predictions': [
            {'placeId': 'hawa', 'description': _drop, 'mainText': 'Hawa Mahal', 'secondaryText': 'Badi Choupad, Jaipur'},
          ]});
        }
        if (p.endsWith('/places/details')) return _json({'lat': 26.9239, 'lng': 75.8267, 'address': _drop});
        if (p.endsWith('/payment/config')) return _json({'razorpay': {'enabled': false}, 'walletEnabled': true});
        if (p.endsWith('/fare/estimate')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          final g = generation;
          switch (b['service']) {
            case 'outstation':
              if (!outstationAvailable) return _json({'available': false, 'message': 'Outstation not available from here'});
              final rt = b['tripType'] == 'round_trip';
              return _json({'available': true, 'oneWayKm': 268, 'oneWayMin': 310, 'vehicles': [
                {'name': 'Sedan', 'capacity': 4, 'fare': rt ? 8200 : 4600, 'etaMin': 6, 'imageUrl': '',
                  'quoteToken': 'q-Sedan-g$g', 'breakdown': {'base': rt ? 8200 : 4600, 'days': 1}},
                if (offerSuv)
                  {'name': 'SUV', 'capacity': 6, 'fare': rt ? 9800 : outstationFare, 'etaMin': 6, 'imageUrl': '',
                    'quoteToken': 'q-SUV-g$g', 'breakdown': {'base': rt ? 9800 : outstationFare, 'days': 1}},
              ]});
            case 'delivery':
              return _json({'available': true, 'distance': 12.4, 'duration': 31, 'vehicles': [
                {'name': 'Bike', 'fare': parcelFare, 'etaMin': 4, 'imageUrl': '', 'quoteToken': 'q-Bike-g$g'},
              ]});
            case 'hire_driver':
              return _json({'available': true, 'vehicles': [
                {'name': 'Cab', 'fare': hireFare, 'perHour': 140, 'etaMin': 6, 'quoteToken': 'q-Cab-g$g',
                  'breakdown': {'base': 200, 'perHour': 140, 'hours': 4, 'hourCharge': 560, 'returnCharge': 0, 'total': hireFare}},
              ]});
          }
          return _json({'available': false});
        }
        if (p.endsWith('/wallet/pay')) return _json({'success': true, 'balance': 600});
        if (p.endsWith('/rides/book')) {
          final answer = bookAnswers.isEmpty
              ? _json({'success': true, 'ride': {'id': 'r-1', 'otp': '4821'}})
              : bookAnswers[_book < bookAnswers.length ? _book : bookAnswers.length - 1]();
          _book++;
          if (answer == null) throw http.ClientException('Connection closed before full header was received', req.url);
          return answer;
        }
        if (p.endsWith('/rides/r-1')) {
          final booked = this.booked;
          final last = booked.isEmpty ? const <String, dynamic>{} : booked.last;
          return _json({'_id': 'r-1', 'service': last['service'] ?? 'outstation', 'status': 'pending', 'uiPhase': 'finding',
            'pickupAddress': _pickup, 'dropAddress': _drop, 'fare': last['fare'] ?? 0, 'paymentMode': last['paymentMode'] ?? 'cash',
            'pickupLat': 28.4950, 'pickupLng': 77.0895, 'dropLat': 26.9239, 'dropLng': 75.8267});
        }
        return _json({});
      });
}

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

void _size(WidgetTester tester, [Size s = const Size(412, 2600)]) {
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

void _gps() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled':
        return true;
      case 'checkPermission':
      case 'requestPermission':
        return 3;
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

/// The "Fare updated ₹X → ₹Y" dialog's amounts, or null when it is not open.
String? _fareChange(WidgetTester tester) {
  final f = find.byKey(const ValueKey('fare-changed-amounts'));
  return f.evaluate().isEmpty ? null : tester.widget<Text>(f).data;
}

Map<String, dynamic> _body(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

// ── Outstation ──

Finder _osSheet() => find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;

/// From the where-to form to the vehicle list, the SUV (priced [price]) picked.
Future<void> _osPickSuv(WidgetTester tester, {String price = '₹5400'}) async {
  await tester.enterText(find.byType(TextField).at(1), 'Hawa Mahal');
  await wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal'));
  await wait(tester, 400);
  await tester.tap(find.text('Confirm Location'));
  await wait(tester, 1500);
  await tester.drag(_osSheet(), const Offset(0, -600), warnIfMissed: false);
  await wait(tester, 400);
  await tester.scrollUntilVisible(find.text(price), 150, scrollable: _osSheet());
  await wait(tester, 300);
  await tester.tap(find.text(price).first);
  await wait(tester, 500);
}

/// Book Trip, then the payment [pay] (null: as it is — cash at first).
Future<void> _osOpenSheet(WidgetTester tester, {String? pay = 'Gora Wallet'}) async {
  await tester.tap(find.text('Book Trip'));
  await wait(tester, 800);
  if (pay != null) {
    await tester.tap(find.text('Cash').last);
    await wait(tester, 500);
    await tester.tap(find.text(pay));
    await wait(tester, 500);
  }
}

Future<void> _osConfirm(WidgetTester tester) async {
  await tester.tap(find.text('Confirm Booking'));
  await wait(tester, 2500);
}

PrimaryRideButton _cta(WidgetTester tester, String label) =>
    tester.widget<PrimaryRideButton>(find.widgetWithText(PrimaryRideButton, label));

// ── Parcel ──

Future<void> _parcelToBook(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).at(1), 'Hawa Mahal');
  await wait(tester, 800);
  await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal'));
  await wait(tester, 1200);
  expect(find.text('Book Bike'), findsOneWidget);
}

String _parcelFare(WidgetTester tester) => tester.widget<Text>(find.byKey(const ValueKey('parcel-fare'))).data!;

// ── Hire ──

Widget _hireScreen() {
  final start = DateTime.now().add(const Duration(days: 1));
  return HireDriverScreen(
    initialStartAt: start,
    initialEndAt: start.add(const Duration(hours: 4)),
    initialPickupAddress: 'Ratanada, Jodhpur',
    initialPickupLat: 26.27,
    initialPickupLng: 73.01,
  );
}

Future<void> _hireToConfirm(WidgetTester tester, {String price = '₹760'}) async {
  await tester.tap(find.text('Cab'));
  await wait(tester, 300);
  await tester.tap(find.text('Book Driver · $price'));
  await wait(tester, 600);
}

void main() {
  setUp(() {
    clockNow = DateTime(2026, 12, 22, 10);
    quoteClock = () => clockNow;
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    _gps();
  });
  tearDown(() => quoteClock = DateTime.now);

  group('the rules', () {
    test('a quote is asked again before the server\'s 20 minutes run out', () {
      expect(kQuoteMaxAge, greaterThan(Duration.zero));
      expect(kQuoteMaxAge, lessThan(const Duration(minutes: 20)), reason: 'goraadmin lib/quote.ts TTL_MS');
      final asked = clockNow;
      expect(quoteIsStale(asked), isFalse);
      later(kQuoteMaxAge - const Duration(seconds: 1));
      expect(quoteIsStale(asked), isFalse);
      later(const Duration(seconds: 1));
      expect(quoteIsStale(asked), isTrue);
      expect(quoteIsStale(null), isTrue, reason: 'never asked');
      expect(quoteIsStale(clockNow.add(const Duration(minutes: 5))), isTrue, reason: 'the clock went back');
    });

    test('the expired-quote refusal is told apart from every other', () {
      expect(isQuoteExpiredAnswer({'error': _expired, 'httpStatus': 400}), isTrue);
      expect(isQuoteExpiredAnswer({'error': 'Fare quote rejected: expired. Please refresh and try again.'}), isTrue);
      expect(isQuoteExpiredAnswer({'error': _expired, 'refunded': 5400, 'refundedTo': 'wallet'}), isFalse,
          reason: 'money came back with it: the rider confirms again from the start');
      expect(isQuoteExpiredAnswer({'ride': {'id': 'r'}, 'error': _expired}), isFalse);
      expect(isQuoteExpiredAnswer({'error': 'Fare quote rejected: Quote route mismatch. Please refresh and try again.'}), isFalse);
      expect(isQuoteExpiredAnswer({'error': 'Too many bookings'}), isFalse);
      expect(isQuoteExpiredAnswer(const {}), isFalse);
    });
  });

  group('outstation', () {
    testWidgets('wallet, an old quote, the same price: asked again BEFORE the payment, booked with the new token',
        (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester);
        later(const Duration(minutes: 16));
        api.generation = 1;
        final from = api.requests.length;
        await _osConfirm(tester);
        expect(_fareChange(tester), isNull, reason: 'the price did not change: nothing to ask');
        final asked = api.at('/fare/estimate', from: from), paid = api.at('/wallet/pay', from: from),
            booked = api.at('/rides/book', from: from);
        expect(asked, greaterThan(-1), reason: 'the 16-minute-old quote is asked for again');
        expect(asked < paid && paid < booked, isTrue, reason: 'quote → payment → booking');
      }, () => api.client);
      expect(_body(api.hits('/wallet/pay').single)['amount'], 5400);
      final b = api.booked.single;
      expect(b['quoteToken'], 'q-SUV-g1');
      expect(b['fare'], 5400);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('wallet, an old quote, a new price: "₹5400 → ₹5600", nothing paid or booked until confirmed again',
        (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester);
        later(const Duration(minutes: 16));
        api
          ..generation = 1
          ..outstationFare = 5600;
        await _osConfirm(tester);
        expect(_fareChange(tester), '₹5400 → ₹5600');
        expect(api.hits('/wallet/pay'), isEmpty, reason: 'never charged a price the rider has not seen');
        expect(api.hits('/rides/book'), isEmpty);

        await tester.tap(find.byKey(const ValueKey('fare-changed-cancel')));
        await wait(tester, 600);
        expect(api.hits('/wallet/pay'), isEmpty);
        expect(api.hits('/rides/book'), isEmpty);
        expect(find.text('₹5600'), findsWidgets, reason: 'the list shows the new price');
        expect(find.text('₹5400'), findsNothing);

        // Confirmed again at the price now on show: paid and booked at it.
        await _osOpenSheet(tester, pay: null);
        await _osConfirm(tester);
        expect(_fareChange(tester), isNull);
      }, () => api.client);
      expect(_body(api.hits('/wallet/pay').single)['amount'], 5600);
      final b = api.booked.single;
      expect(b['fare'], 5600);
      expect(b['quoteToken'], 'q-SUV-g1');
      await _teardown(tester);
    });

    testWidgets('wallet, a new price, Continue on "₹5400 → ₹5600": paid and booked at the new price', (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester);
        later(const Duration(minutes: 16));
        api
          ..generation = 1
          ..outstationFare = 5600;
        await _osConfirm(tester);
        expect(api.hits('/wallet/pay'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('fare-changed-continue')));
        await wait(tester, 2500);
      }, () => api.client);
      expect(_body(api.hits('/wallet/pay').single)['amount'], 5600);
      expect(api.booked.single['quoteToken'], 'q-SUV-g1');
      expect(api.booked.single['fare'], 5600);
      await _teardown(tester);
    });

    testWidgets('a quote under 15 minutes old is booked as it is (no extra estimate)', (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester);
        later(const Duration(minutes: 10));
        api.generation = 1;
        final from = api.requests.length;
        await _osConfirm(tester);
        expect(api.at('/fare/estimate', from: from), -1);
      }, () => api.client);
      expect(api.booked.single['quoteToken'], 'q-SUV-g0');
      await _teardown(tester);
    });

    testWidgets('a kept payment: its retry after 16 minutes is quoted again first — one payment, same booking id',
        (tester) async {
      _size(tester);
      final api = _Api()
        ..bookAnswers = [() => null, () => _json({'ride': {'id': 'r-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester);
        await _osConfirm(tester);
        // The booking got no answer: Cancel. The wallet debit is kept.
        expect(find.text('Could not confirm your booking'), findsOneWidget);
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
        await wait(tester, 600);
        final state = tester.state<State<OutstationScreen>>(find.byType(OutstationScreen));
        expect((state as dynamic).keptPrepayment, isNotNull);

        later(const Duration(minutes: 16));
        api.generation = 1;
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
        await wait(tester, 300);
        final from = api.requests.length;
        await _osOpenSheet(tester, pay: null);
        await _osConfirm(tester);
        final asked = api.at('/fare/estimate', from: from), booked = api.at('/rides/book', from: from);
        expect(asked, greaterThan(-1), reason: 'the kept payment is not booked on an old quote');
        expect(asked < booked, isTrue);
      }, () => api.client);
      expect(api.hits('/wallet/pay'), hasLength(1), reason: 'never a second payment for one trip');
      final books = api.booked;
      expect(books, hasLength(2));
      expect(books[0]['quoteToken'], 'q-SUV-g0');
      expect(books[1]['quoteToken'], 'q-SUV-g1');
      expect(books[1]['clientRequestId'], books[0]['clientRequestId']);
      expect(books[1]['paymentMode'], 'wallet');
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('cash, refused for an expired quote: priced again and booked at once at the same price', (tester) async {
      _size(tester);
      final api = _Api()
        ..bookAnswers = [() => _json({'error': _expired}, 400), () => _json({'ride': {'id': 'r-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester, pay: null);
        api.generation = 1;
        await _osConfirm(tester);
        expect(find.textContaining('Please refresh'), findsNothing, reason: 'no dead error');
      }, () => api.client);
      final books = api.booked;
      expect(books, hasLength(2));
      expect(books[1]['quoteToken'], 'q-SUV-g1');
      expect(books[1]['clientRequestId'], books[0]['clientRequestId']);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('cash, refused for an expired quote, the price moved: "₹5400 → ₹5600" before it is booked',
        (tester) async {
      _size(tester);
      final api = _Api()
        ..bookAnswers = [() => _json({'error': _expired}, 400), () => _json({'ride': {'id': 'r-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        await _osOpenSheet(tester, pay: null);
        api
          ..generation = 1
          ..outstationFare = 5600;
        await _osConfirm(tester);
        expect(_fareChange(tester), '₹5400 → ₹5600');
        expect(api.hits('/rides/book'), hasLength(1), reason: 'not booked at the new price yet');
        await tester.tap(find.byKey(const ValueKey('fare-changed-continue')));
        await wait(tester, 1500);
      }, () => api.client);
      expect(api.booked, hasLength(2));
      expect(api.booked[1]['fare'], 5600);
      expect(api.booked[1]['quoteToken'], 'q-SUV-g1');
      await _teardown(tester);
    });

    testWidgets('back in the app after 16 minutes: the prices are asked for again', (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        final asked = api.hits('/fare/estimate').length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 800);
        expect(api.hits('/fare/estimate'), hasLength(asked), reason: 'still fresh: nothing asked');
        later(const Duration(minutes: 16));
        api
          ..generation = 1
          ..outstationFare = 5600;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 1500);
        expect(api.hits('/fare/estimate').length, greaterThan(asked));
        expect(find.text('₹5600'), findsWidgets);
      }, () => api.client);
      await _teardown(tester);
    });

    testWidgets('bug 4: the reload no longer offers the picked SUV — the pick is dropped, Book Trip is off', (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        expect(_cta(tester, 'Book Trip').onPressed, isNotNull);

        // A stop is added: the list is priced again, without the SUV.
        api.offerSuv = false;
        await tester.ensureVisible(find.text('Add city / stop'));
        await wait(tester, 300);
        await tester.tap(find.text('Add city / stop'));
        await wait(tester, 500);
        await tester.enterText(find.byType(TextField).last, 'Hawa Mahal');
        await wait(tester, 800);
        await tester.tap(find.widgetWithText(ListTile, 'Hawa Mahal').last);
        await wait(tester, 1500);

        expect(find.text('SUV'), findsNothing, reason: 'not offered any more');
        expect(find.text('Book Trip'), findsNothing);
        expect(_cta(tester, 'Select a vehicle').onPressed, isNull, reason: 'nothing to book until a vehicle is picked');
        final state = tester.state<State<OutstationScreen>>(find.byType(OutstationScreen));
        expect((state as dynamic).selectedVehicle, isNull, reason: 'the pick is not kept');
        await tester.tap(find.text('Select a vehicle'), warnIfMissed: false);
        await wait(tester, 500);
        expect(find.text('Confirm Booking'), findsNothing);
        expect(tester.takeException(), isNull);

        // Picking another vehicle books it.
        await tester.tap(find.text('₹4600').first);
        await wait(tester, 500);
        expect(_cta(tester, 'Book Trip').onPressed, isNotNull);
      }, () => api.client);
      await _teardown(tester);
    });

    testWidgets('bug 4: "not available" on the reload empties the list and turns Book Trip off', (tester) async {
      _size(tester);
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await _osPickSuv(tester);
        expect(_cta(tester, 'Book Trip').onPressed, isNotNull);
        // Back after a while; the route is not served any more.
        later(const Duration(minutes: 16));
        api.outstationAvailable = false;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 1500);
        expect(find.text('Outstation not available from here'), findsOneWidget);
        expect(find.text('Book Trip'), findsNothing);
        expect(_cta(tester, 'Select a vehicle').onPressed, isNull);
        final state = tester.state<State<OutstationScreen>>(find.byType(OutstationScreen));
        expect((state as dynamic).selectedVehicle, isNull);
        expect(tester.takeException(), isNull);
      }, () => api.client);
      await _teardown(tester);
    });
  });

  group('parcel', () {
    testWidgets('an old quote, the same price: asked again before booking, booked with the new token', (tester) async {
      _size(tester, const Size(412, 1400));
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await wait(tester, 1200);
        await _parcelToBook(tester);
        later(const Duration(minutes: 16));
        api.generation = 1;
        final from = api.requests.length;
        await tester.tap(find.text('Book Bike'));
        await wait(tester, 1500);
        expect(_fareChange(tester), isNull);
        final asked = api.at('/fare/estimate', from: from), booked = api.at('/rides/book', from: from);
        expect(asked, greaterThan(-1));
        expect(asked < booked, isTrue);
      }, () => api.client);
      expect(api.booked.single['quoteToken'], 'q-Bike-g1');
      expect(api.booked.single['fare'], 110);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('an old quote, a new price: "₹110 → ₹125", not booked; the button shows ₹125', (tester) async {
      _size(tester, const Size(412, 1400));
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await wait(tester, 1200);
        await _parcelToBook(tester);
        expect(_parcelFare(tester), '₹110');
        later(const Duration(minutes: 16));
        api
          ..generation = 1
          ..parcelFare = 125;
        await tester.tap(find.text('Book Bike'));
        await wait(tester, 1500);
        expect(_fareChange(tester), '₹110 → ₹125');
        expect(api.hits('/rides/book'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('fare-changed-cancel')));
        await wait(tester, 600);
        expect(api.hits('/rides/book'), isEmpty);
        expect(_parcelFare(tester), '₹125', reason: 'the price on show is the new one');

        // Booked at the price now on show, with no second question.
        await tester.tap(find.text('Book Bike'));
        await wait(tester, 1500);
        expect(_fareChange(tester), isNull);
      }, () => api.client);
      expect(api.booked.single['fare'], 125);
      expect(api.booked.single['quoteToken'], 'q-Bike-g1');
      await _teardown(tester);
    });

    testWidgets('refused for an expired quote: priced again and booked at once', (tester) async {
      _size(tester, const Size(412, 1400));
      final api = _Api()
        ..bookAnswers = [() => _json({'error': _expired}, 400), () => _json({'ride': {'id': 'r-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await wait(tester, 1200);
        await _parcelToBook(tester);
        api.generation = 1;
        await tester.tap(find.text('Book Bike'));
        await wait(tester, 1500);
        expect(find.textContaining('Please refresh'), findsNothing);
      }, () => api.client);
      final books = api.booked;
      expect(books, hasLength(2));
      expect(books[0]['quoteToken'], 'q-Bike-g0');
      expect(books[1]['quoteToken'], 'q-Bike-g1');
      expect(books[1]['clientRequestId'], books[0]['clientRequestId']);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('back in the app after 16 minutes: the price is asked for again', (tester) async {
      _size(tester, const Size(412, 1400));
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen()));
        await wait(tester, 1200);
        await _parcelToBook(tester);
        final asked = api.hits('/fare/estimate').length;
        later(const Duration(minutes: 16));
        api.parcelFare = 125;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 1200);
        expect(api.hits('/fare/estimate'), hasLength(asked + 1));
        expect(_parcelFare(tester), '₹125');
      }, () => api.client);
      await _teardown(tester);
    });
  });

  group('hire', () {
    testWidgets('an old quote, the same price: asked again before booking, booked with the new token', (tester) async {
      _size(tester, const Size(412, 1800));
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
        await _hireToConfirm(tester);
        later(const Duration(minutes: 16));
        api.generation = 1;
        final from = api.requests.length;
        await tester.tap(find.text('Confirm & Find Driver'));
        await wait(tester, 1500);
        expect(_fareChange(tester), isNull);
        final asked = api.at('/fare/estimate', from: from), booked = api.at('/rides/book', from: from);
        expect(asked, greaterThan(-1));
        expect(asked < booked, isTrue);
      }, () => api.client);
      expect(api.booked.single['quoteToken'], 'q-Cab-g1');
      expect(api.booked.single['fare'], 760);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('an old quote, a new price: "₹760 → ₹800", not booked; the button shows ₹800', (tester) async {
      _size(tester, const Size(412, 1800));
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
        await _hireToConfirm(tester);
        later(const Duration(minutes: 16));
        api
          ..generation = 1
          ..hireFare = 800;
        await tester.tap(find.text('Confirm & Find Driver'));
        await wait(tester, 1500);
        expect(_fareChange(tester), '₹760 → ₹800');
        expect(api.hits('/rides/book'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('fare-changed-cancel')));
        await wait(tester, 600);
        expect(api.hits('/rides/book'), isEmpty);
        expect(find.text('Book Driver · ₹800'), findsOneWidget);

        // Confirmed again on the sheet at ₹800: booked, no second question.
        await tester.tap(find.text('Book Driver · ₹800'));
        await wait(tester, 600);
        await tester.tap(find.text('Confirm & Find Driver'));
        await wait(tester, 1500);
        expect(_fareChange(tester), isNull);
      }, () => api.client);
      expect(api.booked.single['fare'], 800);
      expect(api.booked.single['quoteToken'], 'q-Cab-g1');
      await _teardown(tester);
    });

    testWidgets('back in the app after 16 minutes: the prices are asked for again', (tester) async {
      _size(tester, const Size(412, 1800));
      final api = _Api();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
        await tester.tap(find.text('Cab'));
        await wait(tester, 300);
        final asked = api.hits('/fare/estimate').length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 600);
        expect(api.hits('/fare/estimate'), hasLength(asked), reason: 'still fresh: nothing asked');
        later(const Duration(minutes: 16));
        api.hireFare = 800;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await wait(tester, 1200);
        expect(api.hits('/fare/estimate'), hasLength(asked + 1));
        expect(find.text('Book Driver · ₹800'), findsOneWidget, reason: 'the pick is kept, at its new price');
      }, () => api.client);
      await _teardown(tester);
    });

    testWidgets('refused for an expired quote: priced again and booked at once', (tester) async {
      _size(tester, const Size(412, 1800));
      final api = _Api()
        ..bookAnswers = [() => _json({'error': _expired}, 400), () => _json({'ride': {'id': 'r-1', 'otp': '4821'}})];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
        await _hireToConfirm(tester);
        api.generation = 1;
        await tester.tap(find.text('Confirm & Find Driver'));
        await wait(tester, 1500);
        expect(find.textContaining('Please refresh'), findsNothing);
      }, () => api.client);
      final books = api.booked;
      expect(books, hasLength(2));
      expect(books[1]['quoteToken'], 'q-Cab-g1');
      expect(books[1]['clientRequestId'], books[0]['clientRequestId']);
      expect(find.byType(ActiveRideScreen), findsOneWidget);
      await _teardown(tester);
    });
  });
}
