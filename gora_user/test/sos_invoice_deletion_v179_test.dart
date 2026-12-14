import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/delete_account_screen.dart';
import 'package:customer_app/screens/emergency_actions_screen.dart';
import 'package:customer_app/screens/invoice_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/invoice_pdf.dart';
import 'package:customer_app/utils/siren.dart';
import 'package:customer_app/utils/tax_invoice.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

import 'pdf_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Rider v1.7.9:
//
//  A  SOS wording (C4): "Gora safety team has been alerted" only when the
//     server says `escalated: true`; otherwise "recorded — call 112 now". The
//     112 button is always there.
//  B  The siren plays a real sound on a loop, and stops on STOP or leaving.
//  C  Invoice title (C2): TAX INVOICE only for `taxInvoice: true` (or, from a
//     server that does not say, when there is GST); otherwise RECEIPT with no
//     GST lines.
//  D  Account deletion (C5): "deleted within N days", the wallet tick box,
//     WALLET_ACK_REQUIRED, an active ride, the decline reason.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Records what the siren screen asks of its sound.
class _FakeSiren implements SirenSound {
  _FakeSiren(this.log, {this.failStart = false});
  final List<String> log;
  final bool failStart;
  @override
  Future<void> start() async {
    log.add('start');
    if (failStart) throw Exception('no audio output');
  }

  @override
  Future<void> stop() async => log.add('stop');
  @override
  Future<void> dispose() async => log.add('dispose');
}

ByteData _font(String name) => ByteData.sublistView(File('assets/fonts/$name').readAsBytesSync());

