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
import 'package:gora_driver/features/history/pages/trip_detail_page.dart';
import 'package:gora_driver/features/history/ride_invoice.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';

import 'pdf_text.dart';

// Client item 3 (driver side): the ride invoice — Ride details on screen and
// the PDF its "Download invoice" makes — shows no phone number (neither the
// rider's nor the driver's) and shows Gora's legal name, address and GSTIN
// from GET /app-config?app=driver → company; no GSTIN set → no GSTIN line.
// The PDF is read back through its fonts' ToUnicode maps (test/pdf_text.dart).

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

final _sent = <http.Request>[];

Future<T> _withApi<T>(Map<String, dynamic>? company, Future<T> Function() body) => http.runWithClient(body, () => MockClient((req) async {
      _sent.add(req);
      if (req.url.path.endsWith('/app-config')) {
        return _json({'config': {if (company != null) 'company': company}, if (company != null) 'company': company});
      }
      return _json({});
    }));

const _gst = {'name': 'Gora Cabs & Travels Pvt Ltd', 'gstin': '08abcde1234f1z5', 'address': 'Airforce Area, Jodhpur', 'sac': '996412', 'gstPercent': 5};
const _noGst = {'name': 'Gora Cabs & Travels Pvt Ltd', 'gstin': '', 'address': 'Airforce Area, Jodhpur', 'gstPercent': 5};

/// A completed ride whose record carries every phone the server may send.
Map<String, dynamic> _ride({String id = '6b0965680795203cd3458bfe'}) => {
      '_id': id, 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab',
      'riderName': 'Rahul Mehta', 'riderPhone': '9876500000', 'userPhone': '+91 98765 00000',
      'rider': {'name': 'Rahul Mehta', 'phone': '9876500000'},
      'driverPhone': '9812345678', 'passengerPhone': '9825012345',
      'pickupAddress': 'Law Garden', 'dropAddress': 'Prahlad Nagar', 'stops': [{'address': 'CG Road'}],
      'distance': 7.4, 'duration': 21, 'fare': 200, 'tip': 20, 'totalFare': 220,
      'commissionAmount': 40, 'commissionPercent': 20, 'driverEarning': 180, 'paymentMode': 'cash', 'paymentStatus': 'paid',
      'createdAt': '2026-11-27T08:20:00Z', 'startedAt': '2026-11-27T08:35:00Z', 'completedAt': '2026-11-27T09:00:00Z',
    };

/// The driver, with the phone that must never reach the invoice.
DriverProvider _dp() => DriverProvider()
  ..setData({'_id': 'd1', 'name': 'Ramesh Kumar', 'phone': '9812345678', 'vehicleRegistrationNumber': 'rj19ca1234'});

Widget _app(Widget home, {ThemeData? theme}) => ChangeNotifierProvider<DriverProvider>.value(
      value: _dp(),
      child: MaterialApp(theme: theme ?? AppTheme.light, home: home),
    );

