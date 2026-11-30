import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/hire_driver_booking_details_screen.dart';
import 'package:customer_app/screens/hire_driver_screen.dart';
import 'package:customer_app/screens/invoice_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/parcel_booking_screen.dart';
import 'package:customer_app/screens/ride_history_screen.dart';
import 'package:customer_app/screens/trip_detail_screen.dart';
import 'package:customer_app/screens/wallet_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/invoice_pdf.dart';
import 'package:customer_app/utils/receipt.dart';
import 'package:customer_app/utils/tax_invoice.dart';
import 'package:customer_app/widgets/hire_extras.dart';
import 'package:customer_app/widgets/ride_service_panels.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Hire a Driver extras, the surge reason and the new wallet rows.
//
//  A  Booking a hire lists the zone's extra charges (vehicles[].extras) under
//     the selected vehicle's fare and in the confirm sheet — only those above
//     ₹0, nothing at all when none are set.
//  B  A finished hire's night / food / overnight charges are on the bill, the
//     invoice (inside the hire fare line and inside GST) and the trip summary,
//     and every one of them adds up to the total; the summary also lists the
//     rates the hire was booked with (ride.hireRates).
//  C  The estimate's surge.reason rides on the "High demand" chip.
//  D  Wallet rows: 'cancellation_fee' → "Cancellation fee", 'referral' →
//     "Referral reward" (the row's note first).
//
// Every call goes to a MockClient; send-otp is never requested.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// Canned server for these screens.
class HireFakeApi {
  Map<String, dynamic> estimate = const {};
  List<Map<String, dynamic>> rides = const [];
  Map<String, dynamic>? ride;
  Map<String, dynamic> wallet = const {};
  final requests = <http.Request>[];

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/auth/user/send-otp')) fail('send-otp must never be called from tests');
        if (p.endsWith('/fare/estimate')) return _json(estimate);
        if (p.endsWith('/rides/user')) return _json({'rides': rides, 'hasMore': false});
        if (p.endsWith('/wallet')) return _json(wallet);
        if (p.contains('/rides/') && ride != null && p.endsWith('/rides/${ride!['_id']}')) return _json(ride!);
        if (p.contains('/rides/r-')) return _json({'error': 'Server error'}, 500);
        if (p.endsWith('/places/reverse')) return _json({'address': 'Ratanada, Jodhpur'});
        if (p.endsWith('/places/autocomplete')) {
          return _json({'predictions': [
            {'placeId': 'sard', 'description': 'Sardarpura, Jodhpur', 'mainText': 'Sardarpura', 'secondaryText': 'Jodhpur'},
          ]});
        }
        if (p.endsWith('/places/details')) return _json({'lat': 26.2800, 'lng': 73.0200, 'address': 'Sardarpura, Jodhpur'});
        return _json({});
      });
}

late HireFakeApi server;

Widget _app(Widget home, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme, home: home),
    );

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

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await wait(tester, 1000);
  while (tester.takeException() != null) {}
}

/// The texts in the same Row as [label] (its value on a bill line).
List<String> _rowTexts(WidgetTester tester, String label) {
  final row = find.ancestor(of: find.text(label), matching: find.byType(Row)).first;
  return tester.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text))).map((t) => t.data ?? '').toList();
}

/// A hire estimate: Cab with the zone's extras (overnight not set), SUV in a
/// zone setup with none.
Map<String, dynamic> _hireEstimate({Map<String, dynamic>? surge}) => {
      'available': true,
      'surge': surge,
      'vehicles': [
        {
          'name': 'Cab', 'fare': 760, 'perHour': 140, 'etaMin': 6, 'quoteToken': 'q-Cab',
          if (surge != null) 'surgeMultiplier': surge['multiplier'],
          'breakdown': {'base': 200, 'perHour': 140, 'hours': 4, 'hourCharge': 560, 'returnCharge': 0, 'total': 760},
          'extras': {'nightCharge': 150, 'overtimePerHour': 120, 'foodPerDay': 200, 'overnightCharge': 0},
        },
        {
          'name': 'SUV', 'fare': 900, 'perHour': 175, 'etaMin': 9, 'quoteToken': 'q-SUV',
          'breakdown': {'base': 200, 'perHour': 175, 'hours': 4, 'hourCharge': 700, 'returnCharge': 0, 'total': 900},
          'extras': {'nightCharge': 0, 'overtimePerHour': 0, 'foodPerDay': 0, 'overnightCharge': 0},
        },
      ],
    };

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

