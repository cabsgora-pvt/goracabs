import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/features/account/pages/account_page.dart';
import 'package:gora_driver/features/account/pages/captain_pass_page.dart';
import 'package:gora_driver/features/account/pages/id_card_page.dart';
import 'package:gora_driver/features/account/pages/preferences_page.dart';
import 'package:gora_driver/features/account/pages/rate_card_page.dart';
import 'package:gora_driver/features/account/service_prefs.dart';
import 'package:gora_driver/features/earnings/bloc/earnings_bloc.dart';
import 'package:gora_driver/features/earnings/pages/earnings_page.dart';
import 'package:gora_driver/features/history/bloc/history_bloc.dart';
import 'package:gora_driver/features/history/pages/history_page.dart';
import 'package:gora_driver/features/history/pages/trip_detail_page.dart';
import 'package:gora_driver/features/history/ride_fare_lines.dart';
import 'package:gora_driver/features/history/ride_invoice.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/vehicles/my_vehicles_page.dart';
import 'package:gora_driver/features/wallet/bloc/wallet_bloc.dart';
import 'package:gora_driver/l10n/hi_account.dart';
import 'package:gora_driver/l10n/hi_home.dart';
import 'package:gora_driver/l10n/hi_reg.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';

// Driver app v18 — account side: rides list (every outcome) + ride details,
// invoice PDF, earnings by period with a chart and the rides, Captain Pass,
// rate card, ID card, and single-choice Ride preferences limited to the
// driver's own vehicle type.

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

final _sent = <http.Request>[];
Map<String, dynamic> _body(http.BaseRequest r) => jsonDecode((r as http.Request).body) as Map<String, dynamic>;
List<http.Request> _calls(String method, String path) =>
    _sent.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

typedef _Api = http.Response? Function(http.Request r);

Future<T> _withApi<T>(_Api api, Future<T> Function() body) => http.runWithClient(body, () => MockClient((req) async {
      _sent.add(req);
      return api(req) ?? _json({});
    }));