void _size(WidgetTester tester, Size size) {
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

/// Every piece of text on screen (Text and RichText).
String _screenText(WidgetTester tester) => [
      for (final w in tester.widgetList(find.byWidgetPredicate((w) => w is Text || w is RichText)))
        if (w is Text) w.data ?? w.textSpan?.toPlainText() ?? '' else (w as RichText).text.toPlainText(),
    ].join('\n');

Future<String> _pdfOf(Map<String, dynamic> company) async {
  final bytes = await buildRideInvoicePdf(RideRecord(_ride()),
      company: InvoiceCompany.fromJson(company), driver: const InvoiceDriver(name: 'Ramesh Kumar', vehicleNumber: 'rj19ca1234'));
  return pdfText(bytes);
}

final _phoneWord = RegExp(r'\b(phone|mobile|contact)\b', caseSensitive: false);

void main() {
  setUp(() {
    _sent.clear();
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    InvoiceCompany.resetCache();
  });

  group('company from /app-config', () {
    test('legal name (name, else legalName), GSTIN upper-case; none set → empty, never made up', () async {
      expect(InvoiceCompany.fromJson({'legalName': 'Gora Legal Pvt Ltd', 'gstin': '08abcde1234f1z5'}).name, 'Gora Legal Pvt Ltd');
      expect(InvoiceCompany.fromJson({'legalName': 'Gora Legal Pvt Ltd'}).gstin, '');
      expect(InvoiceCompany.fromJson({'name': 'A', 'legalName': 'B'}).name, 'A');
      expect(InvoiceCompany.fromJson(_gst).gstin, '08ABCDE1234F1Z5');
      expect(InvoiceCompany.fromJson(null).gstin, '');
      // Read from config.company when the top-level copy is missing.
      final c = await http.runWithClient(InvoiceCompany.load, () => MockClient((req) async =>
          _json({'config': {'company': {'legalName': 'Gora Legal Pvt Ltd', 'gstin': '08ABCDE1234F1Z5'}}})));
      expect((c.name, c.gstin), ('Gora Legal Pvt Ltd', '08ABCDE1234F1Z5'));
    });
  });

  group('PDF', () {
    test('legal name, address and GSTIN; no phone number of the rider or the driver anywhere', () async {
      final t = await _pdfOf(_gst);
      expect(t, contains('Ride invoice'), reason: 'the extractor reads the PDF: $t');
      expect(t, contains('Gora Cabs & Travels Pvt Ltd'));
      expect(t, contains('Airforce Area, Jodhpur'));
      expect(t, contains('GSTIN: 08ABCDE1234F1Z5'));
      expect(t, contains('Captain Ramesh Kumar'));
      expect(t, contains('Rider Rahul Mehta'));
      for (final p in ['9876500000', '98765 00000', '9812345678', '9825012345']) {
        expect(t, isNot(contains(p)));
      }
      expect(indianMobileRe.hasMatch(t), isFalse, reason: t);
      expect(_phoneWord.hasMatch(t), isFalse, reason: t);
    });

    test('no GSTIN set → no GSTIN line at all', () async {
      final t = await _pdfOf(_noGst);
      expect(t, contains('Gora Cabs & Travels Pvt Ltd'));
      expect(t, isNot(contains('GSTIN')));
      expect(indianMobileRe.hasMatch(t), isFalse, reason: t);
    });

    test('the ride rows never carry a phone, whatever the record holds', () {
      final rows = invoiceRideRows(RideRecord(_ride()), const InvoiceDriver(name: 'Ramesh Kumar', vehicleNumber: 'x'));
      final all = [for (final (k, v) in rows) '$k $v'].join('\n');
      expect(indianMobileRe.hasMatch(all), isFalse, reason: all);
      expect(_phoneWord.hasMatch(all), isFalse, reason: all);
    });
  });

  group('Ride details screen', () {
    testWidgets('shows who issues the invoice with the GSTIN; no phone on screen', (tester) async {
      _size(tester, const Size(420, 2400));
      await _withApi(_gst, () async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride()))));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('invoice_company')), findsOneWidget);
        expect(find.text('Gora Cabs & Travels Pvt Ltd'), findsOneWidget);
        expect(find.text('Airforce Area, Jodhpur'), findsOneWidget);
        expect(find.text('GSTIN: 08ABCDE1234F1Z5'), findsOneWidget);
        final shown = _screenText(tester);
        expect(shown, contains('Rahul Mehta'));
        expect(indianMobileRe.hasMatch(shown), isFalse, reason: shown);
      });
      expect(_sent.where((r) => r.url.path.endsWith('/app-config')).single.url.queryParameters['app'], 'driver');
    });

    testWidgets('no GSTIN set → the company without a GSTIN line; no company → nothing', (tester) async {
      _size(tester, const Size(420, 2400));
      await _withApi(_noGst, () async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride()))));
        await _pumpFor(tester);
        expect(find.text('Gora Cabs & Travels Pvt Ltd'), findsOneWidget);
        expect(find.textContaining('GSTIN'), findsNothing);
      });
      InvoiceCompany.resetCache();
      await tester.pumpWidget(const SizedBox.shrink());
      await _withApi(null, () async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride(id: 'r2')))));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('invoice_company')), findsNothing);
        expect(find.textContaining('GSTIN'), findsNothing);
      });
    });

    testWidgets('Download invoice: the saved PDF has the GSTIN and not the driver\'s or rider\'s phone', (tester) async {
      _size(tester, const Size(420, 2400));
      final dir = Directory.systemTemp.createTempSync('gora_inv_gst_');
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
      await _withApi(_gst, () async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride()))));
        await _pumpFor(tester);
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
      final t = pdfText(f.readAsBytesSync());
      expect(t, contains('GSTIN: 08ABCDE1234F1Z5'));
      expect(t, contains('Captain Ramesh Kumar'), reason: 'the driver is named, from the profile');
      expect(t, contains('RJ19CA1234'));
      expect(t, isNot(contains('9812345678')), reason: "the driver's own phone (profile) is not on it");
      expect(indianMobileRe.hasMatch(t), isFalse, reason: t);
    });

    testWidgets('320 px, dark, Hindi: no overflow; the GSTIN shows; no phone', (tester) async {
      L10n.debugSet('hi');
      AppColors.dark = true;
      addTearDown(() {
        L10n.debugSet('en');
        AppColors.dark = false;
      });
      _size(tester, const Size(320, 2600));
      await _withApi(_gst, () async {
        await tester.pumpWidget(_app(TripDetailPage.record(ride: RideRecord(_ride())), theme: AppTheme.dark));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('इनवॉइस जारी करने वाला'), findsOneWidget);
        expect(find.text('GSTIN: 08ABCDE1234F1Z5'), findsOneWidget);
        expect(indianMobileRe.hasMatch(_screenText(tester)), isFalse);
      });
    });
  });
}