/// A finished hire as GET /rides/user and GET /rides/:id send it: booked at
/// ₹1000, ran 2 h over (₹240) through the night, past midnight, 10+ hours.
Map<String, dynamic> _finishedHire({String id = 'r-hire1', Map<String, dynamic> extra = const {}}) => {
      '_id': id, 'service': 'hire_driver', 'status': 'completed', 'vehicleType': 'Cab',
      'pickupAddress': 'Ratanada, Jodhpur', 'dropAddress': 'Mandore, Jodhpur',
      'pickupLat': 26.27, 'pickupLng': 73.01,
      'fare': 1000, 'hirePerHour': 120, 'hireTotalHours': 8, 'hireActualHours': 9.4, 'transmission': 'manual',
      'hireStartAt': '2026-11-28T14:30:00.000Z', 'hireEndAt': '2026-11-28T22:30:00.000Z',
      'hireRates': {'nightCharge': 150, 'overtimePerHour': 120, 'foodPerDay': 200, 'overnightCharge': 300},
      'hireExtraHours': 2, 'hireExtraCharge': 240,
      'hireNightCharge': 150, 'hireFoodCharge': 200, 'hireOvernightCharge': 300,
      'hireFinalFare': 1890, 'tip': 50, 'totalFare': 1940,
      'couponCode': 'HIRE90', 'couponDiscount': 90,
      'paymentMode': 'cash', 'paymentStatus': 'paid',
      'createdAt': '2026-11-27T10:00:00.000Z', 'completedAt': '2026-11-29T00:15:00.000Z',
      ...extra,
    };

