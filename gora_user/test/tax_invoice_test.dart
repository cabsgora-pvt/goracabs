import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/invoice_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/invoice_pdf.dart';
import 'package:customer_app/utils/tax_invoice.dart';

import 'pdf_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Tax invoice PDF: company + GSTIN from the server (old text as fallback), a
// stable invoice number, the receipt's own fare lines (never recomputed), and
// the GST-inclusive split — taxable + CGST + SGST adding up to the total to the
// paisa — or "inclusive of all applicable taxes" at 0 %.
// ─────────────────────────────────────────────────────────────────────────────

ByteData _font(String name) => ByteData.sublistView(File('assets/fonts/$name').readAsBytesSync());

Widget _app(Widget child, {ThemeData? theme}) => MultiProvider(
  providers: [
    ChangeNotifierProvider(create: (_) => UserProvider()),
    ChangeNotifierProvider(create: (_) => ThemeProvider()),
  ],
  child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: child),
);

TaxInvoice _sample({InvoiceCompany? company, int total = 172, List<InvoiceLine>? lines}) => TaxInvoice(
  company: company ?? const InvoiceCompany(name: 'Gora Cabs & Travels Pvt Ltd', gstin: '08ABCDE1234F1Z5',
      address: 'Airforce Area, Jodhpur 342011', sac: '996412', gstPercent: 5),
  invoiceNo: 'GC-20261014-00ABCD',
  invoiceDate: DateTime.parse('2026-10-14T13:02:00Z'),
  rideId: '66f0c0ffee0000000000abcd',
  riderName: 'Priya Bhandari',
  driverName: 'Ramesh Choudhary',
  vehicleNumber: 'RJ19 TA 4521',
  vehicleModel: 'Maruti Dzire',
  vehicleType: 'Prime Sedan',
  serviceLabel: 'Ride',
  pickup: 'Paota C Road, Jodhpur',
  drop: 'Jodhpur Railway Station',
  stops: const ['Sardarpura'],
  distanceKm: 6.4,
  durationMin: 27,
  lines: lines ?? const [
    InvoiceLine('Ride (Prime Sedan) · 6.4 km', 142),
    InvoiceLine('Waiting charge', 10),
    InvoiceLine('Tip', 20),
    InvoiceLine('Coupon (SAVE40)', 40, kind: InvoiceLineKind.discount),
  ],
  couponCode: 'SAVE40',
  tip: 20,
  totalLabel: 'Total Paid',
  totalShown: total,
  invoiceTotal: total,
  paymentLine: 'CASH · Paid',
  statusLine: '',
);

