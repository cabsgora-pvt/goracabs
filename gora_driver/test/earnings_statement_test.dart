import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/earnings/bloc/earnings_bloc.dart';
import 'package:gora_driver/features/earnings/pages/earnings_page.dart';
import 'package:gora_driver/features/earnings/statement.dart';
import 'package:gora_driver/features/history/ride_invoice.dart' show InvoiceCompany;
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';

import 'pdf_text.dart';

// The monthly earnings statement (Earnings → "Download statement").
//
// fixtures/earnings_statement_reconcile.json is written by the server's own
// test (goraadmin/scripts/test-go-home-statement.js, WRITE_FIXTURE=1): for
// one driver's November 2026 — rides on both sides of IST midnight, a tip, a
// toll, parking, an outstation toll, an incentive, a Captain Pass, wallet
// moves — it holds what GET /rides/driver/earnings returns for 1–30 Nov (the
// Earnings screen) and what GET /rides/driver/earnings/statement?month=2026-11
// returns. Here the app's own Earnings view of the first must show the same
// money as the statement, and the PDF must carry it.

final Map<String, dynamic> _fixture =
    jsonDecode(File('test/fixtures/earnings_statement_reconcile.json').readAsStringSync()) as Map<String, dynamic>;
Map<String, dynamic> get _statementJson => Map<String, dynamic>.from(_fixture['statement'] as Map);
EarningsStatement get _statement => EarningsStatement.fromJson(_statementJson);

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