void _phone(WidgetTester tester, [Size size = const Size(420, 2400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home, {DriverProvider? dp}) => ChangeNotifierProvider<DriverProvider>.value(
      value: dp ?? DriverProvider(),
      child: MaterialApp(home: home, routes: {
        '/subscription': (_) => const Scaffold(body: Text('PASS PAGE')),
      }),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

// ── Rides as the server sends them ─────────────────────────────────────────
final _now = DateTime.utc(2026, 11, 27, 9, 0); // 14:30 IST
String _iso(DateTime t) => t.toIso8601String();

Map<String, dynamic> _taxi({String id = 'r1', DateTime? done}) => {
      '_id': id, 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab', 'riderName': 'Rahul',
      'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar', 'stops': [{'address': 'CG Road'}],
      'distance': 7.4, 'duration': 21, 'fare': 200, 'waitingChargeTotal': 10, 'tip': 20, 'totalFare': 230,
      'commissionAmount': 42, 'commissionPercent': 20, 'driverEarning': 188, 'paymentMode': 'cash', 'paymentStatus': 'paid',
      'createdAt': _iso((done ?? _now).subtract(const Duration(minutes: 40))),
      'startedAt': _iso((done ?? _now).subtract(const Duration(minutes: 25))),
      'completedAt': _iso(done ?? _now), 'riderRating': 5,
    };

Map<String, dynamic> _cancel(String id, String by, String reason, {String from = 'accepted', String service = 'taxi'}) => {
      '_id': id, 'status': 'cancelled', 'service': service, 'vehicleType': 'Cab', 'riderName': 'Asha',
      'pickupAddress': 'A', 'dropAddress': 'B', 'fare': 150, 'cancelledBy': by, 'cancellationReason': reason,
      'cancelledFromStatus': from, 'createdAt': _iso(_now), 'updatedAt': _iso(_now),
    };

void main() {
  setUp(() {
    _sent.clear();
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    InvoiceCompany.resetCache();
  });

  // ══ 24. Rides list: every outcome, status chips, filters ══════════════════
  group('rides list', () {
    test('how a ride ended: every outcome and its chip', () {
      RideOutcome o(Map<String, dynamic> m) => RideRecord(m).outcome;
      expect(o(_taxi()), RideOutcome.completed);
      expect(o({..._taxi(), 'service': 'outstation', 'endedAwayKm': 25}), RideOutcome.endedEarly);
      expect(o({..._taxi(), 'service': 'delivery', 'deliveryPhase': 'returned'}), RideOutcome.returned);
      expect(o(_cancel('c1', 'rider', 'Changed my plans')), RideOutcome.cancelledByRider);
      expect(o(_cancel('c2', 'driver', 'Car broke down')), RideOutcome.cancelledByDriver);
      expect(o(_cancel('c3', 'system', 'no_driver_found', from: 'pending')), RideOutcome.cancelledBySystem);
      expect(o(_cancel('c4', 'driver', 'Rider no-show', from: 'arrived')), RideOutcome.noShow);
      expect(o(_cancel('c5', 'driver', 'rider_no_show')), RideOutcome.noShow);
      expect(o(_cancel('c6', 'driver', 'Customer did not come', from: 'arrived')), RideOutcome.noShow);
      expect(o(_cancel('c7', 'driver', 'Engine trouble', from: 'ongoing')), RideOutcome.stopped);
      expect(RideRecord(_cancel('c8', 'admin', '')).outcomeLabel, 'Cancelled by Gora');
      expect(RideRecord(_cancel('c3', 'system', 'no_driver_found')).cancelReason, 'No driver was found');
      expect(RideRecord(_cancel('c9', 'system', 'some_new_code')).cancelReason, 'Some new code');
    });

    testWidgets('all outcomes listed with chips + reasons; filters ask the server; tap opens Ride details', (tester) async {
      _phone(tester);
      final all = [
        _taxi(),
        {..._taxi(id: 'r2'), 'service': 'outstation', 'tripType': 'round_trip', 'endedAwayKm': 25, 'cityFrom': 'Jodhpur', 'cityTo': 'Jaipur',
          'totalFare': 3000, 'driverEarning': 2400, 'commissionAmount': 600},
        _cancel('c1', 'rider', 'Changed my plans'),
        _cancel('c4', 'driver', 'Rider no-show', from: 'arrived'),
        _cancel('c3', 'system', 'no_driver_found', from: 'pending'),
        _cancel('c7', 'driver', 'Engine trouble', from: 'ongoing'),
      ];
      await _withApi((r) {
        if (!r.url.path.endsWith('/rides/driver/history')) return null;
        final st = r.url.queryParameters['status'];
        // An older server ignores status=: the app still narrows.
        return _json({'rides': st == 'completed' ? all : all.where((m) => st == null || m['status'] == st).toList(), 'hasMore': false});
      }, () async {
        await tester.pumpWidget(_app(const HistoryPage()));
        await _pumpFor(tester);
        expect(find.text('My rides'), findsOneWidget);
        expect(find.byType(BackButton), findsNothing, reason: 'the home Rides tab has no back button');
        for (final t in ['Completed', 'Ended early', 'Cancelled by rider', 'Rider no-show', 'Cancelled by system', 'Stopped mid-ride']) {
          expect(find.descendant(of: find.byType(RideHistoryCard), matching: find.text(t)), findsOneWidget, reason: t);
        }
        expect(find.text('Reason: Changed my plans'), findsOneWidget);
        expect(find.text('Reason: No driver was found'), findsOneWidget);
        expect(find.text('₹188'), findsOneWidget, reason: 'a completed ride shows what the driver earned');
        expect(find.text('Jodhpur → Jaipur'), findsOneWidget);

        final seg = find.byKey(const ValueKey('history_filter'));
        await tester.tap(find.descendant(of: seg, matching: find.text('Completed')));
        await _pumpFor(tester);
        expect(_calls('GET', '/rides/driver/history').last.url.queryParameters['status'], 'completed');
        expect(find.byType(RideHistoryCard), findsNWidgets(2), reason: 'cancelled rides dropped even if the server sent them');

        await tester.tap(find.descendant(of: seg, matching: find.text('Cancelled')));
        await _pumpFor(tester);
        expect(_calls('GET', '/rides/driver/history').last.url.queryParameters['status'], 'cancelled');
        expect(find.byType(RideHistoryCard), findsNWidgets(4));

        await tester.tap(find.descendant(of: seg, matching: find.text('All')));
        await _pumpFor(tester);
        expect(_calls('GET', '/rides/driver/history').last.url.queryParameters.containsKey('status'), isFalse);
        expect(find.byType(RideHistoryCard), findsNWidgets(6));

        await tester.tap(find.byKey(const ValueKey('ride_r1')));
        await _pumpFor(tester, 800);
        expect(find.text('Ride details'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('empty Cancelled filter and a failed load say so', (tester) async {
      _phone(tester);
      var fail = false;
      await _withApi((r) {
        if (!r.url.path.endsWith('/rides/driver/history')) return null;
        if (fail) return _json({'error': 'down'}, 500);
        return _json({'rides': r.url.queryParameters['status'] == 'cancelled' ? [] : [_taxi()], 'hasMore': false});
      }, () async {
        await tester.pumpWidget(_app(const HistoryPage()));
        await _pumpFor(tester);
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('history_filter')), matching: find.text('Cancelled')));
        await _pumpFor(tester);
        expect(find.text('No cancelled rides'), findsOneWidget);
        fail = true;
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('history_filter')), matching: find.text('All')));
        await _pumpFor(tester);
        expect(find.text("Couldn't load rides — check your connection"), findsOneWidget);
        await _teardown(tester);
      });
    });

    test('bloc keeps the no-argument API and pages with the filter', () async {
      final pages = <String?>[];
      await _withApi((r) {
        if (!r.url.path.endsWith('/rides/driver/history')) return null;
        pages.add('${r.url.queryParameters['page']}:${r.url.queryParameters['status']}');
        final p = int.parse(r.url.queryParameters['page']!);
        return _json({'rides': [_cancel('c$p', 'rider', '')], 'hasMore': p == 1});
      }, () async {
        final bloc = HistoryBloc()..add(SetHistoryFilterEvent(HistoryFilter.cancelled));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        bloc.add(LoadMoreHistoryEvent());
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final s = bloc.state as HistoryLoaded;
        expect(s.trips.map((t) => t.id), ['c1', 'c2']);
        expect(s.filter, HistoryFilter.cancelled);
        await bloc.close();
      });
      expect(pages, ['1:cancelled', '2:cancelled']);
    });
  });

  // ══ 20. Ride details, every service ══════════════════════════════════════
  group('ride details', () {
    Future<void> show(WidgetTester tester, Map<String, dynamic> m) async {
      _phone(tester);
      await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(m))));
      await tester.pump();
    }

    testWidgets('taxi: earning, fare line by line, commission, payment, stops, rider, invoice', (tester) async {
      await show(tester, _taxi());
      expect(find.text('Ride details'), findsOneWidget);
      expect(find.text('Trip details'), findsNothing);
      expect(tester.widget<Text>(find.byKey(const ValueKey('ride_detail_hero'))).data, '₹188');
      expect(find.text('You earned'), findsOneWidget);
      for (final l in ['Ride fare', 'Waiting charge', 'Tip', 'Total fare', 'Gora commission (20%)', 'Your earning']) {
        expect(find.text(l), findsOneWidget, reason: l);
      }
      expect(find.text('₹230'), findsOneWidget);
      expect(find.text('− ₹42'), findsOneWidget);
      expect(find.text('Cash'), findsOneWidget);
      expect(find.text('7.4 km'), findsOneWidget);
      expect(find.text('21 min'), findsOneWidget);
      expect(find.text('CG Road'), findsOneWidget, reason: 'the stop');
      expect(find.text('Rahul'), findsOneWidget);
      expect(find.byKey(const ValueKey('invoice_button')), findsOneWidget);
    });

    testWidgets('rental: package, extras and hours / km used', (tester) async {
      await show(tester, {..._taxi(), 'service': 'rental', 'fare': 899, 'finalFare': 1099, 'totalFare': 1099, 'waitingChargeTotal': 0, 'tip': 0,
        'packageHours': 4, 'packageKm': 40, 'actualHours': 5, 'actualKm': 44, 'extraHoursCharge': 150, 'extraKmCharge': 50, 'stops': null});
      expect(find.text('Rental package (4 h / 40 km)'), findsOneWidget);
      expect(find.text('Extra hours'), findsOneWidget);
      expect(find.text('Extra km'), findsOneWidget);
      expect(find.text('5 h / 44 km'), findsOneWidget);
    });

    testWidgets('outstation: trip type, ended away, night halt (inside the fare)', (tester) async {
      await show(tester, {..._taxi(), 'service': 'outstation', 'tripType': 'round_trip', 'cityFrom': 'Jodhpur', 'cityTo': 'Jaipur',
        'endedAwayKm': 25, 'nightHaltCharge': 300, 'numPassengers': 3});
      expect(find.text('Outstation · Two-way'), findsWidgets);
      expect(find.text('Ended early'), findsOneWidget);
      expect(find.text('Ended away from the drop'), findsOneWidget);
      expect(find.text('Includes night halt'), findsOneWidget);
      expect(find.text('Jodhpur → Jaipur'), findsOneWidget);
    });

    testWidgets('parcel returned + hire a driver', (tester) async {
      await show(tester, {..._taxi(), 'service': 'delivery', 'deliveryPhase': 'returned', 'failReason': 'Receiver not home',
        'senderName': 'Mehul', 'receiverName': 'Kiran', 'itemType': 'Documents', 'weightKg': 2});
      expect(find.text('Returned to sender'), findsWidgets);
      expect(find.text('Receiver not home'), findsOneWidget);
      expect(find.text('Kiran'), findsOneWidget);
      await show(tester, {..._taxi(), 'service': 'hire_driver', 'fare': 600, 'hireTotalHours': 4, 'hireActualHours': 5, 'hireExtraCharge': 150,
        'transmission': 'automatic', 'totalFare': 750, 'waitingChargeTotal': 0, 'tip': 0});
      expect(find.text('Driver for 4 h'), findsOneWidget);
      expect(find.text('Automatic'), findsOneWidget);
    });

    testWidgets('cancelled: who and why, the quoted fare, no invoice', (tester) async {
      await show(tester, {..._cancel('c4', 'driver', 'Rider no-show', from: 'arrived'), 'cancellationFee': 20});
      expect(find.text('Rider no-show'), findsWidgets);
      expect(find.text('Reason: Rider no-show'), findsOneWidget);
      expect(find.text('At the pickup'), findsOneWidget);
      expect(find.text('Quoted fare'), findsOneWidget);
      expect(find.text('Cancellation fee (rider)'), findsOneWidget);
      expect(find.text('You earned'), findsNothing);
      expect(find.byKey(const ValueKey('invoice_button')), findsNothing);
    });

    test('fare lines add up: charges = total, total − commission = earning', () {
      final r = RideRecord(_taxi());
      final l = fareLinesOf(r);
      num sum(FareLineKind k) => l.where((x) => x.kind == k).fold<num>(0, (s, x) => s + x.amount);
      expect(sum(FareLineKind.charge), 230);
      expect(sum(FareLineKind.total), 230);
      expect(sum(FareLineKind.total) - sum(FareLineKind.deduction), sum(FareLineKind.earning));
      // Coupon and tolls are outside the sum.
      final c = fareLinesOf(RideRecord({..._taxi(), 'couponDiscount': 30, 'tollCharge': 65}));
      expect(c.where((x) => x.kind == FareLineKind.info).map((x) => x.amount), [30, 65]);
    });
  });

  // ══ 12. Invoice PDF ═══════════════════════════════════════════════════════
  group('invoice', () {
    test('number, availability, company from /app-config', () async {
      expect(invoiceNumberOf(RideRecord({'_id': '6b0965680795203cd3458bfe'})), 'GC-D3458BFE');
      expect(invoiceAvailableFor(RideRecord(_taxi())), isTrue);
      expect(invoiceAvailableFor(RideRecord(_cancel('c', 'rider', ''))), isFalse);
      final c = await _withApi((r) => r.url.path.endsWith('/app-config')
          ? _json({'config': {}, 'company': {'name': 'Gora Mobility Pvt Ltd', 'gstin': '08ABCDE1234F1Z5', 'address': 'Jodhpur', 'sac': '996412', 'gstPercent': 5}})
          : null, InvoiceCompany.load);
      expect(c.displayName, 'Gora Mobility Pvt Ltd');
      expect(c.gstin, '08ABCDE1234F1Z5');
      expect(c.gstPercent, 5);
      expect(_calls('GET', '/app-config').single.url.queryParameters['app'], 'driver');
      expect(const InvoiceCompany().displayName, 'Gora Cabs', reason: 'no company set → still a header');
    });

    test('the ride section: ride, stops, captain, payment — in English even in Hindi', () {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      final rows = invoiceRideRows(RideRecord(_taxi()), const InvoiceDriver(name: 'Ramesh', vehicleNumber: 'rj19ca1234'));
      final m = {for (final (k, v) in rows) k: v};
      expect(m['Service'], 'Taxi');
      expect(m['Captain'], 'Ramesh');
      expect(m['Vehicle no.'], 'RJ19CA1234');
      expect(m['Stop 1'], 'CG Road');
      expect(m['Payment'], 'Cash · Paid');
      expect(fareLinesOf(RideRecord(_taxi()), english: true).map((l) => l.label), contains('Gora commission (20%)'));
    });

    testWidgets('Download invoice: a PDF (Roboto, ₹) in documents, then the share sheet', (tester) async {
      _phone(tester);
      final dir = Directory.systemTemp.createTempSync('gora_inv_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final shared = <MethodCall>[];
      final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (c) async => dir.path);
      m.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/share'), (c) async {
        shared.add(c);
        return 'dev.fluttercommunity.plus/share/success';
      });
      addTearDown(() {
        m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
        m.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/share'), null);
      });
      await _withApi((r) => r.url.path.endsWith('/app-config') ? _json({'company': {'name': 'Gora Mobility', 'gstPercent': 5}}) : null, () async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_taxi(id: '6b0965680795203cd3458bfe')))));
        await tester.pump();
        await tester.runAsync(() async {
          await tester.tap(find.byKey(const ValueKey('invoice_button')));
          for (var i = 0; i < 60 && shared.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        });
        await tester.pump();
      });
      final f = File('${dir.path}${Platform.pathSeparator}Gora_ride_invoice_GC-D3458BFE.pdf');
      expect(f.existsSync(), isTrue);
      final bytes = f.readAsBytesSync();
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(latin1.decode(bytes, allowInvalid: true), contains('Roboto'), reason: 'the ₹-capable font is embedded');
      expect(shared.single.method, 'shareFiles');
      expect((shared.single.arguments as Map)['paths'], [f.path]);
      expect((shared.single.arguments as Map)['mimeTypes'], ['application/pdf']);
    });
  });

  // ══ 9. Earnings ═══════════════════════════════════════════════════════════
  group('earnings', () {
    test('periods: today / week / month, previous / next, never into the future', () {
      final now = DateTime(2026, 11, 27);
      final t = EarningsPeriod.today(now);
      expect(t.single, isTrue);
      expect(t.queryFrom, '2026-11-21', reason: 'a day comes with its week for the chart');
      expect(t.queryTo, '2026-11-27');
      expect(t.shift(1, now), isNull);
      final y = t.shift(-1, now)!;
      expect((y.mode, ymd(y.from)), (EarningsMode.day, '2026-11-26'));
      expect(y.shift(1, now)!.mode, EarningsMode.today);
      final w = EarningsPeriod.week(now);
      expect((ymd(w.from), ymd(w.to)), ('2026-11-21', '2026-11-27'));
      expect(ymd(w.shift(-1, now)!.to), '2026-11-20');
      final m = EarningsPeriod.month(now, now);
      expect((ymd(m.from), ymd(m.to)), ('2026-11-01', '2026-11-27'), reason: 'up to today');
      final oct = m.shift(-1, now)!;
      expect((ymd(oct.from), ymd(oct.to)), ('2026-10-01', '2026-10-31'));
      expect(m.shift(1, now), isNull);
      expect(EarningsPeriod.custom(DateTime(2026, 11, 15), DateTime(2026, 11, 1)).from, DateTime(2026, 11, 1));
      expect(EarningsPeriod.custom(DateTime(2026, 11, 1), DateTime(2026, 11, 15)).shift(-1, now), isNull);
      expect(periodTitle(t, now), 'Today, 27 Nov');
      expect(periodTitle(y, now), 'Yesterday, 26 Nov');
      expect(periodTitle(m, now), 'Nov 2026');
      expect(t.isCurrent(now), isTrue);
      expect(oct.isCurrent(now), isFalse);
    });

    test('the server range: totals, the chart, a single day only its own rides (IST)', () {
      final days = [
        for (var d = 21; d <= 27; d++)
          {'date': '2026-11-$d', 'earning': d == 26 ? 500 : 100, 'rides': 1, 'cash': 50, 'online': 50, 'commission': 20, 'tips': 0, 'distanceKm': 5, 'durationMin': 15},
      ];
      final res = {
        'range': {
          'from': '2026-11-20', 'to': '2026-11-26', 'days': days,
          'rides': [
            _taxi(id: 'late26', done: DateTime.utc(2026, 11, 26, 18, 0)), // 23:30 IST, the 26th
            _taxi(id: 'early27', done: DateTime.utc(2026, 11, 26, 19, 0)), // 00:30 IST, the 27th
          ],
        },
      };
      final v = earningsViewFrom(res, EarningsPeriod.day(DateTime(2026, 11, 26)))!;
      expect(v.totals.amount, 500);
      expect(v.chart, hasLength(7));
      expect(v.focus, 5);
      expect(v.rides.map((r) => r.id), ['late26']);
      final wk = earningsViewFrom({'range': {...res['range']!, 'totals': {'earning': 1100, 'rides': 7, 'cash': 350, 'online': 350, 'commission': 140}}},
          EarningsPeriod.week(DateTime(2026, 11, 27)))!;
      expect(wk.totals.amount, 1100);
      expect(wk.totals.commission, 140);
      expect(wk.rides, hasLength(2));
      // A long custom range is charted by month.
      final long = [
        for (var i = 0; i < 90; i++)
          {'date': ymd(DateTime(2026, 8, 1).add(Duration(days: i))), 'earning': 10, 'rides': 1},
      ];
      final lv = earningsViewFrom({'range': {'days': long, 'rides': []}}, EarningsPeriod.custom(DateTime(2026, 8, 1), DateTime(2026, 10, 29)))!;
      expect(lv.chart.map((b) => b.label), ['Aug', 'Sep', 'Oct']);
      expect(lv.chart.first.amount, 310);
      expect(earningsViewFrom({'breakdown': {}}, EarningsPeriod.today()), isNull, reason: 'an older server');
    });

    testWidgets('page: total, breakdown, chart, the rides with invoice buttons; Week asks for 7 days; a row opens Ride details', (tester) async {
      _phone(tester);
      final today = DateTime.now();
      String d(int back) => ymd(DateTime(today.year, today.month, today.day - back));
      await _withApi((r) {
        if (r.url.path.endsWith('/incentives')) return _json({'incentives': [{'achieved': true, 'reward': 150, 'period': 'day'}]});
        if (!r.url.path.endsWith('/rides/driver/earnings')) return null;
        final q = r.url.queryParameters;
        return _json({
          'breakdown': {'today': {'earning': 188}, 'days': [], 'months': []},
          'range': {
            'from': q['from'], 'to': q['to'],
            'days': [for (var i = 6; i >= 0; i--) {'date': d(i), 'earning': i == 0 ? 188 : 50, 'rides': 1, 'cash': i == 0 ? 188 : 50, 'online': 0, 'commission': i == 0 ? 42 : 10, 'tips': i == 0 ? 20 : 0, 'distanceKm': 7.4, 'durationMin': 21}],
            'totals': {'earning': 488, 'rides': 7, 'cash': 488, 'online': 0, 'commission': 102, 'tips': 20, 'distanceKm': 51.8, 'durationMin': 147},
            'rides': [_taxi(id: 'e1', done: DateTime.now().toUtc())],
          },
        });
      }, () async {
        await tester.pumpWidget(_app(const EarningsPage()));
        await _pumpFor(tester);
        final first = _calls('GET', '/rides/driver/earnings').first.url.queryParameters;
        expect((first['from'], first['to']), (d(6), d(0)), reason: 'today, with its week for the chart');
        // An older server (no incentive by day): today's reward reached counts.
        expect(tester.widget<Text>(find.byKey(const ValueKey('earn_total'))).data, '₹338', reason: '₹188 rides + ₹150 incentive');
        expect(find.text('1 ride completed'), findsOneWidget);
        expect(find.text('21 min on rides · 7.4 km'), findsOneWidget);
        expect(find.byKey(const ValueKey('earn_chart')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('earn_incentive')), matching: find.text('₹150')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('earn_earnings')), matching: find.text('₹188')), findsOneWidget);
        expect(find.text('Day breakup'), findsOneWidget);
        expect(find.text('- ₹42'), findsOneWidget);
        expect(find.byKey(const ValueKey('earn_ride_e1')), findsOneWidget);
        expect(find.byKey(const ValueKey('invoice_e1')), findsOneWidget);

        await tester.tap(find.descendant(of: find.byKey(const ValueKey('earn_modes')), matching: find.text('Week')));
        await _pumpFor(tester);
        final wk = _calls('GET', '/rides/driver/earnings').last.url.queryParameters;
        expect((wk['from'], wk['to']), (d(6), d(0)));
        expect(tester.widget<Text>(find.byKey(const ValueKey('earn_total'))).data, '₹488');
        expect(find.descendant(of: find.byKey(const ValueKey('earn_incentive')), matching: find.text('₹0')), findsOneWidget,
            reason: 'the reward was a day one');
        expect(find.text('Weekly breakup'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('earn_prev')));
        await _pumpFor(tester);
        final prev = _calls('GET', '/rides/driver/earnings').last.url.queryParameters;
        expect((prev['from'], prev['to']), (d(13), d(7)));

        await tester.tap(find.descendant(of: find.byKey(const ValueKey('earn_modes')), matching: find.text('Month')));
        await _pumpFor(tester);
        expect(_calls('GET', '/rides/driver/earnings').last.url.queryParameters['from'], ymd(DateTime(today.year, today.month, 1)));

        await tester.tap(find.byKey(const ValueKey('earn_ride_e1')));
        await _pumpFor(tester, 800);
        expect(find.text('Ride details'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('an older server (no range): Today from its buckets, and says why there is no ride list', (tester) async {
      _phone(tester);
      await _withApi((r) => r.url.path.endsWith('/rides/driver/earnings')
          ? _json({'breakdown': {'today': {'earning': 820, 'rides': 6}, 'days': [for (var d = 21; d <= 27; d++) {'date': '2026-11-$d', 'earning': 100}], 'months': []}})
          : null, () async {
        await tester.pumpWidget(_app(const EarningsPage()));
        await _pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('earn_total'))).data, '₹820');
        expect(find.textContaining('Update the server'), findsOneWidget);
        await _teardown(tester);
      });
    });

    // The look of the reference: the period's total in big green (rides +
    // incentives), the best day over stacked bars, and the "Weekly breakup".
    test('₹ in Indian groups; the scale has three even steps at or above the best day', () {
      expect([inr(0), inr(188), inr(1000), inr(33000), inr(123456), inr(12345678), inr(-1500), inr(999.6)],
          ['₹0', '₹188', '₹1,000', '₹33,000', '₹1,23,456', '₹1,23,45,678', '-₹1,500', '₹1,000']);
      expect(EarningsBarChart.scaleTop(0), 300);
      expect(EarningsBarChart.scaleTop(6000), 6000);
      expect(EarningsBarChart.scaleTop(5200), 6000);
      expect(EarningsBarChart.scaleTop(6100), 7500);
      expect(EarningsBarChart.scaleTop(188), 300);
      expect(EarningsBarChart.scaleTop(1250), 1500);
      expect([EarningsBarChart.axisLabel(1500), EarningsBarChart.axisLabel(4500), EarningsBarChart.axisLabel(6000), EarningsBarChart.axisLabel(200)],
          ['1.5k', '4.5k', '6k', '200']);
      expect([for (final m in EarningsMode.values) breakupTitle(m)],
          ['Day breakup', 'Weekly breakup', 'Monthly breakup', 'Day breakup', 'Breakup']);
    });

    test('incentives by day from the server: on each day, in the totals, and the view says it knows them', () {
      final res = {
        'range': {
          'days': [
            {'date': '2026-11-25', 'earning': 400, 'rides': 2, 'incentive': 0},
            {'date': '2026-11-26', 'earning': 500, 'rides': 3, 'incentive': 150},
            {'date': '2026-11-27', 'earning': 300, 'rides': 1, 'incentive': 50},
          ],
          'totals': {'earning': 1200, 'rides': 6, 'incentive': 200},
          'rides': [],
        },
      };
      final wk = earningsViewFrom(res, EarningsPeriod.custom(DateTime(2026, 11, 25), DateTime(2026, 11, 27)))!;
      expect(wk.incentivesKnown, isTrue);
      expect(wk.totals.incentive, 200);
      expect(wk.totals.total, 1400);
      expect(wk.chart.map((b) => b.incentive), [0, 150, 50]);
      final day = earningsViewFrom(res, EarningsPeriod.day(DateTime(2026, 11, 26)))!;
      expect((day.totals.amount, day.totals.incentive), (500.0, 150.0));
      expect(earningsViewFrom({'range': {'days': [{'date': '2026-11-27', 'earning': 1}], 'rides': []}}, EarningsPeriod.today())!.incentivesKnown,
          isFalse, reason: 'an older server');
      // Days only (no totals sent): the days add up, incentives too.
      final noTotals = earningsViewFrom({'range': {'days': (res['range']! as Map)['days'], 'rides': []}},
          EarningsPeriod.custom(DateTime(2026, 11, 25), DateTime(2026, 11, 27)))!;
      expect((noTotals.totals.amount, noTotals.totals.incentive), (1200.0, 200.0));
      expect(noTotals.incentivesKnown, isTrue, reason: 'the days carry them');
      // A long range is shown by month: each month adds up its days' incentives.
      final long = earningsViewFrom({
        'range': {
          'days': [
            for (var i = 0; i < 70; i++)
              {'date': ymd(DateTime(2026, 10, 1 + i)), 'earning': 10, 'rides': 1, 'incentive': i == 0 || i == 40 || i == 41 ? 25 : 0},
          ],
          'rides': [],
        },
      }, EarningsPeriod.custom(DateTime(2026, 10, 1), DateTime(2026, 12, 9)))!;
      expect(long.chart.map((b) => b.sub.isEmpty ? b.label : '${b.label} ${b.incentive.round()}').toList(),
          ['Oct 25', 'Nov 50', 'Dec 0']);
    });

    testWidgets('page: green total with incentives, "N rides completed", highest day, stacked bars, weekly breakup', (tester) async {
      _phone(tester);
      final today = DateTime.now();
      String d(int back) => ymd(DateTime(today.year, today.month, today.day - back));
      final earn = [3200, 4100, 5100, 4600, 5300, 3400, 2300]; // oldest first
      final inc = [200, 300, 900, 400, 500, 450, 150];
      await _withApi((r) {
        if (r.url.path.endsWith('/incentives')) return _json({'incentives': [{'achieved': true, 'reward': 999, 'period': 'week'}]});
        if (!r.url.path.endsWith('/rides/driver/earnings')) return null;
        final q = r.url.queryParameters;
        return _json({
          'range': {
            'from': q['from'], 'to': q['to'],
            'days': [for (var i = 0; i < 7; i++) {'date': d(6 - i), 'earning': earn[i], 'rides': 15, 'cash': earn[i], 'online': 0, 'commission': 100, 'tips': 0, 'incentive': inc[i]}],
            'totals': {'earning': 28000, 'rides': 105, 'cash': 28000, 'online': 0, 'commission': 700, 'tips': 0, 'distanceKm': 812.5, 'durationMin': 2400, 'incentive': 2900},
            'rides': [],
          },
        });
      }, () async {
        await tester.pumpWidget(_app(const EarningsPage()));
        await _pumpFor(tester);
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('earn_modes')), matching: find.text('Week')));
        await _pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('earn_total'))).data, '₹30,900', reason: '₹28,000 + ₹2,900; the server\'s incentives, not the 999 reached');
        expect(tester.widget<Text>(find.byKey(const ValueKey('earn_total'))).style?.color, AppColors.green);
        expect(find.text('105 rides completed'), findsOneWidget);
        // The best day: rides + incentives (5,100 + 900 = 6,000, two days ago).
        expect(find.text('₹6,000 Highest earning'), findsOneWidget);
        final best = DateTime(today.year, today.month, today.day - 4);
        expect(find.text('On ${best.day.toString().padLeft(2, '0')} ${monthShort(best.month)}'), findsOneWidget);
        // Stacked: an incentive block on each day that had one; the scale 2k / 4k / 6k.
        expect(find.byKey(ValueKey('earn_inc_${d(4)}')), findsOneWidget);
        final incH = tester.getSize(find.byKey(ValueKey('earn_inc_${d(4)}'))).height;
        expect(incH, closeTo(900 / 6000 * EarningsBarChart.barHeight, 0.5));
        for (final l in ['2k', '4k', '6k']) {
          expect(find.descendant(of: find.byKey(const ValueKey('earn_chart')), matching: find.text(l)), findsOneWidget, reason: l);
        }
        expect(find.descendant(of: find.byKey(const ValueKey('earn_chart')), matching: find.text('Incentives')), findsOneWidget);
        // The breakup.
        expect(find.text('Weekly breakup'), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('earn_earnings')), matching: find.text('₹28,000')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('earn_incentive')), matching: find.text('₹2,900')), findsOneWidget);
        // A tap on a day opens it.
        await tester.tap(find.byKey(ValueKey('earn_bar_${d(4)}')));
        await _pumpFor(tester);
        expect(_calls('GET', '/rides/driver/earnings').last.url.queryParameters['to'], d(4));
        expect(find.text('Day breakup'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('Hindi, dark, 320 px: the earnings page fits', (tester) async {
      _phone(tester, const Size(320, 1600));
      L10n.debugSet('hi');
      AppColors.dark = true;
      addTearDown(() {
        L10n.debugSet('en');
        AppColors.dark = false;
      });
      final today = DateTime.now();
      String d(int back) => ymd(DateTime(today.year, today.month, today.day - back));
      await _withApi((r) => r.url.path.endsWith('/rides/driver/earnings')
          ? _json({'range': {
              'days': [for (var i = 6; i >= 0; i--) {'date': d(i), 'earning': 123456, 'rides': 1, 'incentive': 54321}],
              'totals': {'earning': 864192, 'rides': 120, 'incentive': 380247, 'distanceKm': 1234.5, 'durationMin': 6000},
              'rides': [],
            }})
          : null, () async {
        await tester.pumpWidget(_app(const EarningsPage()));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('दिन का हिसाब'), findsOneWidget);
        expect(find.text('1 राइड पूरी हुई'), findsOneWidget, reason: 'today: one ride');
        expect(find.text('इंसेंटिव'), findsWidgets);
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('earn_modes')), matching: find.text('महीना')));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('120 राइड पूरी हुईं'), findsOneWidget);
        expect(find.text('महीने का हिसाब'), findsOneWidget);
        expect(find.textContaining('सबसे ज़्यादा कमाई'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ══ 10. "Captain Pass", not "Subscription" ════════════════════════════════
  group('Captain Pass name', () {
    testWidgets('account menu: Captain Pass, Ride history, Ride preferences, rides', (tester) async {
      _phone(tester);
      await _withApi((_) => null, () async {
        await tester.pumpWidget(_app(const AccountPage()));
        await tester.pump();
        expect(find.text('Captain Pass'), findsOneWidget);
        expect(find.text('Subscription'), findsNothing);
        expect(find.text('Ride history'), findsOneWidget);
        expect(find.text('Ride preferences'), findsOneWidget);
        expect(find.textContaining(RegExp('[Tt]rip')), findsNothing);
        await tester.tap(find.text('Captain Pass'));
        await _pumpFor(tester, 500);
        expect(find.text('PASS PAGE'), findsOneWidget, reason: 'same /subscription route');
        await _teardown(tester);
      });
    });

    testWidgets('account menu: "My vehicles" opens the My vehicles page (/vehicles)', (tester) async {
      _phone(tester);
      await _withApi((_) => null, () async {
        await tester.pumpWidget(ChangeNotifierProvider<DriverProvider>.value(
          value: DriverProvider(),
          child: MaterialApp(home: const AccountPage(), routes: {MyVehiclesPage.route: (_) => const MyVehiclesPage()}),
        ));
        await tester.pump();
        expect(find.text('Vehicle'), findsNothing);
        await tester.tap(find.text('My vehicles'));
        await _pumpFor(tester, 800);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        await _teardown(tester);
      });
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      expect('My vehicles'.tr, hiReg['My vehicles'], reason: 'the same Hindi as the vehicles page');
    });

    test('wallet rows: the type and older "Subscription: …" descriptions read Captain Pass', () {
      expect(walletTypeLabel('subscription'), 'Captain Pass');
      expect(walletDescription('Subscription: Weekly Pass (7 days)'), 'Captain Pass: Weekly Pass (7 days)');
      expect(walletDescription('Earning on cash ride ₹120'), 'Earning on cash ride ₹120');
    });
  });

  // ══ 11. Captain Pass flow (app side) ══════════════════════════════════════
  group('Captain Pass', () {
    final plans = [
      {'_id': 'p1', 'name': 'Weekly Pass', 'price': 149, 'durationDays': 7, 'commissionPercentWhileActive': 0, 'benefits': ['Zero commission']},
      {'_id': 'p2', 'name': 'Day Pass', 'price': 30, 'durationDays': 1, 'commissionPercentWhileActive': 5, 'services': ['taxi']},
    ];
    _Api api({Map<String, dynamic> current = const {'active': false}, List history = const [], num wallet = 500, bool rzp = false, Object? buy}) => (r) {
          if (r.url.path.endsWith('/auth/driver/subscription')) {
            return _json({'current': current, 'history': history, 'plans': plans, 'walletBalance': wallet});
          }
          if (r.url.path.endsWith('/payment/config')) return _json({'razorpay': {'enabled': rzp}});
          if (r.url.path.endsWith('/auth/driver/subscription/buy')) {
            return buy is http.Response ? buy : _json({'success': true, 'expiresAt': '2026-12-04T09:00:00.000Z', 'walletBalance': 351});
          }
          return null;
        };

    test('days left and the pass state', () {
      final now = DateTime.utc(2026, 11, 27, 9);
      expect(passDaysLeft(DateTime.utc(2026, 11, 27, 20), now), 1, reason: 'a part day counts');
      expect(passDaysLeft(DateTime.utc(2026, 12, 4, 9), now), 7);
      expect(passDaysLeft(DateTime.utc(2026, 11, 27, 8), now), 0);
      // A fresh 1-day pass stamped by a server clock a little ahead: 1, not 2.
      expect(passDaysLeft(now.add(const Duration(days: 1, seconds: 40)), now), 1);
      expect(passDaysLeft(now.add(const Duration(minutes: 2)), now), 1, reason: 'a few minutes left still reads 1');
      expect(passStateOf({'active': true, 'expiresAt': '2026-12-04T09:00:00Z'}, [], now), PassState.active);
      expect(passStateOf({'active': true, 'expiresAt': '2026-11-28T09:00:00Z'}, [], now), PassState.expiringSoon);
      expect(passStateOf({'active': false}, [{'status': 'expired'}], now), PassState.expired);
      expect(passStateOf({'active': false}, [], now), PassState.none);
    });

    testWidgets('no pass: notice, plans with commission + per day; wallet buy sends the plan and the amount shown', (tester) async {
      _phone(tester);
      await _withApi(api(), () async {
        await tester.pumpWidget(_app(const SubscriptionPage()));
        await _pumpFor(tester);
        expect(find.text('Captain Pass'), findsWidgets);
        expect(find.textContaining('Subscri'), findsNothing);
        expect(find.byKey(const ValueKey('pass_none')), findsOneWidget);
        expect(find.text('Zero commission — keep 100% of the fare'), findsOneWidget);
        expect(find.text('Only 5% commission per ride'), findsOneWidget);
        expect(find.text('≈ ₹21/day'), findsOneWidget);
        expect(find.text('For: Taxi'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('pass_pay_online')), findsNothing, reason: 'gateway off');
        await tester.tap(find.byKey(const ValueKey('pass_pay_wallet')));
        await _pumpFor(tester);
        expect(_body(_calls('POST', '/auth/driver/subscription/buy').single), {'planId': 'p1', 'expectedTotal': 149},
            reason: 'the amount on the pay sheet (an older server: the price)');
        expect(find.textContaining('Captain Pass active till'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('active pass: expiry, commission, days left; Renew on the current plan; both ways to pay', (tester) async {
      _phone(tester);
      final exp = DateTime.now().toUtc().add(const Duration(days: 5));
      await _withApi(api(current: {'active': true, 'planId': 'p1', 'planName': 'Weekly Pass', 'expiresAt': exp.toIso8601String(), 'commissionPercent': 0},
          history: [{'planName': 'Weekly Pass', 'status': 'active', 'price': 149, 'startedAt': '2026-11-25T00:00:00Z', 'expiresAt': exp.toIso8601String(), 'paidVia': 'wallet'}],
          rzp: true, wallet: 100), () async {
        await tester.pumpWidget(_app(const SubscriptionPage()));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('pass_active')), findsOneWidget);
        // The current plan card (Dec 2026): the name, then an Active badge.
        expect(find.text('Weekly Pass'), findsWidgets);
        expect(find.descendant(of: find.byKey(const ValueKey('pass_active')), matching: find.text('Active')), findsOneWidget);
        expect(find.text('5 days left'), findsOneWidget);
        expect(find.text('Valid till'), findsOneWidget);
        expect(find.text('0%'), findsOneWidget);
        expect(find.text('Renew — add 7 days'), findsOneWidget);
        expect(find.text('Buy — starts after current pass'), findsOneWidget);
        expect(find.text('Paid from wallet'), findsOneWidget);
        expect(find.byKey(const ValueKey('pass_active_services')), findsNothing, reason: 'an all-services pass says nothing extra');
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('pass_pay_online')), findsOneWidget);
        expect(find.textContaining('not enough, add money first'), findsOneWidget, reason: '₹100 < ₹149');
        await tester.tap(find.byKey(const ValueKey('pass_pay_wallet')));
        await _pumpFor(tester);
        expect(_calls('POST', '/auth/driver/subscription/buy'), isEmpty, reason: 'the wallet option is disabled');
        await _teardown(tester);
      });
    });

    testWidgets('active pass for some services only: says which, and that others pay the normal commission', (tester) async {
      _phone(tester);
      final exp = DateTime.now().toUtc().add(const Duration(days: 5));
      await _withApi(api(current: {'active': true, 'planId': 'p1', 'planName': 'Weekly Pass', 'expiresAt': exp.toIso8601String(),
          'commissionPercent': 0, 'services': ['taxi', 'outstation']}), () async {
        await tester.pumpWidget(_app(const SubscriptionPage()));
        await _pumpFor(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('pass_active_services'))).data,
            'Only on Taxi, Outstation rides. Other rides pay the normal commission.');
        await _teardown(tester);
      });
    });

    testWidgets('expired: says when it ended; a 402 explains the wallet', (tester) async {
      _phone(tester);
      await _withApi(api(history: [{'planName': 'Day Pass', 'status': 'expired', 'price': 30, 'startedAt': '2026-11-20T00:00:00Z', 'expiresAt': '2026-11-21T00:00:00Z'}],
          wallet: 40, buy: _json({'error': 'Insufficient wallet balance.'}, 402)), () async {
        await tester.pumpWidget(_app(const SubscriptionPage()));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('pass_expired')), findsOneWidget);
        expect(find.textContaining('ended on 21 Nov 2026'), findsOneWidget);
        expect(find.text('Expired'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p2')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_pay_wallet')));
        await _pumpFor(tester);
        expect(find.text('Not enough wallet balance. Add money to your wallet to buy this pass.'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ══ 15. Rate card ═════════════════════════════════════════════════════════
  group('rate card', () {
    test('the fare formula matches the server (2 km in the base, min fare)', () {
      const c = RateCard(vehicleType: 'Cab', baseFare: 40, perKm: 12, perMin: 1, minFare: 80);
      expect(c.fareFor(5, 15), 40 + 3 * 12 + 15);
      expect(c.fareFor(1, 2), 80, reason: 'raised to the minimum');
      // One "Base fare" figure: the higher of base and minimum.
      expect(c.baseFareShownTaxi, 80);
    });

    // v1.6.5 (client #29 / #22): the rate card shows fares only — no
    // commission anywhere — and one "Base fare" per service. The full cover
    // is in wallet_pass_ratecard_test.dart.
    testWidgets('own vehicle first, one card per service, a single base fare, no commission', (tester) async {
      _phone(tester);
      await _withApi((r) {
        if (r.url.path.endsWith('/auth/driver/ratecard')) {
          return _json({'zone': 'Jodhpur', 'myVehicleType': 'Cab', 'pass': {'active': true, 'commissionPercent': 0}, 'cards': [
            {'vehicleType': 'Cab', 'baseFare': 40, 'perKm': 12, 'perMin': 1, 'minFare': 80, 'baseKm': 2, 'waitingPerMin': 2, 'freeWaitMin': 5,
              'commissionPercent': 20, 'isMine': true, 'other': {'rental': [{'hours': 4, 'km': 40, 'price': 899, 'nightCharge': 150}], 'outstation': {'perKm': 11, 'nightHaltCharge': 300}}},
            {'vehicleType': 'Bike', 'baseFare': 20, 'perKm': 6, 'perMin': 0.5, 'minFare': 30},
          ]});
        }
        return null;
      }, () async {
        await tester.pumpWidget(_app(const RateCardPage()));
        await _pumpFor(tester);
        expect(find.text('Rate card'), findsOneWidget);
        expect(find.text('Fares in Jodhpur'), findsOneWidget);
        expect(find.text('Your vehicle'), findsOneWidget);
        expect(find.text('Cab fares'), findsOneWidget);
        expect(find.text('Base fare'), findsOneWidget, reason: 'taxi only: one base fare, never a minimum fare too');
        expect(find.text('Minimum fare'), findsNothing);
        expect(find.descendant(of: find.byKey(const ValueKey('rate_taxi_base')), matching: find.text('₹80')), findsOneWidget);
        expect(find.text('After 5 min free'), findsOneWidget);
        expect(find.text('4 h / 40 km'), findsOneWidget);
        expect(find.text('Night +₹150'), findsOneWidget);
        expect(find.byKey(const ValueKey('rate_service_outstation')), findsOneWidget);
        final ex = find.byKey(const ValueKey('rate_example_Cab'));
        expect(find.descendant(of: ex, matching: find.text('₹91')), findsOneWidget, reason: 'rider pays 40 + 3×12 + 15');
        expect(find.textContaining('%'), findsNothing);
        expect(find.textContaining('ommission'), findsNothing);
        expect(find.byIcon(Icons.two_wheeler), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ══ 28. ID card ═══════════════════════════════════════════════════════════
  group('ID card', () {
    Future<void> card(WidgetTester tester, Map<String, dynamic> d) async {
      _phone(tester, const Size(420, 1200));
      await _withApi((r) => r.url.path.endsWith('/auth/driver/idcard') ? _json(d) : null, () async {
        await tester.pumpWidget(_app(const IdCardPage()));
        await _pumpFor(tester);
      });
    }

    final base = {'goraId': 'GC-RJ19-JOD-0042', 'name': 'Ramesh Kumar', 'vehicleNumber': 'RJ19CA1234', 'vehicleType': 'Cab', 'vehicleModel': 'Dzire',
      'zone': 'Jodhpur', 'joiningDate': '2026-01-10T00:00:00Z', 'mobile': '9000000001', 'approved': true};

    testWidgets('photo, name, ID, vehicle, plate, zone, validity, QR, share', (tester) async {
      await card(tester, {...base, 'validTill': '2030-03-31'});
      expect(find.text('My ID card'), findsOneWidget);
      expect(find.text('RAMESH KUMAR'), findsOneWidget);
      expect(find.text('GC-RJ19-JOD-0042'), findsOneWidget);
      expect(find.text('Dzire · Cab'), findsOneWidget);
      expect(find.text('RJ19CA1234'), findsOneWidget);
      expect(find.text('Jodhpur'), findsOneWidget);
      expect(find.text('31 Mar 2030'), findsOneWidget);
      expect(find.text('VERIFIED CAPTAIN'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.byKey(const ValueKey('id_share')), findsOneWidget);
      expect(find.byIcon(Icons.person_rounded), findsOneWidget, reason: 'no photo → a placeholder');
      await _teardown(tester);
    });

    testWidgets('expired papers / not approved / no expiry date', (tester) async {
      await card(tester, {...base, 'validTill': '2025-01-01'});
      expect(find.text('DOCUMENTS EXPIRED'), findsOneWidget);
      await _teardown(tester);
      await card(tester, {...base, 'approved': false, 'status': 'pending', 'validTill': null});
      expect(find.text('NOT APPROVED'), findsOneWidget);
      expect(find.text('While documents are valid'), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ 2. Ride preferences: one service, the vehicle's own services ═════════
  group('ride preferences', () {
    final types = {'types': [
      {'name': 'Bike', 'services': ['taxi', 'delivery']},
      {'name': 'Auto', 'services': ['taxi', 'parcel', 'rental']},
      {'name': 'Cab', 'services': ['taxi', 'rental', 'outstation', 'hire_driver']},
    ]};

    test('vehicle services, the default pick and the saved body', () {
      final t = [for (final x in types['types']!) Map<String, dynamic>.from(x)];
      expect(servicesForVehicle(t, 'Bike'), {'taxi', 'delivery'});
      expect(servicesForVehicle(t, ' auto '), {'taxi', 'delivery', 'rental'}, reason: '"parcel" is the parcel service');
      expect(servicesForVehicle(t, 'Truck'), isNull, reason: 'unknown type → nothing hidden');
      expect(servicesForVehicle(t, ''), isNull);
      expect(defaultSingleService({'acceptsRental': true}, (_) => true), 'taxi');
      expect(defaultSingleService({'acceptsDelivery': true, 'allowTaxi': false}, (k) => k != 'taxi'), 'delivery');
      final b = singleServiceBody('delivery');
      expect(b['activeService'], 'delivery');
      expect(b['activeServices'], ['delivery']);
      expect([b['acceptsRental'], b['acceptsOutstation'], b['acceptsHireDriver'], b['acceptsDelivery']], [false, false, false, true]);
      expect(activeServiceOf({'activeService': 'bus'}), isNull);
    });

    _Api api(Map<String, dynamic> driver, {bool echoActive = true}) => (r) {
          if (r.url.path.endsWith('/ride-preferences')) return _json({'preferences': []});
          if (r.url.path.endsWith('/vehicles/types')) return _json(types);
          if (r.url.path.endsWith('/auth/driver/profile')) return _json({'driver': driver});
          if (r.url.path.endsWith('/auth/driver/preferences') && r.method == 'POST') {
            final b = _body(r);
            return _json({'success': true, 'preferences': {...b, if (!echoActive) 'activeService': null}});
          }
          return null;
        };
    Finder card(String k) => find.byKey(ValueKey('svc_card_$k'));
    Finder mark(String k, IconData i) => find.descendant(of: card(k), matching: find.byIcon(i));

    testWidgets('a Bike sees Taxi + Parcel only; both can be on; Save sends both', (tester) async {
      _phone(tester, const Size(420, 1400));
      // The shared profile home's "Ride preferences" card reads.
      final dp = DriverProvider()..setData({'_id': 'd1', 'activeService': 'taxi'});
      await _withApi(api({'_id': 'd1', 'selectedVehicleTypeName': 'Bike', 'activeService': 'taxi'}), () async {
        await tester.pumpWidget(_app(const PreferencesPage(), dp: dp));
        await _pumpFor(tester);
        expect(find.text('Ride preferences'), findsOneWidget);
        expect(card('taxi'), findsOneWidget);
        expect(card('delivery'), findsOneWidget);
        for (final k in ['rental', 'outstation', 'hire_driver']) {
          expect(card(k), findsNothing, reason: k);
        }
        expect(mark('taxi', Icons.check_box_rounded), findsOneWidget);
        expect(find.text('All changes saved'), findsOneWidget);
        await tester.tap(card('delivery'));
        await tester.pump();
        expect(mark('delivery', Icons.check_box_rounded), findsOneWidget);
        expect(mark('taxi', Icons.check_box_rounded), findsOneWidget, reason: 'several: taxi stays on');
        expect(find.text('You have unsaved changes'), findsOneWidget);
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        final b = _body(_calls('POST', '/auth/driver/preferences').single);
        expect(b['activeServices'], ['taxi', 'delivery']);
        expect(b.containsKey('activeService'), isFalse, reason: 'only when exactly one is on');
        expect(b['acceptsDelivery'], isTrue);
        expect([b['acceptsRental'], b['acceptsOutstation'], b['acceptsHireDriver']], [false, false, false]);
        expect(find.text('All changes saved'), findsOneWidget);
        expect(dp.data!['activeServices'], ['taxi', 'delivery'], reason: 'home card updates without a reload');
        await _teardown(tester);
      });
    });

    testWidgets('a Cab: its four services; admin-disallowed is locked; an older save shows Taxi + its opt-ins', (tester) async {
      _phone(tester, const Size(420, 1400));
      await _withApi(api({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'acceptsRental': true, 'allowHireDriver': false}), () async {
        await tester.pumpWidget(_app(const PreferencesPage()));
        await _pumpFor(tester);
        for (final k in ['taxi', 'rental', 'outstation', 'hire_driver']) {
          expect(card(k), findsOneWidget, reason: k);
        }
        expect(card('delivery'), findsNothing);
        expect(mark('hire_driver', Icons.lock_rounded), findsOneWidget);
        await tester.tap(card('hire_driver'));
        await tester.pump();
        expect(mark('hire_driver', Icons.check_box_rounded), findsNothing);
        // No activeService: the server's older rule — Taxi plus the opted-in rental.
        expect(mark('taxi', Icons.check_box_rounded), findsOneWidget);
        expect(mark('rental', Icons.check_box_rounded), findsOneWidget);
        expect(mark('outstation', Icons.check_box_outline_blank_rounded), findsOneWidget);
        expect(find.text('All changes saved'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('the saved service no longer offered (vehicle changed) → a warning, Taxi put on, Save to keep it', (tester) async {
      _phone(tester, const Size(420, 1400));
      await _withApi(api({'_id': 'd1', 'selectedVehicleTypeName': 'Bike', 'activeService': 'rental'}), () async {
        await tester.pumpWidget(_app(const PreferencesPage()));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('prefs_lost')), findsOneWidget);
        expect(mark('taxi', Icons.check_box_rounded), findsOneWidget, reason: 'never none on');
        expect(find.text('You have unsaved changes'), findsOneWidget);
        expect(_calls('POST', '/auth/driver/preferences'), isEmpty, reason: 'nothing saved until Save');
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        expect(_body(_calls('POST', '/auth/driver/preferences').single)['activeService'], 'taxi');
        expect(find.byKey(const ValueKey('prefs_lost')), findsNothing);
        await _teardown(tester);
      });
    });

    testWidgets('the home sheet: each switch saves at once; the last one stays on', (tester) async {
      _phone(tester, const Size(420, 1400));
      final dp = DriverProvider()..setData({'_id': 'd1', 'activeService': 'taxi'});
      await _withApi(api({'_id': 'd1', 'selectedVehicleTypeName': 'Bike', 'activeService': 'taxi'}), () async {
        await tester.pumpWidget(_app(Scaffold(body: Builder(builder: (ctx) => Center(
          child: ElevatedButton(onPressed: () => showServicePrefsTopSheet(ctx), child: const Text('open')),
        ))), dp: dp));
        await tester.tap(find.text('open'));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('sheet_svc_taxi')), findsOneWidget);
        expect(find.byKey(const ValueKey('sheet_svc_rental')), findsNothing);
        Switch sw(String k) => tester.widget<Switch>(find.descendant(of: find.byKey(ValueKey('sheet_svc_$k')), matching: find.byType(Switch)));
        expect(sw('taxi').value, isTrue);
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('sheet_svc_delivery')), matching: find.byType(Switch)));
        await _pumpFor(tester);
        expect(_body(_calls('POST', '/auth/driver/preferences').single)['activeServices'], ['taxi', 'delivery']);
        expect((sw('taxi').value, sw('delivery').value), (true, true));
        expect(dp.data!['activeServices'], ['taxi', 'delivery'], reason: 'home card updates without a reload');
        // Taxi off → Parcel alone (sent as the one service too).
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('sheet_svc_taxi')), matching: find.byType(Switch)));
        await _pumpFor(tester);
        expect(_body(_calls('POST', '/auth/driver/preferences').last)['activeService'], 'delivery');
        expect(dp.data!['activeService'], 'delivery');
        // The last one on: stays on, a message, nothing sent.
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('sheet_svc_delivery')), matching: find.byType(Switch)));
        await _pumpFor(tester);
        expect(_calls('POST', '/auth/driver/preferences'), hasLength(2));
        expect(sw('delivery').value, isTrue);
        expect(find.text('Keep at least one service on'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ══ Hindi + "ride", never "trip" ═════════════════════════════════════════
  group('Hindi', () {
    test('hiAccount agrees with every other map; placeholders survive; no "trip"', () {
      final others = {'hiCore': hiCore, 'hiHome': hiHome, 'hiRide': hiRide, 'hiReg': hiReg};
      for (final e in hiAccount.entries) {
        for (final o in others.entries) {
          if (o.value.containsKey(e.key)) expect(o.value[e.key], e.value, reason: '${o.key}: ${e.key}');
        }
        expect(e.key.toLowerCase().contains('trip') && !e.key.contains('Round trip'), isFalse, reason: e.key);
        for (final m in RegExp(r'\{(\w+)\}').allMatches(e.key)) {
          expect(e.value, contains('{${m.group(1)}}'), reason: e.key);
        }
      }
    });

    testWidgets('earnings and Captain Pass in Hindi', (tester) async {
      addTearDown(() => L10n.debugSet('en'));
      L10n.debugSet('hi');
      _phone(tester);
      await _withApi((r) => r.url.path.endsWith('/auth/driver/subscription')
          ? _json({'current': {'active': false}, 'history': [], 'plans': [], 'walletBalance': 0})
          : null, () async {
        await tester.pumpWidget(_app(const SubscriptionPage()));
        await _pumpFor(tester);
        expect(find.text('कैप्टन पास'), findsWidgets);
        expect(find.text('Captain Pass'), findsNothing);
        await _teardown(tester);
      });
      await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_taxi()))));
      await tester.pump();
      expect(find.text('राइड की जानकारी'), findsOneWidget);
      expect(find.text('कुल किराया'), findsOneWidget);
      expect(find.text('इनवॉइस डाउनलोड करें'), findsOneWidget);
    });
  });
}
