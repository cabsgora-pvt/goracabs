import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/hi_home.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/wallet_screen.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The wallet as a Rapido-style hub ("wallet need to like Rapido"): a brand
// balance card with Add Money; one-tap +₹100 / +₹200 / +₹500 / +₹1000 and a
// custom amount, each opening Add Money with that amount chosen (UPI / card /
// net banking / wallets, Razorpay, credited by the server as before); history
// tabs All / Added / Spent / Refunds (and Referral rewards when there are
// some) mapped from each row's type and source; an empty state; pull to
// refresh; "How the Gora wallet works". No new backend.
// ─────────────────────────────────────────────────────────────────────────────

Map<String, dynamic> _row(String id, String type, String source, num amount,
        {String note = '', String at = '2026-11-20T10:00:00.000Z', num? after}) =>
    {'_id': id, 'type': type, 'source': source, 'amount': amount, 'note': note, 'createdAt': at, 'balanceAfter': ?after};

final _mixed = [
  _row('w1', 'credit', 'recharge', 500, note: 'Money added via Razorpay', after: 500),
  _row('w2', 'debit', 'ride', 120, note: 'Ride payment (taxi)', after: 380),
  _row('w3', 'debit', 'cancellation_fee', 40, note: 'Cancellation fee for your taxi ride', after: 340),
  _row('w4', 'credit', 'refund', 75, note: 'Refund: this ride was already paid', after: 415),
  _row('w5', 'debit', 'admin', 15, note: 'Deducted by admin: duplicate credit', after: 400),
  _row('w6', 'credit', 'cod', 250, note: 'Cash on delivery collected for your parcel', after: 650),
];

/// The fake server: wallet, payment config, app config, Razorpay order / verify.
class _Server {
  num balance = 650;
  List<Map<String, dynamic>> txns = List.of(_mixed);
  Map<String, dynamic> appConfig = {};
  var walletGets = 0;
  final orders = <Map<String, dynamic>>[];

  MockClient get client => MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/wallet') && req.method == 'GET') {
          walletGets++;
          return http.Response(jsonEncode({'balance': balance, 'transactions': txns}), 200);
        }
        if (p.endsWith('/payment/config')) {
          return http.Response(jsonEncode({'razorpay': {'enabled': true, 'keyId': 'rzp_test_x'}, 'walletEnabled': true}), 200);
        }
        if (p.endsWith('/app-config')) return http.Response(jsonEncode({'config': appConfig}), 200);
        if (p.endsWith('/payment/razorpay/order')) {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          orders.add(b);
          return http.Response(
              jsonEncode({'orderId': 'order_1', 'keyId': 'rzp_test_x', 'amount': (b['amount'] as num) * 100, 'currency': 'INR'}), 200);
        }
        if (p.endsWith('/payment/razorpay/verify')) {
          balance += orders.last['amount'] as num;
          txns = [_row('w9', 'credit', 'recharge', orders.last['amount'] as num, after: balance), ...txns];
          return http.Response(jsonEncode({'success': true, 'balance': balance}), 200);
        }
        return http.Response('{}', 200);
      });
}

Widget _app({bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()..setUser({'name': 'Priya', 'phone': '9876500000'})),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: const WalletScreen(),
      ),
    );

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder f, [int n = 6]) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _settle(tester, n);
}

Finder _key(String k) => find.byKey(ValueKey(k));

/// Types into a field and lets its scroll-into-view animation finish.
Future<void> _type(WidgetTester tester, Finder f, String text) async {
  await tester.enterText(f, text);
  await _settle(tester, 3);
}

/// Pull to refresh, from the top of the page.
Future<void> _pullToRefresh(WidgetTester tester) async {
  await tester.drag(find.byType(ListView), const Offset(0, 4000));
  await _settle(tester, 12);
}