void _screen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget home, {bool dark = false}) => ChangeNotifierProvider<DriverProvider>.value(
      value: DriverProvider(),
      child: MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: home,
      ),
    );

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// The download reads assets and writes a file (real time) and continues in
/// the test's fake time: give each its turn until [done], then settle.
Future<void> _realWork(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 150 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A button that opens the month sheet, as the Earnings app bar does.
Widget _opener(DateTime now) => Scaffold(
      body: Builder(
        builder: (c) => Center(
          child: TextButton(key: const ValueKey('open'), onPressed: () => showStatementSheet(c, now: now), child: const Text('open')),
        ),
      ),
    );

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

Color? _fill(Element e) {
  final w = e.widget;
  Color? c;
  if (w is ColoredBox) c = w.color;
  if (w is DecoratedBox && w.decoration is BoxDecoration) c = (w.decoration as BoxDecoration).color;
  if (w is Material && w.type != MaterialType.transparency) {
    final theme = Theme.of(e);
    c = w.color ?? (w.type == MaterialType.card ? theme.cardColor : theme.canvasColor);
  }
  if (c == null || c.a < 0.9) return null;
  return c;
}

List<String> _darkProblems(WidgetTester tester) {
  final out = <String>[];
  for (final e in tester.allElements) {
    final c = _fill(e);
    final ro = e.renderObject;
    if (c != null && c.toARGB32() == 0xFFFFFFFF && ro is RenderBox && ro.hasSize && ro.size.width >= 150 && ro.size.height >= 100) {
      out.add('white slab ${e.widget.runtimeType} ${ro.size}');
    }
    final w = e.widget;
    if (w is! RichText || ro is! RenderBox || !ro.hasSize || ro.size.isEmpty) continue;
    final text = w.text.toPlainText().trim();
    final color = w.text.style?.color;
    if (text.isEmpty || color == null || color.a < 0.3) continue;
    Color? bg;
    e.visitAncestorElements((a) {
      bg = _fill(a);
      return bg == null;
    });
    if (bg != null && _contrast(color, bg!) < 3.0) out.add('unreadable "$text"');
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  // ══ The statement = the Earnings screen for the same month ═══════════════
  group('reconciles with the Earnings screen', () {
    test('November 2026: the Earnings view of 1–30 Nov shows the same money as the statement', () {
      final now = DateTime.parse(_fixture['now'] as String);
      expect(_fixture['month'], '2026-11');
      final period = EarningsPeriod.month(DateTime(2026, 11, 1), now);
      expect((period.queryFrom, period.queryTo), (_statement.from, _statement.to), reason: 'the same days are asked for');
      final view = earningsViewFrom(Map<String, dynamic>.from(_fixture['earnings'] as Map), period)!;
      final t = view.totals;
      final s = _statement;
      expect(t.amount, s.rideEarnings, reason: 'ride earnings');
      expect(t.rides, s.rides);
      expect(t.commission, s.sum('commission'));
      expect(t.tips, s.sum('tips'));
      expect(t.cash, s.sum('cash'));
      expect(t.online, s.sum('online'));
      expect(t.incentive, s.incentives);
      expect(t.total, s.totalEarnings, reason: 'the big green number = total earnings');
      expect(t.distanceKm, s.sum('distanceKm'));
      expect(t.durationMin, s.sum('durationMin'));
      // Day by day too.
      final chart = {for (final d in view.chart) d.date: d};
      expect(s.days, hasLength(30));
      for (final d in s.days) {
        final c = chart[d.s('date')]!;
        expect((c.amount, c.rides, c.commission, c.tips, c.incentive),
            (d.n('earnings'), d.n('rides'), d.n('commission'), d.n('tips'), d.n('incentive')), reason: d.s('date'));
      }
      // The figures a person checks by hand (see the server test's fixture).
      expect((s.rides, s.rideEarnings, s.incentives, s.totalEarnings, s.netEarnings), (5, 2480, 200, 2680, 2445));
    });

    test("the statement's own sums hold: billed, fares, net, services, wallet", () {
      final s = _statement;
      expect(s.sum('grossFares'), s.rideEarnings + s.sum('commission'));
      expect(s.sum('fares'), s.sum('grossFares') - s.sum('tips') - s.sum('tolls') - s.sum('parking'));
      expect(s.totalEarnings, s.rideEarnings + s.incentives);
      expect(s.netEarnings, s.totalEarnings - s.sum('captainPass'));
      expect(s.sum('cash') + s.sum('online'), s.rideEarnings);
      for (final k in ['rides', 'grossFares', 'commission', 'tips', 'tolls', 'parking', 'cash', 'online']) {
        expect(s.services.fold<num>(0, (a, r) => a + r.n(k)), s.sum(k), reason: 'services add up: $k');
      }
      expect(s.services.fold<num>(0, (a, r) => a + r.n('earnings')), s.rideEarnings);
      expect(s.passes.fold<num>(0, (a, p) => a + p.n('total')), s.sum('captainPass'));
      expect(s.walletLines.fold<num>(0, (a, l) => a + l.n('credit')), s.wallet['credits']);
      expect(s.walletLines.fold<num>(0, (a, l) => a + l.n('debit')), s.wallet['debits']);
      expect(s.activeDays.map((d) => d.s('date')), ['2026-11-01', '2026-11-10', '2026-11-15', '2026-11-20', '2026-11-30']);
    });

    test('the summary lines, in order, with their signs', () {
      final lines = statementSummaryLines(_statement);
      expect([for (final l in lines) (l.$1, l.$2, l.$3)], [
        ('Ride fares', 2662, ''),
        ('Tips from riders', 30, '+'),
        ('Tolls (passed through, no commission)', 15, '+'),
        ('Parking (passed through, no commission)', 40, '+'),
        ('Total billed', 2747, '='),
        ('Gora commission', 267, '−'),
        ('Ride earnings', 2480, '='),
        ('  Cash rides', 2080, 'i'),
        ('  Online / wallet rides', 400, 'i'),
        ('Incentives', 200, '+'),
        ('Total earnings', 2680, '='),
        ('Captain Pass purchases', 235, '−'),
        ('Net earnings', 2445, '='),
        ('Outstation tolls repaid in hand (not earnings)', 120, 'i'),
      ]);
      // A quiet month: no tips / tolls / pass lines.
      final quiet = EarningsStatement.fromJson({'month': '2026-10', 'from': '2026-10-01', 'to': '2026-10-31', 'summary': {}});
      expect(statementSummaryLines(quiet).map((l) => l.$1),
          ['Ride fares', 'Total billed', 'Gora commission', 'Ride earnings', '  Cash rides', '  Online / wallet rides', 'Incentives', 'Total earnings', 'Net earnings']);
    });
  });

  // ══ Months, names, money ═════════════════════════════════════════════════
  group('months and money', () {
    test('the last 12 IST months, newest first (IST midnight decides the month)', () {
      final m = statementMonthsFor(DateTime.utc(2026, 12, 17, 6));
      expect(m, hasLength(12));
      expect(m.first, '2026-12');
      expect(m.last, '2026-01');
      expect(m[1], '2026-11');
      expect(statementMonthsFor(DateTime.utc(2026, 11, 30, 18, 29)).first, '2026-11', reason: '23:59 IST on 30 Nov');
      expect(statementMonthsFor(DateTime.utc(2026, 11, 30, 18, 31)).first, '2026-12', reason: '00:01 IST on 1 Dec');
      expect(statementMonthsFor(DateTime.utc(2026, 2, 10)).last, '2025-03', reason: 'across a year');
      expect(statementMonthEnglish('2026-11'), 'November 2026');
      expect(statementMonthLabel('2026-11'), 'Nov 2026');
      L10n.debugSet('hi');
      expect(statementMonthEnglish('2026-11'), 'November 2026', reason: 'the PDF stays English');
      expect(statementMonthLabel('2026-11'), isNot('Nov 2026'), reason: 'the list is in Hindi');
      expect(statementFileName('2026-11'), 'Gora_earnings_statement_2026-11.pdf');
    });

    test('₹ with Indian groups, paise only when there are any', () {
      expect([statementRupees(0), statementRupees(235), statementRupees(2445), statementRupees(123456), statementRupees(199.5), statementRupees(12.345), statementRupees(-45), statementRupees(99.999)],
          ['₹0', '₹235', '₹2,445', '₹1,23,456', '₹199.50', '₹12.35', '-₹45', '₹100']);
    });
  });

  // ══ The PDF ══════════════════════════════════════════════════════════════
  group('PDF', () {
    testWidgets('Gora Captain header, the captain, every section, in English even in Hindi', (tester) async {
      L10n.debugSet('hi');
      final bytes = (await tester.runAsync(() => buildStatementPdf(_statement, company: const InvoiceCompany(name: 'Gora Mobility Pvt Ltd', gstin: '24ABCDE1234F1Z5'))))!;
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(latin1.decode(bytes, allowInvalid: true), contains('Roboto'), reason: 'the ₹-capable font is embedded');
      final text = pdfText(bytes);
      for (final s in [
        'GORA CAPTAIN', 'Gora Mobility Pvt Ltd', 'GSTIN: 24ABCDE1234F1Z5', 'EARNINGS STATEMENT', 'November 2026', '1 Nov 2026 – 30 Nov 2026',
        'GH Statement Captain', 'GC-004321', 'GJ01AB1234', 'Ahmedabad', '5 · 160.2 km',
        'Summary', 'Ride fares', '₹2,662', 'Total billed', '₹2,747', 'Gora commission', '− ₹267', 'Ride earnings', '₹2,480',
        'Incentives', '+ ₹200', 'Total earnings', '₹2,680', 'Captain Pass purchases', '− ₹235', 'Net earnings', '₹2,445',
        'Outstation tolls repaid in hand (not earnings)', '₹120',
        'Rides by service', 'Taxi', 'Parcel', 'Outstation', '₹647',
        'Captain Pass purchases', 'Weekly Pass', '₹199', '₹36', '₹235 (wallet)', '5 Nov 2026',
        'Wallet', 'Withdrawals requested', '₹800', 'Withdrawals returned', '₹500', '₹1,010', '₹1,055',
        'Withdrawals this month (requested, less any returned): ₹300',
        'Day by day', '1 Nov 2026', '15 Nov 2026', '30 Nov 2026',
        'Gora Captain · page 1 of',
      ]) {
        expect(text, contains(s), reason: s);
      }
      expect(text.contains('trip') || text.contains('Trip'), isFalse);
      expect(text, isNot(contains('2 Nov 2026')), reason: 'days without rides are left out');
    });

    testWidgets('a month with nothing in it still makes a statement', (tester) async {
      final empty = EarningsStatement.fromJson({'month': '2026-10', 'from': '2026-10-01', 'to': '2026-10-31', 'summary': {}, 'days': [], 'wallet': {'lines': []}});
      final text = pdfText((await tester.runAsync(() => buildStatementPdf(empty)))!);
      expect(text, contains('October 2026'));
      expect(text, contains('Gora Cabs'), reason: 'the company name falls back');
      expect(text, contains('No rides this month.'));
      expect(text, contains('No wallet entries this month.'));
      expect(text, contains('Net earnings'));
    });
  });

  // ══ Download ═════════════════════════════════════════════════════════════
  group('download', () {
    late Directory dir;
    late List<MethodCall> shared;
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const pp = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    setUp(() {
      dir = Directory.systemTemp.createTempSync('gora_stmt_');
      shared = [];
      m.setMockMethodCallHandler(pp, (c) async => dir.path);
      m.setMockMethodCallHandler(share, (c) async {
        shared.add(c);
        return 'dev.fluttercommunity.plus/share/success';
      });
    });
    tearDown(() {
      m.setMockMethodCallHandler(pp, null);
      m.setMockMethodCallHandler(share, null);
      dir.deleteSync(recursive: true);
    });

    testWidgets('Earnings → "Download statement" → a month → the PDF in documents, then the share sheet', (tester) async {
      _screen(tester, const Size(400, 900));
      final asked = <Uri>[];
      final api = MockClient((r) async {
        if (r.url.path.endsWith('/rides/driver/earnings/statement')) {
          asked.add(r.url);
          expect(r.headers['Authorization'], 'Bearer t');
          return _json(_statementJson);
        }
        if (r.url.path.endsWith('/rides/driver/earnings')) return _json(_fixture['earnings'] as Map);
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const EarningsPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('earn_statement')));
        await _pumpFor(tester);
        expect(find.text('Download statement'), findsOneWidget);
        final months = statementMonthsFor(DateTime.now());
        expect(find.byKey(ValueKey('statement_month_${months.first}')), findsOneWidget);
        expect(find.text('This month so far'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('statement_month_${months[1]}')));
        await _realWork(tester, () => shared.isNotEmpty);
        expect(asked.single.queryParameters['month'], months[1]);
        expect(find.byKey(const ValueKey('statement_busy')), findsNothing, reason: 'the spinner closes');
      }, () => api);
      final months = statementMonthsFor(DateTime.now());
      final f = File('${dir.path}${Platform.pathSeparator}Gora_earnings_statement_${months[1]}.pdf');
      expect(f.existsSync(), isTrue);
      expect(String.fromCharCodes(f.readAsBytesSync().take(5)), '%PDF-');
      expect(pdfText(f.readAsBytesSync()), contains('EARNINGS STATEMENT'));
      expect(shared.single.method, 'shareFiles');
      expect((shared.single.arguments as Map)['paths'], [f.path]);
      expect((shared.single.arguments as Map)['mimeTypes'], ['application/pdf']);
      await _teardown(tester);
    });

    testWidgets("the server's refusal is said in words, and nothing is saved", (tester) async {
      _screen(tester, const Size(400, 900));
      for (final (status, body, words) in [
        (400, {'error': 'Pick one of the last 12 months', 'code': 'BAD_MONTH'}, 'Statements are available for the last 12 months.'),
        (500, {'error': 'Server error'}, 'Could not make your statement. Please try again.'),
      ]) {
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(_opener(DateTime.utc(2026, 12, 17, 6))));
          await tester.tap(find.byKey(const ValueKey('open')));
          await _pumpFor(tester);
          await tester.tap(find.byKey(const ValueKey('statement_month_2026-11')));
          await _realWork(tester, () => find.text(words).evaluate().isNotEmpty);
          expect(find.text(words), findsOneWidget);
          expect(find.byKey(const ValueKey('statement_busy')), findsNothing);
        }, () => MockClient((r) async => _json(body, status)));
        await _teardown(tester);
      }
      expect(dir.listSync(), isEmpty);
      expect(shared, isEmpty);
    });
  });

  // ══ 320 px, Hindi, dark ══════════════════════════════════════════════════
  group('small phone, Hindi, dark', () {
    for (final dark in [false, true]) {
      testWidgets('the month sheet at 320 px in Hindi${dark ? ' (dark)' : ''}: no overflow${dark ? ', readable' : ''}', (tester) async {
        _screen(tester, const Size(320, 640));
        L10n.debugSet('hi');
        AppColors.dark = dark;
        await tester.pumpWidget(_app(_opener(DateTime.utc(2026, 12, 17, 6)), dark: dark));
        await tester.tap(find.byKey(const ValueKey('open')));
        await _pumpFor(tester);
        expect(find.text('स्टेटमेंट डाउनलोड करें'), findsOneWidget);
        expect(find.text('इस महीने अब तक'), findsOneWidget);
        expect(find.text(statementMonthLabel('2026-12')), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (dark) expect(_darkProblems(tester), isEmpty);
        // The list scrolls to the oldest month.
        await tester.scrollUntilVisible(find.byKey(const ValueKey('statement_month_2026-01')), 200);
        expect(tester.takeException(), isNull);
        await _teardown(tester);
      });
    }

    testWidgets('the Earnings app bar keeps both buttons at 320 px in Hindi', (tester) async {
      _screen(tester, const Size(320, 640));
      L10n.debugSet('hi');
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const EarningsPage()));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('earn_calendar')), findsOneWidget);
        expect(find.byKey(const ValueKey('earn_statement')), findsOneWidget);
        expect(find.byTooltip('स्टेटमेंट डाउनलोड करें'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, () => MockClient((r) async => _json(r.url.path.endsWith('/rides/driver/earnings') ? _fixture['earnings'] as Map : {})));
      await _teardown(tester);
    });
  });
}