TaxInvoice _invoice({num gstPercent = 5, bool? companyFlag, bool? flag}) => TaxInvoice(
      company: InvoiceCompany(
          name: 'Gora Cabs & Travels Pvt Ltd',
          gstin: '08ABCDE1234F1Z5',
          address: 'Airforce Area, Jodhpur 342011',
          sac: '996412',
          gstPercent: gstPercent,
          taxInvoice: companyFlag),
      taxInvoiceFlag: flag,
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
      stops: const [],
      distanceKm: 6.4,
      durationMin: 27,
      lines: const [InvoiceLine('Ride (Prime Sedan) · 6.4 km', 172)],
      couponCode: '',
      tip: 0,
      totalLabel: 'Total Paid',
      totalShown: 172,
      invoiceTotal: 172,
      paymentLine: 'CASH · Paid',
      statusLine: '',
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'user_token': 't'}));

  // ── A · SOS wording ──────────────────────────────────────────────────────
  group('A · SOS wording', () {
    test('escalated: true → alerted; anything else that went → recorded, call 112', () {
      final up = sosAlertStatusOf({'success': true, 'escalated': true});
      expect((up.sent, up.escalated, up.message), (true, true, 'Gora safety team has been alerted'));
      for (final res in [
        {'success': true},
        {'success': true, 'escalated': false},
        {'success': true, 'escalated': 'true'},
      ]) {
        final s = sosAlertStatusOf(res);
        expect((s.sent, s.escalated), (true, false), reason: '$res');
        expect(s.message, 'Your SOS has been recorded. Call 112 now for immediate help.', reason: '$res');
      }
      expect(sosAlertStatusOf({'error': 'x', 'code': 'RATE_LIMITED', 'httpStatus': 429}).message,
          'Your SOS was already sent. Call 112 now for immediate help.');
      final down = sosAlertStatusOf({'error': 'Server error', 'httpStatus': 500});
      expect((down.sent, down.message), (false, 'Could not send your SOS. Call 112 now.'));
      // Never the old promise without the flag.
      expect(sosAlertStatusOf({'success': true}).message, isNot(contains('alerted')));
    });

    for (final escalated in [true, false]) {
      testWidgets('the screen after the countdown (escalated: $escalated); 112 always there', (tester) async {
        _size(tester, const Size(400, 1400));
        final api = MockClient((req) async {
          if (req.url.path.endsWith('/send-otp')) fail('never');
          if (req.url.path.endsWith('/support/sos-alert')) return _json({'success': true, 'escalated': escalated});
          if (req.url.path.endsWith('/user/sos-contacts')) return _json({'contacts': [], 'max': 5});
          return _json({});
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const EmergencyActionsScreen(rideId: 'r9')));
          await tester.pump();
          expect(find.byKey(const ValueKey('sos-call-112')), findsOneWidget, reason: 'before it is sent, too');
          await tester.pump(const Duration(seconds: 5));
          await tester.pump(const Duration(seconds: 5));
          await tester.pump();
          expect(find.text('Gora safety team has been alerted'), escalated ? findsOneWidget : findsNothing);
          expect(find.text('Your SOS has been recorded. Call 112 now for immediate help.'),
              escalated ? findsNothing : findsOneWidget);
          expect(find.byKey(const ValueKey('sos-call-112')), findsOneWidget);
          final h = tester.getSize(find.byKey(const ValueKey('sos-call-112'))).height;
          expect(h, greaterThanOrEqualTo(56), reason: 'a big, prominent button');
          await tester.pumpWidget(const SizedBox());
        }, () => api);
      });
    }
  });

  // ── B · siren ────────────────────────────────────────────────────────────
  group('B · siren', () {
    late List<String> log;
    setUp(() {
      log = [];
      SirenKit.create = () => _FakeSiren(log);
    });

    Future<void> openSiren(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () => Navigator.push(c, MaterialPageRoute(builder: (_) => const SirenScreen())),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    test('the sound is the bundled siren asset', () {
      expect(SirenKit.asset, 'sounds/siren.wav');
      expect(File('assets/${SirenKit.asset}').existsSync(), isTrue);
    });

    testWidgets('starts on open; STOP silences it and closes the screen', (tester) async {
      await openSiren(tester);
      expect(log, ['start']);
      expect(find.text('SIREN ON'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('siren-stop')));
      await tester.pumpAndSettle();
      expect(find.byType(SirenScreen), findsNothing);
      expect(log, ['start', 'stop', 'dispose'], reason: 'stopped once, then released');
    });

    testWidgets('leaving another way (back) silences it too', (tester) async {
      await openSiren(tester);
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.pop();
      await tester.pumpAndSettle();
      expect(log, ['start', 'stop', 'dispose']);
    });

    testWidgets('no audio: the screen says to call 112, and STOP still works', (tester) async {
      SirenKit.create = () => _FakeSiren(log, failStart: true);
      await openSiren(tester);
      expect(find.byKey(const ValueKey('siren-sound-failed')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('siren-stop')));
      await tester.pumpAndSettle();
      expect(find.byType(SirenScreen), findsNothing);
    });

    test('no more SystemSound "siren"', () {
      final src = File('lib/screens/emergency_actions_screen.dart').readAsStringSync();
      expect(src, isNot(contains('SystemSound.play')));
      expect(src, contains('SirenKit.create()'));
      final siren = File('lib/utils/siren.dart').readAsStringSync();
      expect(siren, contains('ReleaseMode.loop'));
      expect(siren, contains('volume: 1.0'));
    });
  });

  // ── C · invoice or receipt ───────────────────────────────────────────────
  group('C · invoice title', () {
    Future<String> textOf(TaxInvoice inv) async =>
        pdfText(await InvoicePdf.build(inv, regular: _font('Roboto-Regular.ttf'), bold: _font('Roboto-Bold.ttf')));

    test('taxInvoice: true → TAX INVOICE with the GST lines', () async {
      final inv = _invoice(flag: true);
      expect((inv.isTaxInvoice, inv.title), (true, 'TAX INVOICE'));
      expect(inv.fileName, startsWith('Gora-Invoice-'));
      final t = await textOf(inv);
      expect(t, contains('TAX INVOICE'));
      expect(t, contains('CGST @ 2.5%'));
      expect(t, contains('GSTIN: 08ABCDE1234F1Z5'));
    });

    test('taxInvoice: false → RECEIPT, no GST lines at all (even with a rate set)', () async {
      for (final inv in [_invoice(flag: false), _invoice(companyFlag: false)]) {
        expect((inv.isTaxInvoice, inv.title), (false, 'RECEIPT'));
        expect(inv.gst.hasBreakdown, isFalse);
        expect(inv.fileName, startsWith('Gora-Receipt-'));
        final t = await textOf(inv);
        expect(t, contains('RECEIPT'));
        expect(t, contains('Receipt no.'));
        for (final gone in ['TAX INVOICE', 'CGST', 'SGST', 'GSTIN', 'Details of ECO', 'SAC 996412']) {
          expect(t, isNot(contains(gone)), reason: gone);
        }
        expect(RegExp(r'\bGST\b').hasMatch(t), isFalse, reason: 'no GST section: $t');
      }
    });

    test('a server that does not say: today\'s rule — GST → TAX INVOICE, none → RECEIPT', () {
      expect(_invoice().title, 'TAX INVOICE');
      expect(_invoice(gstPercent: 0).title, 'RECEIPT');
      // The trip's own flag wins over the company default.
      expect(_invoice(companyFlag: true, flag: false).title, 'RECEIPT');
      expect(taxInvoiceFlagOf(true), isTrue);
      expect(taxInvoiceFlagOf('false'), isNull);
      expect(InvoiceCompany.fromConfig({'name': 'X', 'gstPercent': 5, 'taxInvoice': false}).taxInvoice, isFalse);
      expect(InvoiceCompany.fromConfig({'name': 'X', 'gstPercent': 5}).taxInvoice, isNull);
    });

    for (final flag in [true, false]) {
      testWidgets('the invoice screen: ${flag ? 'Invoice' : 'Receipt'} for taxInvoice: $flag', (tester) async {
        _size(tester, const Size(390, 900));
        final made = <TaxInvoice>[];
        final old = InvoicePdf.download;
        addTearDown(() => InvoicePdf.download = old);
        InvoicePdf.download = (inv) async => made.add(inv);
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const InvoiceScreen(ride: {'id': 'r1', 'service': 'taxi', 'total': 172})));
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          await tester.tap(find.byKey(const ValueKey('invoice-download-pdf')));
          await tester.pump(const Duration(milliseconds: 300));
        }, () => MockClient((req) async {
          if (req.url.path.endsWith('/rides/r1')) {
            return _json({
              '_id': 'r1', 'status': 'completed', 'service': 'taxi', 'fare': 172, 'totalFare': 172,
              'paymentMode': 'cash', 'paymentStatus': 'paid', 'createdAt': '2026-10-14T12:35:00.000Z',
              'completedAt': '2026-10-14T13:02:00.000Z', 'taxInvoice': flag,
            });
          }
          if (req.url.path.endsWith('/app-config')) {
            return _json({'config': {'app': 'user', 'company': {'name': 'Gora', 'gstin': '08ABCDE1234F1Z5', 'gstPercent': 5}}});
          }
          return _json({});
        }));
        final title = tester.widget<ServiceTitle>(find.byKey(const ValueKey('invoice-title')));
        expect(title.title, flag ? 'Invoice' : 'Receipt');
        expect(find.text('GSTIN: 08ABCDE1234F1Z5'), flag ? findsOneWidget : findsNothing);
        expect(made.single.title, flag ? 'TAX INVOICE' : 'RECEIPT');
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  // ── D · account deletion ─────────────────────────────────────────────────
  group('D · account deletion', () {
    late Map<String, dynamic>? deletion;
    late List<Map<String, dynamic>> requests;
    late List<Map<String, dynamic>> posts;
    late http.Response? Function(Map<String, dynamic> body)? postAnswer;

    setUp(() {
      deletion = null;
      requests = [];
      posts = [];
      postAnswer = null;
    });

    MockClient api() => MockClient((req) async {
          if (!req.url.path.endsWith('/auth/user/account-request')) return _json({});
          if (req.method == 'GET') {
            return _json({'reasons': ['Too expensive', 'Other'], 'requests': requests, 'deletion': ?deletion});
          }
          if (req.method == 'POST') {
            final b = jsonDecode(req.body) as Map<String, dynamic>;
            posts.add(b);
            final custom = postAnswer?.call(b);
            if (custom != null) return custom;
            final r = {'id': 'q1', 'kind': 'delete', 'status': 'pending', 'reason': b['reason'], 'createdAt': '2026-12-14T09:00:00Z'};
            requests = [r];
            return _json({'success': true, 'request': r}, 201);
          }
          if (req.method == 'DELETE') return _json({'success': true});
          return _json({});
        });

    Future<void> run(WidgetTester tester, Future<void> Function() body) =>
        http.runWithClient(() async {
          _size(tester, const Size(400, 1000));
          await tester.pumpWidget(_app(const DeleteAccountScreen()));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await body();
          await tester.pumpWidget(const SizedBox());
        }, api);

    VoidCallback? cta(WidgetTester tester) =>
        tester.widget<PrimaryRideButton>(find.byKey(const ValueKey('delete-submit'))).onPressed;

    Future<void> confirm(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('delete-submit')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Yes, request deletion'));
      await tester.pumpAndSettle();
    }

    testWidgets('N days and the wallet tick: the button waits for it; walletAck goes with it', (tester) async {
      deletion = {'processInDays': 7, 'walletBalance': 250, 'needsWalletAck': true, 'blockedReason': null};
      await run(tester, () async {
        expect(find.text('Your account will be deleted within 7 days. You can cancel before then.'), findsOneWidget);
        expect(find.text('I understand my wallet balance of ₹250 will be lost'), findsOneWidget);
        await tester.tap(find.text('Too expensive'));
        await tester.pump();
        expect(cta(tester), isNull, reason: 'not without the tick');
        await tester.tap(find.byKey(const ValueKey('delete-wallet-ack')));
        await tester.pump();
        expect(cta(tester), isNotNull);
        await tester.tap(find.byKey(const ValueKey('delete-wallet-ack')));
        await tester.pump();
        expect(cta(tester), isNull, reason: 'untick → off again');
        await tester.tap(find.byKey(const ValueKey('delete-wallet-ack')));
        await tester.pump();
        await confirm(tester);
        expect(posts.single, {'kind': 'delete', 'reason': 'Too expensive', 'note': '', 'walletAck': true});
        // The pending request says the same.
        expect(find.byKey(const ValueKey('delete-pending')), findsOneWidget);
        expect(find.text('Your account will be deleted within 7 days. You can cancel before then.'), findsOneWidget);
      });
    });

    testWidgets('no wallet money: no tick box, no walletAck sent', (tester) async {
      deletion = {'processInDays': 3, 'walletBalance': 0, 'needsWalletAck': false, 'blockedReason': null};
      await run(tester, () async {
        expect(find.text('Your account will be deleted within 3 days. You can cancel before then.'), findsOneWidget);
        expect(find.byKey(const ValueKey('delete-wallet-ack')), findsNothing);
        await tester.tap(find.text('Other'));
        await tester.pump();
        expect(cta(tester), isNotNull);
        await confirm(tester);
        expect(posts.single, {'kind': 'delete', 'reason': 'Other', 'note': ''});
      });
    });

    testWidgets('WALLET_ACK_REQUIRED: the tick box appears with the server\'s balance; then it goes', (tester) async {
      postAnswer = (b) => b['walletAck'] == true ? null : _json({'error': 'Confirm', 'code': 'WALLET_ACK_REQUIRED', 'walletBalance': 120.5}, 400);
      await run(tester, () async {
        // An older GET (no `deletion`): the old words, no tick box.
        expect(find.textContaining('Our team reviews every request.'), findsOneWidget);
        expect(find.byKey(const ValueKey('delete-wallet-ack')), findsNothing);
        await tester.tap(find.text('Other'));
        await tester.pump();
        await confirm(tester);
        expect(posts.single.containsKey('walletAck'), isFalse);
        expect(find.text('I understand my wallet balance of ₹120.50 will be lost'), findsOneWidget);
        expect(cta(tester), isNull);
        await tester.tap(find.byKey(const ValueKey('delete-wallet-ack')));
        await tester.pump();
        await confirm(tester);
        expect(posts.last['walletAck'], isTrue);
        expect(find.byKey(const ValueKey('delete-pending')), findsOneWidget);
      });
    });

    testWidgets('an active ride: said, and the request can still be sent', (tester) async {
      deletion = {'processInDays': 7, 'walletBalance': 0, 'needsWalletAck': false, 'blockedReason': 'ACTIVE_RIDE'};
      await run(tester, () async {
        expect(find.byKey(const ValueKey('delete-active-ride')), findsOneWidget);
        expect(find.text('You have a ride in progress. Your request will be processed after it ends.'), findsOneWidget);
        await tester.tap(find.text('Other'));
        await tester.pump();
        expect(cta(tester), isNotNull);
      });
    });

    testWidgets('a declined request shows the reason given', (tester) async {
      deletion = {'processInDays': 7, 'walletBalance': 0, 'needsWalletAck': false, 'blockedReason': null};
      requests = [
        {'id': 'q0', 'kind': 'delete', 'status': 'rejected', 'createdAt': '2026-12-01T09:00:00Z', 'adminNote': 'Legal hold on this account'},
      ];
      await run(tester, () async {
        expect(find.text('Your request of 1 Dec 2026 was declined: Legal hold on this account'), findsOneWidget);
      });
    });

    testWidgets('an older server: no N days, no tick box — the old screen', (tester) async {
      await run(tester, () async {
        expect(find.byKey(const ValueKey('delete-days')), findsNothing);
        expect(find.byKey(const ValueKey('delete-wallet-ack')), findsNothing);
        expect(find.text('Our team reviews your request'), findsOneWidget);
      });
    });
  });
}