/// The notes of the history rows on screen, top to bottom.
List<String> _rows(WidgetTester tester) => [
      for (final t in tester.widgetList<ListTile>(find.descendant(of: _key('wallet-history'), matching: find.byType(ListTile))))
        ((t.title as Text).data ?? ''),
    ];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'user_token': 'rider-token'}));

  final checkouts = <Map<String, dynamic>>[];
  final realCheckout = PaymentService.openCheckout;
  setUp(() {
    checkouts.clear();
    PaymentService.openCheckout = (o) async {
      checkouts.add(o);
      return CheckoutOutcome.paid(paymentId: 'pay_1', orderId: o['order_id']?.toString(), signature: 'sig_1');
    };
  });
  tearDown(() => PaymentService.openCheckout = realCheckout);

  group('the history tabs', () {
    test('each row maps from its type and source', () {
      expect(walletFilterOf({'type': 'credit', 'source': 'recharge'}), WalletFilter.added);
      expect(walletFilterOf({'type': 'debit', 'source': 'ride'}), WalletFilter.spent);
      expect(walletFilterOf({'type': 'debit', 'source': 'cancellation_fee'}), WalletFilter.spent);
      expect(walletFilterOf({'type': 'debit', 'source': 'admin'}), WalletFilter.spent);
      expect(walletFilterOf({'type': 'credit', 'source': 'refund'}), WalletFilter.refunds);
      expect(walletFilterOf({'type': 'credit', 'source': 'referral'}), WalletFilter.referral);
      // Money in that is none of those: under All only.
      expect(walletFilterOf({'type': 'credit', 'source': 'cod'}), isNull);
      expect(walletFilterOf({'type': 'credit', 'source': 'admin'}), isNull);
      expect(walletFilterOf({'type': 'credit', 'source': 'cashback'}), isNull);
      expect(walletFilterOf({'type': 'credit'}), isNull);
      // A credit to a ride (never sent today) is not "spent".
      expect(walletFilterOf({'type': 'credit', 'source': 'ride'}), isNull);
      for (final t in _mixed) {
        expect(walletRowShown(WalletFilter.all, t), isTrue);
      }
      expect([for (final t in _mixed) if (walletRowShown(WalletFilter.spent, t)) t['_id']], ['w2', 'w3', 'w5']);
    });

    testWidgets('All / Added / Spent / Refunds show the right rows', (tester) async {
      _size(tester, const Size(400, 1800));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
        for (final k in ['all', 'added', 'spent', 'refund']) {
          expect(_key('wallet-filter-$k'), findsOneWidget, reason: k);
        }
        expect(_key('wallet-filter-referral'), findsNothing, reason: 'no referral rows');
        expect(find.text('Spent'), findsOneWidget);
        expect(_rows(tester), hasLength(6));

        await _tap(tester, _key('wallet-filter-added'));
        expect(_rows(tester), ['Money added via Razorpay']);
        await _tap(tester, _key('wallet-filter-spent'));
        expect(_rows(tester), [
          'Ride payment (taxi)', 'Cancellation fee for your taxi ride', 'Deducted by admin: duplicate credit',
        ]);
        await _tap(tester, _key('wallet-filter-refund'));
        expect(_rows(tester), ['Refund: this ride was already paid']);
        await _tap(tester, _key('wallet-filter-all'));
        expect(_rows(tester), hasLength(6));
      }, () => server.client);
      // Each row: what it was, +/− in colour.
      expect(find.text('+₹500.00'), findsOneWidget);
      expect(find.text('-₹120.00'), findsOneWidget);
      expect(find.text('+₹250.00'), findsOneWidget);
      final plus = tester.widget<Text>(find.text('+₹75.00'));
      final minus = tester.widget<Text>(find.text('-₹40.00'));
      expect(plus.style!.color, const Color(0xFF16A34A));
      expect(minus.style!.color, const Color(0xFFDC2626));
      expect(find.byIcon(Icons.local_taxi_rounded), findsOneWidget, reason: 'the ride row');
      expect(find.byIcon(Icons.replay_rounded), findsOneWidget, reason: 'the refund row');
      expect(find.byIcon(Icons.inventory_2_rounded), findsOneWidget, reason: 'the parcel COD row');
      expect(find.textContaining('Ride payment •'), findsOneWidget, reason: 'with its date');
    });

    testWidgets('referral rewards get their own tab while there are some', (tester) async {
      _size(tester, const Size(400, 1600));
      final server = _Server()
        ..txns = [..._mixed, _row('w7', 'credit', 'referral', 50, after: 700)];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
        await _tap(tester, _key('wallet-filter-referral'));
        expect(_rows(tester), ['Referral reward']);
        // They are gone on a refresh (say, the list moved on): back to All.
        server.txns = List.of(_mixed);
        await _pullToRefresh(tester);
      }, () => server.client);
      expect(server.walletGets, 2, reason: 'pull to refresh');
      expect(_key('wallet-filter-referral'), findsNothing);
      expect(_rows(tester), hasLength(6));
    });

    testWidgets('empty states: none at all, and none of a kind', (tester) async {
      _size(tester, const Size(400, 1400));
      final server = _Server()..txns = [];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
        expect(_key('wallet-empty'), findsOneWidget);
        expect(find.text('No transactions yet'), findsOneWidget);
        expect(_key('wallet-tabs'), findsNothing, reason: 'nothing to filter');

        server.txns = [_mixed[1]];
        await _pullToRefresh(tester);
        expect(_key('wallet-empty'), findsNothing);
        await _tap(tester, _key('wallet-filter-refund'));
        expect(find.text('No refunds yet'), findsOneWidget);
        await _tap(tester, _key('wallet-filter-added'));
        expect(find.text('No money added yet'), findsOneWidget);
        await _tap(tester, _key('wallet-filter-spent'));
        expect(_key('wallet-empty'), findsNothing);
      }, () => server.client);
    });
  });

  group('quick add', () {
    testWidgets('+₹500 opens Add Money with ₹500 chosen; paying credits through the server', (tester) async {
      _size(tester, const Size(400, 1000));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
        for (final a in [100, 200, 500, 1000]) {
          expect(_key('wallet-quick-$a'), findsOneWidget, reason: '$a');
        }
        await _tap(tester, _key('wallet-quick-500'));
        expect(find.text('Add Money to Wallet'), findsOneWidget);
        expect(find.byKey(const ValueKey('topup-method-upi')), findsOneWidget, reason: 'amount chosen: methods show');
        expect(find.text('Add ₹500'), findsOneWidget);
        await _tap(tester, find.byKey(const ValueKey('topup-method-card')), 2);
        await _tap(tester, find.byKey(const ValueKey('wallet-topup-add')), 12);
        await _settle(tester, 6);
        debugPrint('TEXTS ${tester.widgetList<Text>(find.byType(Text, skipOffstage: false)).map((t) => t.data).join(' | ')}');
      }, () => server.client);
      expect(server.orders, [{'amount': 500, 'purpose': 'wallet'}]);
      expect(checkouts.single['config']['display']['blocks']['gora_preferred']['instruments'], [{'method': 'card'}],
          reason: 'the method picked in the sheet');
      expect(find.text('Add Money to Wallet'), findsNothing, reason: 'the sheet closed');
      expect(server.walletGets, 2, reason: 'the balance is read again');
      expect(find.text('₹1150.00'), findsOneWidget);
    });

    testWidgets('a custom amount: checked against the limits, then opens Add Money with it', (tester) async {
      _size(tester, const Size(400, 1000));
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
        await _type(tester, _key('wallet-quick-custom'), '5');
        await _tap(tester, _key('wallet-quick-go'));
        expect(find.text('Minimum top-up is ₹10'), findsOneWidget);
        expect(find.text('Add Money to Wallet'), findsNothing);

        await _type(tester, _key('wallet-quick-custom'), '750');
        await tester.pump();
        expect(find.text('Minimum top-up is ₹10'), findsNothing, reason: 'cleared as the rider types');
        await _tap(tester, _key('wallet-quick-go'));
        expect(find.text('Add Money to Wallet'), findsOneWidget);
        expect(tester.widget<TextField>(find.byKey(const ValueKey('wallet-topup-amount'))).controller!.text, '750');
        expect(find.text('Add ₹750'), findsOneWidget);
        await _tap(tester, find.byKey(const ValueKey('wallet-topup-add')), 12);
      }, () => server.client);
      expect(server.orders.single['amount'], 750);
    });

    testWidgets('the admin\'s top-up limits hide quick amounts outside them', (tester) async {
      _size(tester, const Size(400, 1000));
      final server = _Server()..appConfig = {'wallet': {'minTopup': 150, 'maxTopup': 600}};
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
        expect(_key('wallet-quick-100'), findsNothing);
        expect(_key('wallet-quick-200'), findsOneWidget);
        expect(_key('wallet-quick-500'), findsOneWidget);
        expect(_key('wallet-quick-1000'), findsNothing);
        await _type(tester, _key('wallet-quick-custom'), '900');
        await _tap(tester, _key('wallet-quick-go'));
        expect(find.text('Maximum top-up is ₹600'), findsOneWidget);
      }, () => server.client);
    });

    testWidgets('no quick add before the balance is known (load failed)', (tester) async {
      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await _settle(tester);
      }, () => MockClient((req) async => http.Response('<html>502</html>', 502)));
      expect(_key('wallet-error'), findsOneWidget);
      expect(_key('wallet-quick-add'), findsNothing);
    });
  });

  testWidgets('How the Gora wallet works: four questions that open', (tester) async {
    _size(tester, const Size(400, 1800));
    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      await _settle(tester);
      expect(find.text('How the Gora wallet works'), findsOneWidget);
      for (var i = 0; i < kWalletFaqs.length; i++) {
        expect(find.text(kWalletFaqs[i].$1), findsOneWidget);
      }
      expect(kWalletFaqs, hasLength(4));
      expect(find.text(kWalletFaqs[2].$2), findsNothing);
      await _tap(tester, find.text(kWalletFaqs[2].$1));
      expect(find.text(kWalletFaqs[2].$2), findsOneWidget);
    }, () => _Server().client);
  });

  group('Hindi at 320 px, light and dark', () {
    tearDown(() => L10n.debugSet('en'));

    List<String> lightFills(WidgetTester tester) {
      bool light(Color? c) => c != null && c.a > 0.5 && c.computeLuminance() > 0.8;
      final bad = <String>[];
      for (final e in find.byWidgetPredicate((_) => true).evaluate()) {
        final w = e.widget;
        Color? c;
        if (w is DecoratedBox && w.decoration is BoxDecoration) c = (w.decoration as BoxDecoration).color;
        if (w is ColoredBox) c = w.color;
        if (w is Material && w.type != MaterialType.button && w.type != MaterialType.transparency) c = w.color;
        if (w is Scaffold) c = w.backgroundColor;
        if (!light(c)) continue;
        final r = e.renderObject;
        if (r is RenderBox && r.hasSize && (r.size.width < 120 || r.size.height < 40)) continue;
        bad.add('${w.runtimeType} ${c!.toARGB32().toRadixString(16)}');
      }
      return bad;
    }

    for (final dark in [false, true]) {
      testWidgets('the whole hub (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 2600));
        final server = _Server()..txns = [..._mixed, _row('w7', 'credit', 'referral', 50, after: 700)];
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(dark: dark));
          await _settle(tester);
          // Every row leaves its title real room on a narrow phone.
          for (final e in find.byType(ListTile).evaluate()) {
            final tile = e.widget as ListTile;
            expect(tester.getSize(find.byWidget(tile.title!)).width, greaterThan(70));
          }
          for (final k in ['Spent', 'Added', 'Refunds', 'Referral rewards', 'Proceed',
              'How the Gora wallet works', 'Add Money', 'My Wallet']) {
            expect(find.text(hiStrings[k]!), findsWidgets, reason: k);
            expect(find.text(k), findsNothing, reason: 'English left: $k');
          }
          for (final f in kWalletFaqs) {
            expect(find.text(hiHome[f.$1]!), findsOneWidget, reason: f.$1);
          }
          // Open every answer: long Hindi must wrap, not overflow.
          for (final f in kWalletFaqs) {
            await _tap(tester, find.text(hiHome[f.$1]!), 4);
            expect(find.text(hiHome[f.$2]!), findsOneWidget);
          }
          for (final k in ['spent', 'refund', 'added', 'referral', 'all']) {
            await _tap(tester, _key('wallet-filter-$k'), 2);
          }
          await _type(tester, _key('wallet-quick-custom'), '5');
          await _tap(tester, _key('wallet-quick-go'), 2);
          expect(find.text('कम से कम ₹10 जोड़ने होंगे'), findsOneWidget);
          expect(tester.takeException(), isNull, reason: 'no overflow at 320 px');
          if (dark) expect(lightFills(tester), isEmpty);
        }, () => server.client);
      });

      testWidgets('a short screen, empty history (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 568));
        final server = _Server()..txns = [];
        await http.runWithClient(() async {
          await tester.pumpWidget(_app(dark: dark));
          await _settle(tester);
          await tester.scrollUntilVisible(_key('wallet-empty'), 200, scrollable: find.byType(Scrollable).first);
          expect(find.text(hiHome['No transactions yet']!), findsOneWidget);
          expect(tester.takeException(), isNull);
          if (dark) expect(lightFills(tester), isEmpty);
        }, () => server.client);
      });
    }
  });
}