void main() {
  group('GstSplit (fare is GST-inclusive)', () {
    test('₹172 at 5 %: 163.80 + 4.10 + 4.10', () {
      final g = GstSplit.inclusive(172, 5);
      expect(g.hasBreakdown, isTrue);
      expect((g.taxablePaise, g.cgstPaise, g.sgstPaise, g.totalPaise), (16380, 410, 410, 17200));
      expect(g.halfRate, 2.5);
    });

    test('0 % (or no server rate): no split, the total is all taxable', () {
      final g = GstSplit.inclusive(172, 0);
      expect(g.hasBreakdown, isFalse);
      expect((g.taxablePaise, g.cgstPaise, g.sgstPaise), (17200, 0, 0));
    });

    test('every total and rate: parts add up exactly, CGST = SGST, taxable within a paisa of total/(1+r)', () {
      for (final r in [0.25, 1, 3, 5, 12, 18, 28]) {
        for (var t = 0; t <= 3000; t += 7) {
          final g = GstSplit.inclusive(t, r);
          expect(g.taxablePaise + g.cgstPaise + g.sgstPaise, t * 100, reason: '$t @ $r');
          expect(g.cgstPaise, g.sgstPaise);
          expect((g.taxablePaise - t * 100 / (1 + r / 100)).abs(), lessThanOrEqualTo(1.0), reason: '$t @ $r');
        }
      }
    });
  });

  group('invoice number', () {
    test('booking date in IST + last six of the ride id', () {
      expect(invoiceNumberFor('66f0c0ffee0000000000abcd', DateTime.parse('2026-10-14T12:35:00Z')), 'GC-20261014-00ABCD');
      // 20:00 UTC is 01:30 the next day in India.
      expect(invoiceNumberFor('66f0c0ffee0000000000abcd', DateTime.parse('2026-10-14T20:00:00Z')), 'GC-20261015-00ABCD');
      expect(invoiceNumberFor('66f0c0ffee0000000000abcd', null), 'GC-00ABCD');
    });

    test('the same ride gives the same number whatever the phone time zone', () {
      final utc = DateTime.parse('2026-10-14T19:00:00Z');
      expect(invoiceNumberFor('abc123def456', utc), invoiceNumberFor('abc123def456', utc.toLocal()));
    });
  });

  group('company', () {
    test('nothing from the server → the text the invoice always printed, no GST split', () {
      for (final c in [null, 'x', <String, dynamic>{}]) {
        final co = InvoiceCompany.fromConfig(c);
        expect(co.name, InvoiceCompany.fallbackName);
        expect(co.address, InvoiceCompany.fallbackAddress);
        expect(co.sac, '996412');
        expect(co.gstPercent, 0);
      }
    });

    test('server values win field by field; a rate outside 0–28 is ignored', () {
      final co = InvoiceCompany.fromConfig({'name': ' QA Legal ', 'gstin': '08abcde1234f1z5', 'address': '', 'gstPercent': 5, 'sac': '996412'});
      expect((co.name, co.gstin, co.address, co.gstPercent), ('QA Legal', '08ABCDE1234F1Z5', InvoiceCompany.fallbackAddress, 5));
      expect(InvoiceCompany.fromConfig({'gstPercent': 40}).gstPercent, 0);
      expect(InvoiceCompany.fromConfig({'gstPercent': '5'}).gstPercent, 0);
    });

    test('legalName is read when name is missing; no GSTIN set → none, never a made-up one', () {
      final co = InvoiceCompany.fromConfig({'legalName': 'Gora Cabs & Travels Pvt Ltd', 'gstin': ' ', 'gstPercent': 5});
      expect(co.name, 'Gora Cabs & Travels Pvt Ltd');
      expect(co.gstin, isEmpty);
      expect(InvoiceCompany.fromConfig(null).gstin, isEmpty);
      expect(InvoiceCompany.fromConfig({'name': 'A', 'legalName': 'B'}).name, 'A', reason: 'name wins, as before');
    });
  });

  test('money in Indian grouping', () {
    expect(inrAmount(12345670), '1,23,456.70');
    expect(inrAmount(17200), '172.00');
    expect(inrAmount(99), '0.99');
    expect(inrAmount(100000), '1,000.00');
    expect(inrAmount(1000000000), '1,00,00,000.00');
  });

  group('PDF', () {
    test('the embedded Roboto has ₹ (so amounts are not printed "Rs.")', () {
      expect(InvoicePdf.hasRupee(_font('Roboto-Regular.ttf')), isTrue);
      expect(InvoicePdf.hasRupee(_font('Roboto-Bold.ttf')), isTrue);
      expect(InvoicePdf.hasRupee(ByteData(16)), isFalse);
    });

    test('builds an A4 PDF with the font embedded (GST and 0 % versions)', () async {
      final out = Platform.environment['INVOICE_PDF_OUT'];
      for (final (name, inv) in [
        ('gst5', _sample()),
        ('gst0', _sample(company: InvoiceCompany.fallback)),
        ('long', _sample(lines: [for (var i = 0; i < 60; i++) InvoiceLine('Line $i', i)])),
      ]) {
        final bytes = await InvoicePdf.build(inv, regular: _font('Roboto-Regular.ttf'), bold: _font('Roboto-Bold.ttf'));
        expect(latin1.decode(bytes.sublist(0, 5)), '%PDF-', reason: name);
        expect(bytes.length, greaterThan(10000), reason: '$name: fonts embedded');
        // Saved for a look with a PDF reader: INVOICE_PDF_OUT=<dir> flutter test …
        if (out != null) File('$out/invoice-$name.pdf').writeAsBytesSync(bytes);
      }
    });

    test('saveAndShare writes <invoice no>.pdf to the documents folder and shares that file', () async {
      final dir = await Directory.systemTemp.createTemp('gora-invoice');
      addTearDown(() => dir.delete(recursive: true));
      final shared = <(String, String)>[];
      final oldDir = InvoicePdf.directory, oldShare = InvoicePdf.share;
      addTearDown(() { InvoicePdf.directory = oldDir; InvoicePdf.share = oldShare; });
      InvoicePdf.directory = () async => dir;
      InvoicePdf.share = (path, subject) async => shared.add((path, subject));
      TestWidgetsFlutterBinding.ensureInitialized();
      final file = await InvoicePdf.saveAndShare(_sample());
      expect(file.path.endsWith('Gora-Invoice-GC-20261014-00ABCD.pdf'), isTrue, reason: file.path);
      expect(latin1.decode(file.readAsBytesSync().sublist(0, 5)), '%PDF-');
      expect(shared, [(file.path, 'Gora Cabs tax invoice GC-20261014-00ABCD')]);
    });

    // Item 3: no phone number of the rider or the driver anywhere on the
    // invoice, and the company's GSTIN when the admin has set one. Read back
    // from the PDF itself (its text through the fonts' ToUnicode maps).
    Future<String> textOf(TaxInvoice inv) async =>
        pdfText(await InvoicePdf.build(inv, regular: _font('Roboto-Regular.ttf'), bold: _font('Roboto-Bold.ttf')));

    test('the PDF text: legal name, address and GSTIN; no phone number, no "Phone" row', () async {
      final t = await textOf(_sample());
      expect(t, contains('TAX INVOICE'), reason: 'the extractor reads the PDF');
      expect(t, contains('Priya Bhandari'));
      expect(t, contains('Gora Cabs & Travels Pvt Ltd'));
      expect(t, contains('Airforce Area, Jodhpur 342011'));
      expect(t, contains('GSTIN: 08ABCDE1234F1Z5'));
      expect(indianMobileRe.hasMatch(t), isFalse, reason: t);
      expect(t, isNot(contains('9876500000')));
      expect(RegExp(r'\b(Phone|Mobile|Contact)\b', caseSensitive: false).hasMatch(t), isFalse, reason: t);
    });

    test('no GSTIN set → no GSTIN line at all (and still no phone)', () async {
      final t = await textOf(_sample(company: InvoiceCompany.fromConfig({'name': 'QA Legal Pvt Ltd', 'address': 'QA Road', 'gstPercent': 5})));
      expect(t, contains('QA Legal Pvt Ltd'));
      expect(t, isNot(contains('GSTIN')));
      expect(indianMobileRe.hasMatch(t), isFalse, reason: t);
    });
  });

  group('invoice screen → PDF', () {
    setUp(() => SharedPreferences.setMockInitialValues({'user_token': 'rider-token'}));

    Map<String, dynamic> fullRide() => {
      '_id': '66f0c0ffee0000000000abcd',
      'status': 'completed', 'service': 'taxi', 'vehicleType': 'Prime Sedan',
      'pickupAddress': 'Paota C Road, Jodhpur', 'dropAddress': 'Jodhpur Railway Station',
      'stops': [{'address': 'Sardarpura'}],
      'distance': 6.4, 'duration': 22, 'fare': 142, 'tip': 20, 'waitingChargeTotal': 10, 'totalFare': 172,
      'couponCode': 'SAVE40', 'couponDiscount': 40,
      'paymentMode': 'cash', 'paymentStatus': 'paid',
      'createdAt': '2026-10-14T12:35:00.000Z',
      'startedAt': '2026-10-14T12:40:00.000Z',
      'completedAt': '2026-10-14T13:02:00.000Z',
      'rider': {'id': 'u1', 'name': 'Priya Bhandari', 'phone': '9876500000'},
      'riderPhone': '9876500000',
      'driverPhone': '+91 98123 45678',
      'driver': {'name': 'Ramesh Choudhary', 'vehicleModel': 'Maruti Dzire', 'vehicleNumber': 'RJ19 TA 4521', 'phone': '9812345678'},
    };

    Future<List<TaxInvoice>> open(WidgetTester tester, {Map<String, dynamic>? company, Size size = const Size(390, 900), ThemeData? theme}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final made = <TaxInvoice>[];
      final old = InvoicePdf.download;
      addTearDown(() => InvoicePdf.download = old);
      InvoicePdf.download = (inv) async => made.add(inv);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const InvoiceScreen(ride: {'id': '66f0c0ffee0000000000abcd', 'service': 'taxi', 'total': 172}), theme: theme));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.tap(find.byKey(const ValueKey('invoice-download-pdf')));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // Down to the footer (the list builds lazily).
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
        await tester.pump(const Duration(milliseconds: 300));
      }, () => MockClient((req) async {
        if (req.url.path.endsWith('/rides/66f0c0ffee0000000000abcd')) return http.Response(jsonEncode(fullRide()), 200);
        if (req.url.path.endsWith('/app-config')) {
          return http.Response(jsonEncode({'config': {'app': 'user', 'company': ?company}}), 200);
        }
        return http.Response('{}', 200);
      }));
      return made;
    }

    testWidgets('Download PDF hands over the receipt’s own lines, the server company and a stable number', (tester) async {
      final made = await open(tester, company: {
        'name': 'QA Legal Pvt Ltd', 'gstin': '08ABCDE1234F1Z5', 'address': 'QA Road, Jodhpur', 'sac': '996412', 'gstPercent': 5,
      });
      expect(find.text('Download PDF'), findsOneWidget);
      expect(find.byKey(const ValueKey('invoice-share-text')), findsOneWidget, reason: 'the text share stays');
      expect(made, hasLength(1));
      final inv = made.single;
      expect(inv.invoiceNo, 'GC-20261014-00ABCD');
      expect(inv.company.name, 'QA Legal Pvt Ltd');
      expect(inv.company.gstin, '08ABCDE1234F1Z5');
      expect(inv.riderName, 'Priya Bhandari');
      expect((inv.driverName, inv.vehicleNumber, inv.vehicleType), ('Ramesh Choudhary', 'RJ19 TA 4521', 'Prime Sedan'));
      expect(inv.stops, ['Sardarpura']);
      expect(inv.durationMin, 22, reason: 'started 12:40, done 13:02');
      expect(inv.lines.map((l) => l.toString()).toList(), [
        'Ride (Prime Sedan) · 6.4 km: 142',
        'Waiting charge: 10',
        'Tip: 20',
        'Coupon (SAVE40): -40',
      ]);
      // The screen shows exactly these rows and this total.
      for (final t in ['Ride (Prime Sedan) · 6.4 km', 'Waiting charge', 'Tip', 'Coupon (SAVE40)', '-₹40', 'Total Paid', '₹132']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect((inv.totalLabel, inv.totalShown, inv.invoiceTotal), ('Total Paid', 132, 132));
      // GST is on the ride fare only: the ₹20 tip (the driver's) is outside it.
      expect((inv.outsideGst, inv.gstBase), (20, 112));
      final g = inv.gst;
      expect((g.taxablePaise, g.cgstPaise, g.sgstPaise), (10666, 267, 267));
      expect(g.taxablePaise + g.cgstPaise + g.sgstPaise, 11200);
      // The screen footer shows the server's company and GSTIN.
      expect(find.text('QA Legal Pvt Ltd, QA Road, Jodhpur'), findsOneWidget);
      expect(find.text('GSTIN: 08ABCDE1234F1Z5'), findsOneWidget);
    });

    testWidgets('an old server (no company) → the old company text and no GST split', (tester) async {
      final made = await open(tester);
      expect(made.single.company.name, InvoiceCompany.fallbackName);
      expect(made.single.gst.hasBreakdown, isFalse);
      expect(find.textContaining(InvoiceCompany.fallbackAddress), findsOneWidget);
      expect(find.textContaining('GSTIN'), findsNothing, reason: 'no GSTIN set → none shown');
    });

    // Every piece of text on the screen, from Text and RichText alike.
    List<String> screenTexts(WidgetTester tester) => [
          for (final w in tester.widgetList(find.byWidgetPredicate((w) => w is Text || w is RichText)))
            if (w is Text) w.data ?? w.textSpan?.toPlainText() ?? '' else (w as RichText).text.toPlainText(),
        ];

    testWidgets('no phone number of the rider or the driver on the screen or in the PDF it makes', (tester) async {
      final made = await open(tester, company: {'name': 'QA Legal Pvt Ltd', 'gstin': '08ABCDE1234F1Z5', 'address': 'QA Road', 'gstPercent': 5});
      final shown = screenTexts(tester).join('\n');
      expect(shown, contains('Priya Bhandari'.toUpperCase()), reason: 'the rider is named');
      expect(shown, contains('GSTIN: 08ABCDE1234F1Z5'));
      for (final p in ['9876500000', '98123', '9812345678']) {
        expect(shown, isNot(contains(p)));
      }
      expect(indianMobileRe.hasMatch(shown), isFalse, reason: shown);
      // The PDF built from what the screen handed over.
      final t = await tester.runAsync(() async =>
          pdfText(await InvoicePdf.build(made.single, regular: _font('Roboto-Regular.ttf'), bold: _font('Roboto-Bold.ttf'))));
      expect(t, contains('GSTIN: 08ABCDE1234F1Z5'));
      expect(t, contains('Ramesh Choudhary'));
      expect(indianMobileRe.hasMatch(t!), isFalse, reason: t);
    });

    testWidgets('320 px, dark, Hindi: no overflow, GSTIN shown, still no phone', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      await open(tester,
          company: {'name': 'QA Legal Pvt Ltd', 'gstin': '08ABCDE1234F1Z5', 'address': 'QA Road', 'gstPercent': 5},
          size: const Size(320, 640), theme: AppTheme.darkTheme);
      expect(tester.takeException(), isNull);
      // A long (Hindi) screen at 320 px: down to the footer.
      // (The list bounces past its end on a drag: let it settle back.)
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull);
      final shown = screenTexts(tester).join('\n');
      expect(shown, contains('GSTIN: 08ABCDE1234F1Z5'));
      expect(indianMobileRe.hasMatch(shown), isFalse, reason: shown);
    });
  });
}
