import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/wallet_screen.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/widgets/payment_coupon_bar.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Add money: after the amount, the rider picks how to pay (UPI / card / net
// banking / wallets) and the Razorpay checkout opens with that method first.
// The wallet is still credited only by the server after it verifies the
// payment. With online payment not set up, the sheet says so. A booking paid
// by wallet with too little in it offers "Add money" and shows the new balance.
// ─────────────────────────────────────────────────────────────────────────────

Widget _app(Widget child, {UserProvider? user}) => MultiProvider(
  providers: [
    ChangeNotifierProvider(create: (_) => user ?? (UserProvider()..setUser({'name': 'Priya', 'phone': '9876500000', 'email': 'priya@example.com'}))),
    ChangeNotifierProvider(create: (_) => ThemeProvider()),
  ],
  child: MaterialApp(theme: AppTheme.lightTheme, home: child),
);

/// A page that opens the sheet and keeps what it returned.
class _Launcher extends StatefulWidget {
  final int? initialAmount;
  const _Launcher({this.initialAmount});
  @override
  State<_Launcher> createState() => _LauncherState();
}

class _LauncherState extends State<_Launcher> {
  bool? result;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(child: ElevatedButton(
      key: const ValueKey('open'),
      onPressed: () async {
        final r = await showAddMoneySheet(context, initialAmount: widget.initialAmount);
        setState(() => result = r);
      },
      child: Text('open ${result ?? ''}'),
    )),
  );
}

/// A fake server: payment config, orders, verify, wallet.
class _Server {
  Map<String, dynamic> payConfig = {'razorpay': {'enabled': true, 'keyId': 'rzp_test_x', 'mode': 'test'}, 'cashEnabled': true, 'walletEnabled': true};
  int payConfigStatus = 200;
  num balance = 100;
  final orders = <Map<String, dynamic>>[];
  final verifies = <Map<String, dynamic>>[];
  final paths = <String>[];

