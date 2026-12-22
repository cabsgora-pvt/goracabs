import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/history/ride_fare_lines.dart' show rtExtraKmLabel;
import 'package:gora_driver/features/ride/logic/job_settlement.dart';
import 'package:gora_driver/features/ride/logic/trip_end_check.dart';
import 'package:gora_driver/features/ride/pages/collect_fare_page.dart';
import 'package:gora_driver/features/ride/pages/invoice_page.dart';
import 'package:gora_driver/features/ride/pages/on_ride_page.dart' show confirmEarlyEndDialog;
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/providers/driver_provider.dart';

// ─────────────────────────────────────────────────────────────────────────────
// R8 (red fix 2026-12-22): an outstation round trip's extra km (server
// lib/round-trip roundTripExtra, billed by /complete) was shown only in ride
// history. Where the captain collects the money it was invisible:
//   · the cash screen asked for more than the booked fare with no reason
//   · the Ride completed screen folded it into "Ride fare"
//   · "End the ride here?" said the rider pays "the full booked fare" only
// /complete's reply has the total but not the km or the rate, so the app reads
// the settled ride (GET /rides/:id?lite=1) once — round trips only.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    }));

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _phone(WidgetTester tester, [Size size = const Size(420, 1600)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget home) => ChangeNotifierProvider<DriverProvider>(
      create: (_) => DriverProvider(),
      child: MaterialApp(theme: AppTheme.light, home: home),
    );

Widget _launcher(Future<void> Function(BuildContext) run) => Builder(
    builder: (context) => Scaffold(body: Center(child: TextButton(onPressed: () => run(context), child: const Text('go')))));

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 7));
  while (tester.takeException() != null) {}
}

RideRequestModel _ride({String tripType = 'round_trip', String service = 'outstation', String payment = 'cash', num fare = 8100}) =>
    RideRequestModel.fromJson({
      'id': 'rt-1', 'service': service, 'tripType': tripType, 'riderName': 'Rahul', 'vehicleType': 'Sedan',
      'pickupAddress': 'Ahmedabad', 'dropAddress': 'Udaipur', 'cityFrom': 'Ahmedabad', 'cityTo': 'Udaipur',
      'pickupLat': 23.02, 'pickupLng': 72.57, 'dropLat': 24.58, 'dropLng': 73.71,
      'fare': fare, 'totalFare': fare, 'paymentMode': payment, 'status': 'ongoing',
    });

/// The round trip as GET /rides/:id gives it once /complete has settled it:
/// 968 km counted, 900 included → 68 km × ₹15 = ₹1020 on top of ₹8100.
Map<String, dynamic> _settled({Map<String, dynamic> extra = const {}}) => {
      '_id': 'rt-1', 'status': 'completed', 'service': 'outstation', 'tripType': 'round_trip', 'paymentMode': 'cash',
      'fare': 8100, 'tip': 0, 'rtIncludedKm': 900, 'rtGpsKm': 968.4, 'rtExtraKm': 68, 'rtExtraKmRate': 15,
      'rtExtraKmCharge': 1020, 'totalFare': 9120, 'amountDue': 9120, 'commissionAmount': 912, 'driverEarning': 8208,
      ...extra,
    };

/// /complete's reply for that ride (lib/settlement completeRide).
Map<String, dynamic> _complete({num cash = 9120, num coupon = 0}) => {
      'success': true, 'fare': 9120, 'commissionPercent': 10, 'adminProfit': 912, 'driverEarning': 8208,
      'paymentMode': 'cash', 'paymentStatus': 'paid', 'amountDue': cash, 'couponDiscount': coupon,
      'awaitingPayment': false, 'cashToCollect': cash,
    };