void main() {
  setUp(() {
    server = HireFakeApi();
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
  });

  // ── A · Hire booking: the zone's extra charges ───────────────────────────
  group('A · hire booking lists the extra charges', () {
    test('only the charges above ₹0, in the rider\'s words', () {
      final r = HireRates.from({'nightCharge': 150, 'overtimePerHour': 120, 'foodPerDay': 200, 'overnightCharge': 300});
      expect(r.lines.map((l) => l.$2).toList(), [
        'Night (10 PM – 6 AM): ₹150 once',
        'Extra hours: ₹120 per hour',
        'Food allowance: ₹200 per day (8+ hours)',
        'Overnight stay: ₹300 per night',
      ]);
      expect(HireRates.from({'nightCharge': 0, 'overtimePerHour': 37.5, 'foodPerDay': null}).lines.map((l) => l.$2),
          ['Extra hours: ₹37.5 per hour']);
      for (final none in <Object?>[null, 'x', const {}, {'nightCharge': 0, 'overtimePerHour': 0, 'foodPerDay': 0, 'overnightCharge': 0},
          {'nightCharge': -50, 'foodPerDay': 'free', 'overnightCharge': double.nan}]) {
        expect(HireRates.from(none).isEmpty, isTrue, reason: '$none');
        expect(HireRates.from(none).lines, isEmpty, reason: '$none');
      }
    });

    testWidgets('under the selected vehicle\'s fare and in the confirm sheet; none where the zone sets none (320 px)', (tester) async {
      _size(tester, const Size(320, 1800));
      server.estimate = _hireEstimate();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
        expect(find.text('Cab'), findsOneWidget);
        // Nothing until a vehicle is chosen (the list stays a list).
        expect(find.byKey(const ValueKey('hire-extras')), findsNothing);

        await tester.tap(find.text('Cab'));
        await wait(tester, 300);
        final block = find.byKey(const ValueKey('hire-extras'));
        expect(block, findsOneWidget);
        expect(find.ancestor(of: block, matching: find.byType(VehicleOptionRow)), findsOneWidget, reason: 'inside the Cab row');
        for (final t in ['Extra charges', 'Night (10 PM – 6 AM): ₹150 once', 'Extra hours: ₹120 per hour',
            'Food allowance: ₹200 per day (8+ hours)']) {
          expect(find.descendant(of: block, matching: find.text(t)), findsOneWidget, reason: t);
        }
        expect(find.textContaining('Overnight stay'), findsNothing, reason: '₹0 there: not charged, not listed');
        // The fare breakdown is still there, above it.
        expect(find.text('Driver time (4 hr × ₹140)'), findsOneWidget);

        await tester.tap(find.text('Book Driver · ₹760'));
        await wait(tester, 600);
        final sheet = find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(find.descendant(of: sheet, matching: find.byKey(const ValueKey('hire-extras'))), findsOneWidget);
        expect(find.descendant(of: sheet, matching: find.text('Night (10 PM – 6 AM): ₹150 once')), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'nothing overflows at 320 px');
        Navigator.of(tester.element(sheet)).pop();
        await wait(tester, 600);

        // A vehicle whose zone sets no extras: no block, not even a heading.
        await tester.tap(find.text('SUV'));
        await wait(tester, 300);
        expect(find.byKey(const ValueKey('hire-extras')), findsNothing);
        expect(find.text('Extra charges'), findsNothing);
      }, () => server.client);
      expect(tester.takeException(), isNull);
      await _teardown(tester);
    });

    testWidgets('an older server (no extras on the vehicle): nothing new', (tester) async {
      _size(tester, const Size(392, 1600));
      final est = _hireEstimate();
      for (final v in est['vehicles'] as List) {
        (v as Map).remove('extras');
      }
      server.estimate = est;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
        await tester.tap(find.text('Cab'));
        await wait(tester, 300);
      }, () => server.client);
      expect(find.text('Driver time (4 hr × ₹140)'), findsOneWidget);
      expect(find.byKey(const ValueKey('hire-extras')), findsNothing);
      await _teardown(tester);
    });

    testWidgets('reads on the dark theme', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(body: HireExtrasBlock(HireRates.from({'nightCharge': 150}))),
      ));
      final line = tester.widget<Text>(find.text('Night (10 PM – 6 AM): ₹150 once'));
      expect(line.style!.color!.computeLuminance(), greaterThan(0.4), reason: 'light text on the dark page');
      final head = tester.widget<Text>(find.text('Extra charges'));
      expect(head.style!.color!.computeLuminance(), greaterThan(0.4));
    });
  });

  // ── B · The finished hire's bill, invoice and summary ────────────────────
  group('B · night / food / overnight on the bill, the invoice and the summary', () {
    Future<void> openBill(WidgetTester tester, Map<String, dynamic> ride, {bool dark = false}) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        home: Builder(builder: (c) => Scaffold(body: Center(child: ElevatedButton(
          onPressed: () => showRideBill(c, ride), child: const Text('open'))))),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('the hire bill: next to overtime, adding up to the total', (tester) async {
      _size(tester, const Size(320, 900));
      // What the rider owes: ₹1890 hire − ₹90 coupon (the tip is the driver's, not on this bill).
      await openBill(tester, _finishedHire(extra: {'amountDue': 1800, 'tip': 0, 'totalFare': 1890}));
      expect(find.text('Hire Bill'), findsOneWidget);
      expect(_rowTexts(tester, 'Base fare'), ['Base fare', '₹1000']);
      expect(_rowTexts(tester, 'Overtime (2 hr)'), ['Overtime (2 hr)', '₹240']);
      expect(_rowTexts(tester, 'Night charge'), ['Night charge', '₹150']);
      expect(_rowTexts(tester, 'Food allowance'), ['Food allowance', '₹200']);
      expect(_rowTexts(tester, 'Overnight stay'), ['Overnight stay', '₹300']);
      expect(_rowTexts(tester, 'Coupon'), ['Coupon', '−₹90']);
      expect(_rowTexts(tester, 'Total'), ['Total', '₹1800']);
      expect(1000 + 240 + 150 + 200 + 300 - 90, 1800, reason: 'the lines add up to the total');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a hire without them (an older ride) shows no new lines', (tester) async {
      final old = _finishedHire(extra: {'amountDue': 1150, 'hireFinalFare': 1240, 'tip': 0, 'totalFare': 1240});
      for (final k in ['hireRates', 'hireNightCharge', 'hireFoodCharge', 'hireOvernightCharge']) {
        old.remove(k);
      }
      await openBill(tester, old);
      expect(find.text('Overtime (2 hr)'), findsOneWidget);
      for (final t in ['Night charge', 'Food allowance', 'Overnight stay']) {
        expect(find.text(t), findsNothing, reason: t);
      }
      // ₹0 rows are not printed either.
      await openBill(tester, {..._finishedHire(), 'hireNightCharge': 0, 'hireFoodCharge': 0, 'hireOvernightCharge': 0});
      for (final t in ['Night charge', 'Food allowance', 'Overnight stay']) {
        expect(find.text(t), findsNothing, reason: t);
      }
    });

    testWidgets('dark bill: the new rows read light', (tester) async {
      await openBill(tester, _finishedHire(extra: {'amountDue': 1800}), dark: true);
      final t = tester.widget<Text>(find.text('Food allowance'));
      final color = t.style?.color ?? DefaultTextStyle.of(tester.element(find.text('Food allowance'))).style.color;
      expect(color!.computeLuminance(), greaterThan(0.4));
    });

    /// Opens the invoice for [row] and taps Download PDF; the TaxInvoice it hands over.
    Future<TaxInvoice> invoiceFor(WidgetTester tester, Map<String, dynamic> row) async {
      _size(tester, const Size(390, 1400));
      final made = <TaxInvoice>[];
      final old = InvoicePdf.download;
      addTearDown(() => InvoicePdf.download = old);
      InvoicePdf.download = (inv) async => made.add(inv);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(InvoiceScreen(ride: row)));
        await wait(tester, 600);
        await tester.tap(find.byKey(const ValueKey('invoice-download-pdf')));
        await wait(tester, 600);
      }, () => server.client);
      expect(made, hasLength(1));
      return made.single;
    }

    void expectHireInvoice(TaxInvoice inv) {
      expect(inv.lines.map((l) => l.toString()).toList(), [
        'Hire Driver (Cab): 1890',
        'incl. extra hours: 240',
        'incl. night charge: 150',
        'incl. food allowance: 200',
        'incl. overnight stay: 300',
        'Tip: 50',
        'Coupon (HIRE90): -90',
      ]);
      // The included parts are inside the hire fare line: never added twice.
      final charged = inv.lines.where((l) => l.kind == InvoiceLineKind.charge).fold<int>(0, (a, l) => a + l.amount);
      final off = inv.lines.where((l) => l.kind == InvoiceLineKind.discount).fold<int>(0, (a, l) => a + l.amount);
      expect(charged - off, inv.invoiceTotal);
      expect(inv.invoiceTotal, 1850);
      final parts = inv.lines.where((l) => l.kind == InvoiceLineKind.included).fold<int>(0, (a, l) => a + l.amount);
      expect(1890 - parts, 1000, reason: 'the hire fare less its extras is the booked fare');
      // Inside GST like the rest of the fare: only the tip is outside it.
      expect((inv.outsideGst, inv.gstBase), (50, 1800));
    }

    testWidgets('invoice: inside the hire fare line, inside GST', (tester) async {
      final full = _finishedHire();
      server.ride = full;
      final inv = await invoiceFor(tester, {'id': full['_id'], 'service': 'hire_driver', 'total': 1940});
      expectHireInvoice(inv);
      // The screen shows the same lines.
      for (final t in ['incl. night charge', 'incl. food allowance', 'incl. overnight stay']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.text('₹1850'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('invoice from the Your trips row alone (GET /rides/:id failed): the same lines', (tester) async {
      _size(tester, const Size(390, 1400));
      server.rides = [_finishedHire()];
      // Your trips → the hire's Invoice button: the row as Your trips built it.
      final made = <TaxInvoice>[];
      final old = InvoicePdf.download;
      addTearDown(() => InvoicePdf.download = old);
      InvoicePdf.download = (inv) async => made.add(inv);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RideHistoryScreen()));
        await wait(tester, 800);
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('trip-r-hire1')), matching: find.text('Invoice')));
        await wait(tester, 800);
        expect(find.byType(InvoiceScreen), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('invoice-download-pdf')));
        await wait(tester, 600);
      }, () => server.client);
      expect(server.requests.any((r) => r.url.path.endsWith('/rides/r-hire1')), isTrue, reason: 'it tried, and got a 500');
      expectHireInvoice(made.single);
      await _teardown(tester);
    });

    test('the summary\'s bill lines add up to the trip total', () {
      List<String> shown(List lines) => [for (final l in lines) '$l'];
      // As Your trips builds the row (baseFare, total, the hire fields).
      Map<String, dynamic> row(Map<String, dynamic> extra) => {
            'service': 'hire_driver', 'status': 'Completed', 'baseFare': 1000, 'total': 1940, 'tip': 50,
            'hireFinalFare': 1890, 'hireExtraCharge': 240, 'hireNightCharge': 150, 'hireFoodCharge': 200,
            'hireOvernightCharge': 300, 'couponDiscount': 90, 'couponCode': 'HIRE90', ...extra,
          };
      final full = row({});
      expect(shown(hireChargeLines(full)), [
        'Base fare: 1000', 'Extra hours: 240', 'Night charge: 150', 'Food allowance: 200', 'Overnight stay: 300',
        'Tip: 50', 'Coupon: -90',
      ]);
      expect(hireChargeLines(full).fold<num>(0, (a, l) => a + l.amount), TripReceipt.from(full).total);
      // Only the extras it was charged.
      expect(shown(hireChargeLines(row({'hireExtraCharge': 0, 'hireFoodCharge': 0, 'hireOvernightCharge': 0,
          'hireFinalFare': 1150, 'total': 1150, 'tip': 0, 'couponDiscount': 0}))), ['Base fare: 1000', 'Night charge: 150']);
      // A part the record does not explain is shown, never hidden.
      final odd = row({'total': 1960});
      final lines = hireChargeLines(odd);
      expect(lines.last.toString(), 'Other charges: 20');
      expect(lines.fold<num>(0, (a, l) => a + l.amount), TripReceipt.from(odd).total);
      // Nothing beyond the fare (or an older ride): no bill block at all.
      expect(hireChargeLines(row({'hireExtraCharge': 0, 'hireNightCharge': 0, 'hireFoodCharge': 0, 'hireOvernightCharge': 0})), isEmpty);
      expect(hireChargeLines({'service': 'hire_driver', 'status': 'Completed', 'baseFare': 600, 'total': 600}), isEmpty);
      expect(hireChargeLines(row({'status': 'Cancelled'})), isEmpty);
    });

    testWidgets('Your trips → a finished hire: its bill and the rates it was booked with (320 px)', (tester) async {
      _size(tester, const Size(320, 2600));
      server.rides = [_finishedHire()];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RideHistoryScreen()));
        await wait(tester, 800);
        await tester.tap(find.byKey(const ValueKey('trip-r-hire1')));
        await wait(tester, 800);
      }, () => server.client);
      expect(find.byType(HireDriverBookingDetailsScreen), findsOneWidget);
      // ₹1000 + 240 + 150 + 200 + 300 + ₹50 tip − ₹90 coupon = ₹1850.
      expect(_rowTexts(tester, 'Base fare'), ['Base fare', '₹1000']);
      expect(_rowTexts(tester, 'Extra hours'), ['Extra hours', '₹240']);
      expect(_rowTexts(tester, 'Night charge'), ['Night charge', '₹150']);
      expect(_rowTexts(tester, 'Food allowance'), ['Food allowance', '₹200']);
      expect(_rowTexts(tester, 'Overnight stay'), ['Overnight stay', '₹300']);
      expect(_rowTexts(tester, 'Tip'), ['Tip', '₹50']);
      expect(_rowTexts(tester, 'Coupon'), ['Coupon', '−₹90']);
      expect(find.text('₹1850'), findsWidgets);
      expect(find.text('Approximate Price'), findsNothing, reason: 'a billed hire shows its total');
      // The booked rates.
      final rates = find.byKey(const ValueKey('hire-extras'));
      expect(rates, findsOneWidget);
      expect(find.descendant(of: rates, matching: find.text('Extra charges that apply')), findsOneWidget);
      for (final t in ['Night (10 PM – 6 AM): ₹150 once', 'Extra hours: ₹120 per hour',
          'Food allowance: ₹200 per day (8+ hours)', 'Overnight stay: ₹300 per night']) {
        expect(find.descendant(of: rates, matching: find.text(t)), findsOneWidget, reason: t);
      }
      expect(tester.takeException(), isNull, reason: 'nothing overflows at 320 px');
      await _teardown(tester);
    });

    testWidgets('Your trips → hire: the driver\'s own car is never shown as "Your Vehicle Details"', (tester) async {
      _size(tester, const Size(320, 2600));
      server.rides = [_finishedHire(extra: {
        'driver': {'name': 'Ravi Kumar', 'vehicleModel': 'Maruti Swift Dzire', 'vehicleNumber': 'RJ14CA2231'},
      })];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RideHistoryScreen()));
        await wait(tester, 800);
        await tester.tap(find.byKey(const ValueKey('trip-r-hire1')));
        await wait(tester, 800);
      }, () => server.client);
      expect(find.byType(HireDriverBookingDetailsScreen), findsOneWidget);
      expect(find.text('Your Vehicle Details'), findsNothing, reason: 'a hire uses the rider\'s car, not the driver\'s');
      expect(find.textContaining('RJ14CA2231'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('an older hire (no rates, no extras): the summary as before', (tester) async {
      _size(tester, const Size(392, 2400));
      final old = _finishedHire(extra: {'hireExtraCharge': 0, 'hireExtraHours': 0, 'hireFinalFare': 1000, 'tip': 0,
          'totalFare': 1000, 'couponDiscount': 0, 'couponCode': ''});
      for (final k in ['hireRates', 'hireNightCharge', 'hireFoodCharge', 'hireOvernightCharge']) {
        old.remove(k);
      }
      server.rides = [old];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RideHistoryScreen()));
        await wait(tester, 800);
        await tester.tap(find.byKey(const ValueKey('trip-r-hire1')));
        await wait(tester, 800);
      }, () => server.client);
      expect(find.byType(HireDriverBookingDetailsScreen), findsOneWidget);
      expect(find.text('Approximate Price'), findsWidgets);
      expect(find.byKey(const ValueKey('hire-extras')), findsNothing);
      for (final t in ['Night charge', 'Food allowance', 'Overnight stay', 'Extra charges that apply']) {
        expect(find.text(t), findsNothing, reason: t);
      }
      await _teardown(tester);
    });

    testWidgets('trip details (hire): the charged extras sit between the fare and the total', (tester) async {
      _size(tester, const Size(360, 2200));
      final row = {
        'id': 'r-hire1', 'service': 'hire_driver', 'status': 'Completed', 'rawStatus': 'completed',
        'from': 'Ratanada', 'to': 'Mandore', 'date': '27/11/2026, 15:30', 'driver': 'Ramesh', 'vehicle': 'Cab',
        'baseFare': 1000, 'tip': 0, 'total': 1890, 'hireFinalFare': 1890, 'paymentMode': 'cash', 'paymentStatus': 'paid',
        'hireTotalHours': 8, 'hirePerHour': 120, 'transmission': 'manual',
        'hireExtraCharge': 240, 'hireNightCharge': 150, 'hireFoodCharge': 200, 'hireOvernightCharge': 300,
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(TripDetailScreen(ride: row)));
        await wait(tester, 600);
      }, () => server.client);
      expect(_rowTexts(tester, 'Extra hours'), contains('₹240'));
      expect(_rowTexts(tester, 'Night charge'), contains('₹150'));
      expect(_rowTexts(tester, 'Food allowance'), contains('₹200'));
      expect(_rowTexts(tester, 'Overnight stay'), contains('₹300'));
      expect(find.text('₹1890'), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ── C · The surge reason ─────────────────────────────────────────────────
  group('C · surge reason on the chip', () {
    test('the label and the estimate\'s reason', () {
      expect(surgeLabel(1.5, reason: 'Evening peak'), 'High demand · 1.5× · Evening peak');
      expect(surgeLabel(1.5, reason: '  Rain '), 'High demand · 1.5× · Rain');
      expect(surgeLabel(1.5, reason: ''), 'High demand · 1.5×');
      expect(surgeLabel(1.5), 'High demand · 1.5×');
      expect(surgeLabel(1, reason: 'Rain'), isNull, reason: 'no surge, no chip, whatever the reason');
      expect(surgeReasonOf({'surge': {'multiplier': 1.5, 'reason': 'Evening peak'}}), 'Evening peak');
      for (final none in <Map?>[null, {}, {'surge': null}, {'surge': {'multiplier': 1.5, 'reason': ''}},
          {'surge': {'multiplier': 1.5}}, {'surge': {'reason': 3}}]) {
        expect(surgeReasonOf(none), '', reason: '$none');
      }
    });

    testWidgets('hire: "High demand · 1.5× · Evening peak" on the surged vehicle only', (tester) async {
      // The test font draws every glyph 1 em wide (far wider than Roboto), so
      // "the whole reason shows" is checked on a wider screen; 320 px below.
      _size(tester, const Size(600, 1600));
      server.estimate = _hireEstimate(surge: {'multiplier': 1.5, 'reason': 'Evening peak'});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
      }, () => server.client);
      final label = find.text('High demand · 1.5× · Evening peak');
      expect(label, findsOneWidget);
      expect(tester.widget<VehicleOptionRow>(find.ancestor(of: label, matching: find.byType(VehicleOptionRow))).name, 'Cab');
      expect(tester.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse, reason: 'the whole reason shows');
      await _teardown(tester);
    });

    testWidgets('a reason that does not fit goes onto a second line, whole', (tester) async {
      // 29 px of chip chrome + 250 px for the text: the plain label fits on
      // one line, the label with its reason needs two.
      Future<Size> chip(String label) async {
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(body: Center(child: SizedBox(width: 279, child: Align(
              alignment: Alignment.centerLeft, child: SurgeChip(label))))),
        ));
        expect(tester.renderObject<RenderParagraph>(find.text(label)).didExceedMaxLines, isFalse, reason: label);
        return tester.getSize(find.byType(SurgeChip));
      }
      final plain = await chip(surgeLabel(1.5)!);
      final withReason = await chip(surgeLabel(1.5, reason: 'Rain')!);
      expect(withReason.height, greaterThan(plain.height), reason: 'wrapped onto a second line');
      expect(tester.takeException(), isNull);
    });

    testWidgets('parcel: the reason on the surged vehicle', (tester) async {
      _size(tester, const Size(600, 1800));
      server.estimate = {
        'available': true, 'distance': 4.2, 'duration': 14,
        'surge': {'multiplier': 1.2, 'reason': 'Rain'},
        'vehicles': [
          {'name': 'Bike', 'fare': 84, 'etaMin': 4, 'quoteToken': 'p1', 'surgeMultiplier': 1.2},
          {'name': 'Tempo', 'fare': 300, 'etaMin': 9, 'quoteToken': 'p2', 'surgeMultiplier': 1},
        ],
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const ParcelBookingScreen(
            initialPickupAddress: 'Ratanada, Jodhpur', initialPickupLat: 26.27, initialPickupLng: 73.01)));
        await wait(tester, 800);
        // The vehicles are priced once there is a drop.
        await tester.enterText(find.byType(TextField).at(1), 'Sard');
        await wait(tester, 800);
        await tester.tap(find.widgetWithText(ListTile, 'Sardarpura'));
        await wait(tester, 1000);
      }, () => server.client);
      final label = find.text('High demand · 1.2× · Rain', skipOffstage: false);
      expect(label, findsOneWidget);
      expect(tester.widget<VehicleOptionRow>(find.ancestor(of: label, matching: find.byType(VehicleOptionRow))).name, 'Bike');
      await _teardown(tester);
    });

    testWidgets('intercity: the reason of the trip type on show', (tester) async {
      _size(tester, const Size(600, 1800));
      final cab = {
        'name': 'Cab', 'capacity': 4, 'fare': 3430, 'etaMin': 6, 'imageUrl': '', 'quoteToken': 'q-cab',
        'surgeMultiplier': 1.4,
        'breakdown': {'totalKm': 220, 'base': 300, 'perKm': 14, 'kmCharge': 3130, 'total': 3430},
      };
      final asked = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/fare/estimate')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          asked.add(b);
          final round = jsonEncode(b).contains('round_trip');
          return _json({
            'available': true, 'oneWayKm': 220, 'oneWayMin': 241,
            'surge': {'multiplier': 1.4, 'reason': round ? 'Weekend' : 'Festival rush'},
            'vehicles': [cab],
          });
        }
        return server.client.send(req).then(http.Response.fromStream);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const OutstationScreen(
            initialTo: 'Jaipur, Rajasthan', initialToLat: 26.9124, initialToLng: 75.7873,
            initialPickupAddress: 'Ratanada, Jodhpur', initialPickupLat: 26.27, initialPickupLng: 73.01)));
        await wait(tester, 1500);
        await tester.tap(find.text('Confirm Location'));
        await wait(tester, 1500);
      }, () => client);
      expect(asked.any((b) => jsonEncode(b).contains('round_trip')), isTrue, reason: 'both trip types are priced');
      expect(find.text('High demand · 1.4× · Festival rush', skipOffstage: false), findsOneWidget, reason: 'one way on show');
      expect(find.textContaining('Weekend', skipOffstage: false), findsNothing);
      await _teardown(tester);
    });

    testWidgets('320 px: the chip with its reason does not overflow the row', (tester) async {
      _size(tester, const Size(320, 1600));
      server.estimate = _hireEstimate(surge: {'multiplier': 1.5, 'reason': 'Evening peak'});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(_hireScreen()));
        await wait(tester, 1200);
      }, () => server.client);
      expect(find.text('High demand · 1.5× · Evening peak'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _teardown(tester);
    });
  });

  // ── D · Wallet: cancellation fees and referral rewards ───────────────────
  group('D · wallet rows', () {
    test('labels and filter chips', () {
      expect(walletSourceLabel('cancellation_fee'), 'Cancellation fee');
      expect(walletSourceLabel('referral'), 'Referral reward');
      expect(walletSourceChip('cancellation_fee'), 'Cancellation fees');
      expect(walletSourceChip('referral'), 'Referral rewards');
      // The others as before.
      expect(walletSourceLabel('recharge'), 'Money added');
      expect(walletSourceLabel('something_new'), 'Something_new');
    });

    testWidgets('the note first; without one, the label says what it was', (tester) async {
      _size(tester, const Size(400, 1400));
      server.wallet = {
        'balance': 175,
        'transactions': [
          {'_id': 'w1', 'type': 'debit', 'amount': 50, 'balanceAfter': 175, 'source': 'cancellation_fee',
           'note': 'Cancelled ride to Station Rd', 'createdAt': '2026-11-29T10:00:00.000Z'},
          {'_id': 'w2', 'type': 'credit', 'amount': 75, 'balanceAfter': 225, 'source': 'referral',
           'note': '', 'createdAt': '2026-11-28T10:00:00.000Z'},
          {'_id': 'w3', 'type': 'credit', 'amount': 100, 'balanceAfter': 150, 'source': 'recharge',
           'note': '', 'createdAt': '2026-11-27T10:00:00.000Z'},
        ],
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const WalletScreen()));
        await wait(tester, 600);
      }, () => server.client);
      // A fee with its note: the note, then "Cancellation fee • date".
      expect(find.text('Cancelled ride to Station Rd'), findsOneWidget);
      expect(find.textContaining('Cancellation fee •'), findsOneWidget);
      // A reward with no note: "Referral reward" is the title (not "Credited"), once.
      expect(find.text('Referral reward'), findsOneWidget);
      expect(find.textContaining('Referral reward •'), findsNothing);
      // A top-up with no note: unchanged.
      expect(find.text('Credited'), findsOneWidget);
      expect(find.textContaining('Money added •'), findsOneWidget);
      expect(find.text('Cancellation_fee'), findsNothing);
      // The filter.
      await tester.tap(find.byKey(const ValueKey('wallet-filter-referral')));
      await tester.pump();
      expect(find.text('Referral rewards'), findsOneWidget);
      expect(find.text('Cancelled ride to Station Rd'), findsNothing);
      expect(find.text('Referral reward'), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ── Hindi ────────────────────────────────────────────────────────────────
  test('Hindi: the new labels translate and their amounts survive', () {
    L10n.debugSet('hi');
    addTearDown(() => L10n.debugSet('en'));
    final lines = HireRates.from({'nightCharge': 150, 'overtimePerHour': 120, 'foodPerDay': 200, 'overnightCharge': 300})
        .lines.map((l) => l.$2).toList();
    expect(lines, hasLength(4));
    for (final (i, amount) in ['₹150', '₹120', '₹200', '₹300'].indexed) {
      expect(lines[i], contains(amount));
      expect(RegExp('[ऀ-ॿ]').hasMatch(lines[i]), isTrue, reason: lines[i]);
    }
    expect(surgeLabel(1.5, reason: 'Rain'), 'ज़्यादा माँग · 1.5× · Rain');
    expect(walletSourceLabel('referral'), 'रेफ़रल इनाम');
    expect(walletSourceLabel('cancellation_fee'), 'रद्द करने का शुल्क');
    expect('Food allowance'.tr, 'खाने का भत्ता');
    expect('Overnight stay'.tr, 'रात भर रुकना');
  });
}