  MockClient get client => MockClient((req) async {
    paths.add('${req.method} ${req.url.path}');
    final p = req.url.path;
    if (p.endsWith('/payment/config')) {
      return payConfigStatus == 200 ? http.Response(jsonEncode(payConfig), 200) : http.Response('<html>502</html>', payConfigStatus);
    }
    if (p.endsWith('/payment/razorpay/order')) {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      orders.add(b);
      return http.Response(jsonEncode({'orderId': 'order_1', 'keyId': 'rzp_test_x', 'amount': (b['amount'] as num) * 100, 'currency': 'INR'}), 200);
    }
    if (p.endsWith('/payment/razorpay/verify')) {
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      verifies.add(b);
      balance += orders.last['amount'] as num;   // the SERVER credits it
      return http.Response(jsonEncode({'success': true, 'balance': balance}), 200);
    }
    if (p.endsWith('/wallet') && req.method == 'GET') {
      return http.Response(jsonEncode({'balance': balance, 'transactions': []}), 200);
    }
    return http.Response('{}', 200);
  });
}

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

  Future<void> settle(WidgetTester tester, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  group('checkoutOptions', () {
    final order = {'orderId': 'order_9', 'keyId': 'rzp_k', 'amount': 50000, 'currency': 'INR'};

    test('the chosen method opens first, the rest stay available, and is preselected', () {
      final o = PaymentService.checkoutOptions(order, contact: '9876500000', email: 'a@b.co', method: 'card', description: 'Wallet top-up');
      expect((o['key'], o['amount'], o['order_id']), ('rzp_k', 50000, 'order_9'), reason: 'the server’s order and amount');
      expect(o['prefill'], {'contact': '9876500000', 'email': 'a@b.co', 'method': 'card'});
      final display = (o['config'] as Map)['display'] as Map;
      expect((display['blocks'] as Map)['gora_preferred'], {
        'name': 'Pay using a card',
        'instruments': [{'method': 'card'}],
      });
      expect(display['sequence'], ['block.gora_preferred']);
      expect(display['preferences'], {'show_default_blocks': true});
    });

    test('no email: no prefill.method (Razorpay needs both), the block still leads', () {
      final o = PaymentService.checkoutOptions(order, contact: '9876500000', method: 'upi');
      expect(o['prefill'], {'contact': '9876500000'});
      expect((((o['config'] as Map)['display'] as Map)['blocks'] as Map)['gora_preferred']['instruments'], [{'method': 'upi'}]);
    });

    test('no method (rides, outstation) or an unknown one: the options are as before', () {
      for (final m in [null, 'bitcoin']) {
        final o = PaymentService.checkoutOptions(order, contact: '9876500000', email: 'a@b.co', method: m);
        expect(o.containsKey('config'), isFalse);
        expect(o['prefill'], {'contact': '9876500000', 'email': 'a@b.co'});
      }
    });
  });

  group('Add money sheet', () {
    testWidgets('amount → methods → Razorpay opens with net banking first → credited by the server', (tester) async {
      tall(tester);
      final server = _Server();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const _Launcher()));
        await tester.tap(find.byKey(const ValueKey('open')));
        await settle(tester);
        // No amount yet: no methods.
        expect(find.byKey(const ValueKey('topup-method-upi')), findsNothing);
        await tester.tap(find.text('₹500'));
        await settle(tester, 2);
        for (final k in ['upi', 'card', 'netbanking', 'wallet']) {
          expect(find.byKey(ValueKey('topup-method-$k')), findsOneWidget, reason: k);
        }
        expect(find.text('UPI'), findsOneWidget);
        expect(find.text('Debit / Credit card'), findsOneWidget);
        expect(find.text('Net banking'), findsOneWidget);
        expect(find.text('Wallets'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('topup-method-netbanking')));
        await settle(tester, 2);
        expect(find.text('Add ₹500'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('wallet-topup-add')));
        await settle(tester, 10);
      }, () => server.client);
      expect(server.orders, [{'amount': 500, 'purpose': 'wallet'}]);
      expect(checkouts, hasLength(1));
      expect(checkouts.single['prefill']['method'], 'netbanking');
      expect(checkouts.single['config']['display']['blocks']['gora_preferred']['instruments'], [{'method': 'netbanking'}]);
      expect(server.verifies.single, containsPair('paymentId', 'pay_1'));
      expect(server.verifies.single.containsKey('amount'), isFalse, reason: 'the server credits what Razorpay captured');
      expect(server.paths.where((p) => p == 'POST /api/wallet'), isEmpty, reason: 'no direct credit');
      expect(find.text('open true'), findsOneWidget, reason: 'the sheet closed as added');
    });

    testWidgets('online payment not set up: says so, no methods, nothing charged', (tester) async {
      tall(tester);
      final server = _Server()..payConfig = {'razorpay': {'enabled': false, 'keyId': '', 'mode': 'test'}};
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const _Launcher()));
        await tester.tap(find.byKey(const ValueKey('open')));
        await settle(tester);
        expect(find.byKey(const ValueKey('topup-online-off')), findsOneWidget);
        expect(find.text('Online payment isn’t set up yet'), findsOneWidget);
        await tester.tap(find.text('₹500'));
        await settle(tester, 2);
        expect(find.byKey(const ValueKey('topup-method-upi')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('wallet-topup-add')));
        await settle(tester, 4);
        expect(find.textContaining('money can’t be added to the wallet right now'), findsOneWidget, reason: 'the snackbar says why');
      }, () => server.client);
      expect(server.orders, isEmpty);
      expect(checkouts, isEmpty);
    });

    testWidgets('enabled but no key → also "not set up"', (tester) async {
      tall(tester);
      final server = _Server()..payConfig = {'razorpay': {'enabled': true, 'keyId': ''}};
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const _Launcher()));
        await tester.tap(find.byKey(const ValueKey('open')));
        await settle(tester);
      }, () => server.client);
      expect(find.byKey(const ValueKey('topup-online-off')), findsOneWidget);
    });

    testWidgets('payment config unreachable → "couldn’t load" with Retry (not "not set up")', (tester) async {
      tall(tester);
      final server = _Server()..payConfigStatus = 502;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const _Launcher()));
        await tester.tap(find.byKey(const ValueKey('open')));
        await settle(tester);
        expect(find.byKey(const ValueKey('topup-online-unknown')), findsOneWidget);
        expect(find.byKey(const ValueKey('topup-online-off')), findsNothing);
        server.payConfigStatus = 200;
        await tester.tap(find.text('Retry'));
        await settle(tester);
        await tester.tap(find.text('₹200'));
        await settle(tester, 2);
      }, () => server.client);
      expect(find.byKey(const ValueKey('topup-method-upi')), findsOneWidget);
    });

    testWidgets('a suggested amount below the minimum is raised to it', (tester) async {
      tall(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const _Launcher(initialAmount: 3)));
        await tester.tap(find.byKey(const ValueKey('open')));
        await settle(tester);
      }, () => _Server().client);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('wallet-topup-amount'))).controller!.text, '10');
    });
  });

  group('booking: wallet short of the fare', () {
    testWidgets('notice + Add money (pre-filled with the shortfall) → the new balance clears it', (tester) async {
      tall(tester);
      final server = _Server()..balance = 100;
      String? mode;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Scaffold(body: Padding(
          padding: const EdgeInsets.all(16),
          child: PaymentCouponBar(baseFare: 250, initialPaymentMode: 'wallet', onChanged: (m, _, _) => mode = m),
        ))));
        await settle(tester);
        expect(find.byKey(const ValueKey('wallet-short-notice')), findsOneWidget);
        expect(find.text('Wallet ₹100 · ₹150 short of the fare'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('wallet-short-add-money')));
        await settle(tester);
        expect(tester.widget<TextField>(find.byKey(const ValueKey('wallet-topup-amount'))).controller!.text, '150');
        await tester.tap(find.byKey(const ValueKey('wallet-topup-add')));
        await settle(tester, 12);
      }, () => server.client);
      expect(server.orders.single['amount'], 150);
      expect(checkouts.single['config']['display']['blocks']['gora_preferred']['instruments'], [{'method': 'upi'}],
          reason: 'UPI is the default choice');
      expect(find.byKey(const ValueKey('wallet-short-notice')), findsNothing, reason: 'balance re-read: 250 ≥ fare');
      expect(mode, isNull, reason: 'the payment mode was not changed by topping up');
    });

    testWidgets('the payment picker’s wallet row offers Add money when short, and not otherwise', (tester) async {
      tall(tester);
      final server = _Server()..balance = 100;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Scaffold(body: Padding(
          padding: const EdgeInsets.all(16),
          child: PaymentCouponBar(baseFare: 250, onChanged: (_, _, _) {}),
        ))));
        await settle(tester);
        expect(find.byKey(const ValueKey('wallet-short-notice')), findsNothing, reason: 'cash chosen: no notice');
        await tester.tap(find.text('Cash'));
        await settle(tester, 4);
        expect(find.byKey(const ValueKey('picker-wallet-add-money')), findsOneWidget);
        expect(find.textContaining('₹150 short of the fare'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('picker-wallet-add-money')));
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('wallet-topup-add')));
        await settle(tester, 12);
        // Back on the picker with the new balance.
        expect(find.text('₹250 available'), findsOneWidget);
        expect(find.byKey(const ValueKey('picker-wallet-add-money')), findsNothing);
      }, () => server.client);
    });
  });
}