List<String> _labels(List<FareLine> l) => [for (final x in l) '${x.label}=${x.amount}${x.extra ? '!' : ''}'];

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
  });

  group('the lines', () {
    test('one wording for the extra km everywhere', () {
      expect(rtExtraKmLabel(68, 15), 'Extra km (68 km × ₹15)');
      expect(rtExtraKmLabel(12, 12.5), 'Extra km (12 km × ₹12.5)');
      expect(rtExtraKmLabel(0, 15), 'Extra km');
      expect(rtExtraKmLabel(68, 0), 'Extra km');
    });

    test('the cash screen: fare + extra km = what is collected', () {
      expect(_labels(cashLinesFor(_settled(), amount: 9120, res: _complete())),
          ['Ride fare=8100', 'Extra km (68 km × ₹15)=1020!']);
    });

    test('with a coupon, tolls paid on the way, toll and parking — still adds up', () {
      final doc = _settled(extra: {'autoToll': 0, 'parkingCharge': 60, 'tip': 50, 'totalFare': 9230});
      // remaining 9120 + tip 50 + parking 60 − coupon 100 = 9130; + 250 tolls in hand.
      expect(_labels(cashLinesFor(doc, amount: 9380, res: _complete(cash: 9130, coupon: 100), tollsInHand: 250)), [
        'Ride fare=8100', 'Extra km (68 km × ₹15)=1020!', 'Tip=50', 'Parking charges=60',
        'Coupon discount=-100', 'Tolls=250',
      ]);
    });

    test('lines that would not add up to the amount are not shown at all', () {
      expect(cashLinesFor(_settled(), amount: 9500, res: _complete()), isEmpty);
    });

    test('nothing besides the fare: no breakdown', () {
      expect(cashLinesFor(_settled(extra: {'rtExtraKm': 0, 'rtExtraKmCharge': 0, 'totalFare': 8100}), amount: 8100), isEmpty);
    });

    test('Ride completed: booked fare + extra km under "Ride fare"', () {
      expect(_labels(roundTripFareLines(_settled(), fare: 9120)), ['Booked fare=8100', 'Extra km (68 km × ₹15)=1020!']);
      expect(_labels(roundTripFareLines(_settled(), fare: 9999)), ['Extra km (68 km × ₹15)=1020!'],
          reason: 'only the line that is sure when the rest does not add up');
      expect(roundTripFareLines(_settled(extra: {'rtExtraKmCharge': 0})), isEmpty);
    });
  });

  group('collecting the cash of a round trip', () {
    Future<RideCompletionArgs?> run(WidgetTester tester, RideRequestModel r, Map<String, dynamic> res,
        {num tolls = 0, required Future<void> Function() inside}) async {
      _phone(tester);
      RideCompletionArgs? out;
      await _withApi(() async {
        await tester.pumpWidget(_app(_launcher((c) async {
          out = await afterComplete(c, r, res, tollsInHand: tolls, tollCollected: tolls);
        })));
        await tester.tap(find.text('go'));
        await _pumpFor(tester, 500);
        await inside();
        if (find.byType(CollectFarePage).evaluate().isNotEmpty) {
          await tester.ensureVisible(find.text('Collect Fare'));
          await tester.tap(find.text('Collect Fare'));
          await _pumpFor(tester, 300);
        }
      });
      return out;
    }

    testWidgets('the cash screen shows the fare and the extra km above the total', (tester) async {
      _api = (r) => r.method == 'GET' && r.url.path.endsWith('/rides/rt-1') ? _json(_settled()) : null;
      final out = await run(tester, _ride(), _complete(), inside: () async {
        expect(find.byType(CollectFarePage), findsOneWidget);
        expect(find.byKey(const ValueKey('collect_breakdown')), findsOneWidget);
        expect(find.text('Ride fare'), findsOneWidget);
        expect(find.text('₹8100'), findsOneWidget);
        expect(find.text('Extra km (68 km × ₹15)'), findsOneWidget);
        expect(find.text('₹1020'), findsOneWidget);
        final total = tester.widget<Text>(find.byKey(const ValueKey('collect_total')));
        expect(total.data, '₹9120');
        // The breakdown sits above the total.
        expect(tester.getTopLeft(find.byKey(const ValueKey('collect_breakdown'))).dy,
            lessThan(tester.getTopLeft(find.byKey(const ValueKey('collect_total'))).dy));
      });
      final gets = _calls.where((r) => r.method == 'GET' && r.url.path.endsWith('/rides/rt-1')).toList();
      expect(gets, hasLength(1));
      expect(gets.single.url.queryParameters['lite'], '1');
      expect(_labels(out!.fareLines), ['Booked fare=8100', 'Extra km (68 km × ₹15)=1020!']);
      await _teardown(tester);
    });

    testWidgets('tolls paid on the way are a line of their own', (tester) async {
      _api = (r) => r.method == 'GET' && r.url.path.endsWith('/rides/rt-1') ? _json(_settled()) : null;
      await run(tester, _ride(), _complete(), tolls: 250, inside: () async {
        expect(find.text('Fare + tolls — collect from the rider'), findsOneWidget);
        expect(find.text('Tolls'), findsOneWidget);
        expect(find.text('₹250'), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const ValueKey('collect_total'))).data, '₹9370');
      });
      await _teardown(tester);
    });

    testWidgets('the settled ride cannot be read: the total alone, as before', (tester) async {
      _api = (r) => r.method == 'GET' ? _json({'error': 'Server error'}, 500) : null;
      final out = await run(tester, _ride(), _complete(), inside: () async {
        expect(find.byType(CollectFarePage), findsOneWidget);
        expect(find.byKey(const ValueKey('collect_breakdown')), findsNothing);
        expect(tester.widget<Text>(find.byKey(const ValueKey('collect_total'))).data, '₹9120');
      });
      expect(out!.fareLines, isEmpty);
      await _teardown(tester);
    });

    testWidgets('a one-way trip reads nothing more', (tester) async {
      await run(tester, _ride(tripType: 'one_way'), _complete(), inside: () async {
        expect(find.byType(CollectFarePage), findsOneWidget);
        expect(find.byKey(const ValueKey('collect_breakdown')), findsNothing);
      });
      expect(_calls.where((r) => r.method == 'GET' && r.url.path.contains('/rides/')), isEmpty,
          reason: 'no extra request on other rides');
      await _teardown(tester);
    });

    testWidgets('a city ride reads nothing more', (tester) async {
      await run(tester, _ride(service: 'taxi', tripType: 'one_way', fare: 120),
          {'success': true, 'paymentMode': 'cash', 'cashToCollect': 120, 'fare': 120}, inside: () async {
        expect(find.byType(CollectFarePage), findsOneWidget);
        expect(find.byKey(const ValueKey('collect_breakdown')), findsNothing);
      });
      expect(_calls.where((r) => r.method == 'GET' && r.url.path.contains('/rides/')), isEmpty,
          reason: 'no extra request on other rides');
      await _teardown(tester);
    });

    testWidgets('an online round trip: no cash screen, the invoice still has the extra km', (tester) async {
      _api = (r) => r.method == 'GET' && r.url.path.endsWith('/rides/rt-1')
          ? _json(_settled(extra: {'paymentMode': 'online'}))
          : null;
      final out = await run(tester, _ride(payment: 'online'),
          {..._complete(), 'paymentMode': 'online', 'paymentStatus': 'paid', 'awaitingPayment': false}..remove('cashToCollect'),
          inside: () async => expect(find.byType(CollectFarePage), findsNothing));
      expect(_labels(out!.fareLines), ['Booked fare=8100', 'Extra km (68 km × ₹15)=1020!']);
      await _teardown(tester);
    });

    testWidgets('the first reply was lost: the settled ride gives the lines and what it billed', (tester) async {
      _phone(tester);
      _api = (r) {
        if (r.url.path.endsWith('/complete')) return _json({'error': 'Already completed'}, 400);
        if (r.method == 'GET' && r.url.path.endsWith('/rides/rt-1')) return _json(_settled());
        return null;
      };
      RideCompletionArgs? out;
      await _withApi(() async {
        await tester.pumpWidget(_app(_launcher((c) async => out = await settleForInvoice(c, _ride()))));
        await tester.tap(find.text('go'));
        await _pumpFor(tester, 500);
        expect(find.byKey(const ValueKey('collect_breakdown')), findsOneWidget);
        expect(find.text('Extra km (68 km × ₹15)'), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const ValueKey('collect_total'))).data, '₹9120');
        await tester.ensureVisible(find.text('Collect Fare'));
        await tester.tap(find.text('Collect Fare'));
        await _pumpFor(tester, 300);
      });
      expect(out!.fare, 9120, reason: 'what it billed (totalFare), not the booked 8100');
      expect(_labels(out!.fareLines), ['Booked fare=8100', 'Extra km (68 km × ₹15)=1020!']);
      await _teardown(tester);
    });
  });

  group('Ride completed', () {
    testWidgets('extra km is its own line under the ride fare', (tester) async {
      _phone(tester);
      final args = RideCompletionArgs(_ride(), driverEarning: 8208, adminProfit: 912, fare: 9120, paymentMode: 'cash',
          fareLines: roundTripFareLines(_settled(), fare: 9120));
      await tester.pumpWidget(ChangeNotifierProvider<DriverProvider>(
        create: (_) => DriverProvider(),
        child: MaterialApp(
          theme: AppTheme.light,
          onGenerateRoute: (_) => MaterialPageRoute(settings: RouteSettings(arguments: args), builder: (_) => const InvoicePage()),
        ),
      ));
      await tester.pump();
      expect(find.text('Ride fare'), findsOneWidget);
      expect(find.text('₹9120'), findsOneWidget);
      expect(find.text('Booked fare'), findsOneWidget);
      expect(find.text('₹8100'), findsOneWidget);
      expect(find.text('Extra km (68 km × ₹15)'), findsOneWidget);
      expect(find.text('₹1020'), findsOneWidget);
      await _teardown(tester);
    });
  });

  group('"End the ride here?"', () {
    test('a round trip says extra km may be added; a one-way trip is unchanged', () {
      final round = earlyEndText(_ride(), 42.4);
      expect(round, contains('about 42 km from the start point'));
      expect(round, contains('full booked fare of ₹8100, plus extra km if the ride went over the km the fare covers'));
      expect(earlyEndText(_ride(tripType: 'one_way'), 42.4),
          'You are about 42 km from the drop. The rider is charged the full booked fare of ₹8100. End here only if the rider asked to stop.');
    });

    testWidgets('the dialog shows it', (tester) async {
      _phone(tester);
      bool? ended;
      await tester.pumpWidget(_app(_launcher((c) async => ended = await confirmEarlyEndDialog(c, _ride(), 42.4))));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('early_end_dialog')), findsOneWidget);
      expect(find.textContaining('plus extra km if the ride went over the km the fare covers'), findsOneWidget);
      await tester.tap(find.text('End here'));
      await tester.pumpAndSettle();
      expect(ended, isTrue);
    });
  });

  group('Hindi', () {
    const lines = [
      'You are about {km} km from the start point. The rider is charged the full booked fare of ₹{fare}, plus extra km if the ride went over the km the fare covers. End here only if the rider asked to stop.',
      'Toll charges', 'Parking charges', 'Coupon discount', 'Already paid', 'Tolls', 'Total', 'Ride fare', 'Booked fare',
      'Extra km ({km} km × ₹{rate})',
    ];

    test('every line has Hindi, and none says "trip"', () {
      for (final l in lines) {
        expect(hiStrings[l], isNotNull, reason: l);
        expect(hiStrings[l]!.contains('ट्रिप') || hiStrings[l]!.contains('यात्रा'), isFalse, reason: l);
        expect(RegExp(r'\btrips?\b', caseSensitive: false).hasMatch(l), isFalse, reason: l);
      }
    });

    testWidgets('the cash screen in Hindi at 320 px: no overflow', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      _phone(tester, const Size(320, 900));
      await tester.pumpWidget(_app(CollectFarePage(amount: 9370, lines: [
        const FareLine('राइड किराया', 8100),
        FareLine(rtExtraKmLabel(68, 15), 1020, extra: true),
        const FareLine('कूपन छूट', -100),
        const FareLine('टोल', 350),
      ])));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('ज़्यादा km (68 km × ₹15)'), findsOneWidget);
      expect(find.text('- ₹100'), findsOneWidget);
      await _teardown(tester);
    });
  });
}
