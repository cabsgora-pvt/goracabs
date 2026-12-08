import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/captain_pass_page.dart';
import 'package:gora_driver/features/account/pages/rate_card_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/pages/home_page.dart';
import 'package:gora_driver/features/wallet/bloc/wallet_bloc.dart';
import 'package:gora_driver/features/wallet/online_gate.dart';
import 'package:gora_driver/features/wallet/pages/wallet_page.dart';
import 'package:gora_driver/features/wallet/pages/withdraw_page.dart';
import 'package:gora_driver/features/wallet/plan_rules.dart';
import 'package:gora_driver/features/wallet/wallet_sync.dart';
import 'package:gora_driver/features/wallet/widgets/add_balance_sheet.dart';
import 'package:gora_driver/features/wallet/widgets/plan_rules_notice.dart';
import 'package:gora_driver/widgets/captain_ui/captain_ui.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/ride_alert_service.dart';

// Driver app v1.6.5 — wallet side of the client's list:
//   #4  the wallet as a hub (balance card, quick add, filters, FAQ)
//   #5  a confirmed top-up shows at once on the wallet, home and Account
//   #26 a UPI QR as a payout method (upload, save, remove, withdraw to it)
//   #28 Captain Pass benefits (the plan's own, or made from its fields)
//   #29/#22 the rate card: fares only (no commission), one "Base fare"
//   #1/#2 going online refused for a low wallet / no pass, and the admin's
//         Captain Pass / commission modes (notices A / B / C)

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _sent = <http.Request>[];
http.Response? Function(http.Request r) _api = (_) => null;

MockClient get _client => MockClient((req) async {
      _sent.add(req);
      return _api(req) ?? _json({});
    });

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => _client);

bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _calls(String method, String pathEnd) => _sent.where((r) => _is(r, method, pathEnd)).toList();
Map<String, dynamic> _body(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

void _phone(WidgetTester tester, [Size size = const Size(400, 1600)]) {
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

Widget _app(Widget home, {DriverProvider? dp, bool dark = false}) => MultiProvider(
      providers: [
        if (dp != null) ChangeNotifierProvider<DriverProvider>.value(value: dp)
        else ChangeNotifierProvider<DriverProvider>(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          routes: AppRoutes.routes,
          home: home,
        ),
      ),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  while (tester.takeException() != null) {}
}

// ── A fake server ───────────────────────────────────────────────────────────

/// The server's wallet.
double _balance = 120;
List<Map<String, dynamic>> _txns = [];
/// GET /auth/driver/profile's planRules ({captainPass, commission}) and pass.
Map<String, dynamic>? _rules;
bool _passActive = false;
Map<String, dynamic> _banks = {'driverName': 'Suresh', 'banks': <Map<String, dynamic>>[]};

Map<String, dynamic> _txn(String id, String type, num amount, {String description = ''}) =>
    {'_id': id, 'type': type, 'amount': amount, 'description': description, 'createdAt': '2026-12-01T10:30:00Z'};

http.Response? _server(http.Request r) {
  if (_is(r, 'GET', '/auth/driver/wallet')) return _json({'balance': _balance, 'transactions': _txns});
  if (_is(r, 'GET', '/auth/driver/wallet/recharge')) return _json({'enabled': true, 'min': 50, 'max': 20000, 'presets': [200, 500, 1000, 2000]});
  if (_is(r, 'GET', '/auth/driver/profile')) {
    final exp = DateTime.now().toUtc().add(const Duration(days: 5)).toIso8601String();
    return _json({
      'driver': {
        'name': 'Suresh', 'phone': '9876543210', 'status': 'approved',
        if (_passActive) ...{'subscriptionActive': true, 'subscriptionExpiresAt': exp},
        if (_rules != null) 'planRules': _rules,
      },
      if (_rules != null) 'planRules': _rules,
    });
  }
  if (_is(r, 'GET', '/auth/driver/banks')) return _json(_banks);
  return null;
}

/// A server-confirmed top-up of [amount] (what POST …/wallet/recharge
/// verify does): the balance and a history row.
Map<String, dynamic> _credit(int amount) {
  _balance += amount;
  _txns = [_txn('r${_txns.length}', 'recharge', amount, description: 'Wallet recharge via Razorpay'), ..._txns];
  return {'success': true, 'amount': amount, 'walletBalance': _balance};
}

/// "home": shows the balance the way the home island / banner read it
/// (DriverProvider), and opens the wallet or the top-up sheet.
class _HomeStub extends StatelessWidget {
  const _HomeStub();
  @override
  Widget build(BuildContext context) {
    final dp = context.watch<DriverProvider>();
    return Scaffold(
      body: Column(children: [
        Text(dp.balanceLoaded ? 'home ₹${dp.walletBalance.toStringAsFixed(0)}' : 'home …', key: const ValueKey('home_balance')),
        TextButton(
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const WalletPage())),
          child: const Text('open wallet'),
        ),
        TextButton(onPressed: () => showAddBalanceSheet(context), child: const Text('home top up')),
      ]),
    );
  }
}

String _homeBalance(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('home_balance'), skipOffstage: false)).data!;

void main() {
  setUp(() {
    _sent.clear();
    _balance = 120;
    _txns = [];
    _rules = null;
    _passActive = false;
    _banks = {'driverName': 'Suresh', 'banks': <Map<String, dynamic>>[]};
    _api = _server;
    AddBalanceSheet.payForTest = null;
    WithdrawPage.pickImageForTest = null;
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    // No GPS and no foreground service in a test.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter_foreground_task/methods'),
      (call) async => throw PlatformException(code: 'unavailable'),
    );
    RideAlertService.startImpl = () async => true;
  });
  tearDown(() {
    AddBalanceSheet.payForTest = null;
    WithdrawPage.pickImageForTest = null;
    WalletSync.stopWatching();
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  // ══ #5 A top-up shows everywhere at once ═════════════════════════════════
  group('#5 top-up refresh', () {
    testWidgets('a confirmed top-up shows on the wallet page and on home at once, without leaving the page', (tester) async {
      _phone(tester);
      final dp = DriverProvider();
      AddBalanceSheet.payForTest = (a) async => _credit(a);
      await _withApi(() async {
        await tester.pumpWidget(_app(const _HomeStub(), dp: dp));
        await tester.tap(find.text('open wallet'));
        await _pumpFor(tester);
        expect(find.text('₹ 120.00'), findsOneWidget);
        expect(_homeBalance(tester), 'home ₹120', reason: 'the wallet page load is shared with home');
        expect(find.text('No transactions yet'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('wallet_quick_500')));
        await _pumpFor(tester);
        expect(tester.widget<TextField>(find.byKey(const ValueKey('add_balance_amount'))).controller!.text, '500',
            reason: 'a quick amount opens the sheet with it filled in');
        await tester.tap(find.text('Add ₹500'));
        await tester.pump();
        // The very next frames: the new figure, no spinner in between.
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('₹ 620.00'), findsOneWidget);
        expect(_homeBalance(tester), 'home ₹620', reason: 'home island / banner read DriverProvider');
        expect(dp.walletBalance, 620);
        await _pumpFor(tester);
        expect(find.byType(AddBalanceSheet), findsNothing);
        expect(find.text('Money Added'), findsOneWidget, reason: 'the history is read again for the new row');
        expect(find.text('Money added. Wallet balance ₹620.00'), findsOneWidget);
        expect(find.byType(WalletPage), findsOneWidget, reason: 'never left the page');
      });
      await _teardown(tester);
    });

    testWidgets('a top-up started on another screen (home) also updates the wallet page underneath and home', (tester) async {
      _phone(tester);
      final dp = DriverProvider();
      AddBalanceSheet.payForTest = (a) async => _credit(a);
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage(), dp: dp));
        await _pumpFor(tester);
        expect(find.text('₹ 120.00'), findsOneWidget);
        // Another screen over the wallet page, with its own top-up button.
        final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
        unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const _HomeStub())));
        await _pumpFor(tester);
        await tester.tap(find.text('home top up'));
        await _pumpFor(tester);
        await tester.tap(find.text('₹1000'));
        await tester.pump();
        await tester.tap(find.text('Add ₹1000'));
        await _pumpFor(tester);
        expect(_homeBalance(tester), 'home ₹1120');
        expect(find.text('₹ 1120.00', skipOffstage: false), findsOneWidget, reason: 'the wallet page underneath');
        nav.pop();
        await _pumpFor(tester);
        expect(find.text('₹ 1120.00'), findsOneWidget);
        expect(find.text('Money Added'), findsOneWidget, reason: 'its history was read again too');
      });
      await _teardown(tester);
    });

    test('an open wallet bloc takes a balance confirmed elsewhere, then reads the history again', () async {
      _balance = 120;
      await _withApi(() async {
        final bloc = WalletBloc()..add(LoadWalletEvent());
        await bloc.stream.firstWhere((s) => s is WalletLoaded);
        _credit(1000);
        final seen = <double>[];
        final sub = bloc.stream.listen((s) {
          if (s is WalletLoaded) seen.add(s.balance);
        });
        WalletSync.confirmed(1120);
        await bloc.stream.firstWhere((s) => s is WalletLoaded && s.transactions.isNotEmpty);
        expect(seen.first, 1120, reason: 'the new figure at once, before the history read');
        expect((bloc.state as WalletLoaded).transactions.first.kind, 'recharge');
        await sub.cancel();
        await bloc.close();
      });
    });

    testWidgets('paid but not confirmed yet: the sheet closes (no second payment) and the credit shows when it lands', (tester) async {
      _phone(tester);
      final dp = DriverProvider();
      WalletSync.watchEvery = const Duration(seconds: 1);
      WalletSync.watchTries = 10;
      var paid = 0;
      AddBalanceSheet.payForTest = (a) async {
        paid++;
        // Razorpay took it; the server's check said "not completed yet".
        return {'error': 'Payment not completed yet', 'paidPending': true};
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage(), dp: dp));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('wallet_add_balance')));
        await _pumpFor(tester);
        await tester.tap(find.text('₹500'));
        await tester.pump();
        await tester.tap(find.text('Add ₹500'));
        // (The sheet's close animation, then the frame that drops it.)
        await _pumpFor(tester, 500);
        expect(paid, 1);
        expect(find.byType(AddBalanceSheet), findsNothing, reason: 'a sheet left open invites a second payment');
        expect(find.byKey(const ValueKey('add_balance_pending')), findsOneWidget);
        expect(WalletSync.watching, isTrue);
        expect(find.text('₹ 120.00'), findsOneWidget);
        // The Razorpay webhook credits it a couple of seconds later.
        await _pumpFor(tester, 1500);
        _credit(500);
        await _pumpFor(tester, 2500);
        expect(find.text('₹ 620.00'), findsOneWidget);
        expect(dp.walletBalance, 620);
        expect(WalletSync.watching, isFalse, reason: 'stops once the credit is seen');
        // After the "payment received" line (5 s), the "money added" one.
        await _pumpFor(tester, 2500);
        expect(find.text('Money added. Wallet balance ₹620.00'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('a refused payment keeps the sheet open with the reason (no polling)', (tester) async {
      _phone(tester);
      AddBalanceSheet.payForTest = (a) async => {'error': 'Payment cancelled'};
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('wallet_add_balance')));
        await _pumpFor(tester);
        await tester.tap(find.text('₹500'));
        await tester.pump();
        await tester.tap(find.text('Add ₹500'));
        await _pumpFor(tester);
      });
      expect(find.text('Payment cancelled'), findsOneWidget);
      expect(find.byType(AddBalanceSheet), findsOneWidget);
      expect(WalletSync.watching, isFalse);
      await _teardown(tester);
    });

    test('a failed balance read keeps the known balance (never ₹0 "top up")', () async {
      final dp = DriverProvider();
      _balance = 300;
      await _withApi(() => dp.refreshBalance());
      expect(dp.walletBalance, 300);
      _api = (r) => _is(r, 'GET', '/auth/driver/wallet') ? _json({'error': 'Server error'}, 500) : null;
      await _withApi(() => dp.refreshBalance());
      expect(dp.walletBalance, 300);
      expect(dp.balanceLoaded, isTrue);
      dp.dispose();
    });

    test('a confirmed balance reaches every DriverProvider; a disposed one stops listening', () async {
      final a = DriverProvider(), b = DriverProvider();
      WalletSync.confirmed(450);
      await Future<void>.delayed(Duration.zero);
      expect(a.walletBalance, 450);
      expect(b.walletBalance, 450);
      b.dispose();
      WalletSync.confirmed(500);
      await Future<void>.delayed(Duration.zero);
      expect(a.walletBalance, 500);
      a.dispose();
    });
  });

  // ══ #4 Wallet hub ═════════════════════════════════════════════════════════
  group('#4 wallet hub', () {
    test('every server type has its tab (or All only)', () {
      expect(walletFilterOf('recharge'), WalletFilter.added);
      expect(walletFilterOf('admin_credit'), WalletFilter.added);
      expect(walletFilterOf('ride_earning'), WalletFilter.earnings);
      expect(walletFilterOf('cancellation_fee'), WalletFilter.earnings);
      expect(walletFilterOf('incentive'), WalletFilter.earnings);
      expect(walletFilterOf('fleet_share'), WalletFilter.earnings);
      expect(walletFilterOf('commission'), WalletFilter.commission);
      expect(walletFilterOf('subscription'), WalletFilter.commission);
      expect(walletFilterOf('withdrawal'), WalletFilter.withdrawals);
      expect(walletFilterOf('withdrawal_hold'), WalletFilter.withdrawals);
      expect(walletFilterOf('withdrawal_released'), WalletFilter.withdrawals);
      expect(walletFilterOf('admin_debit'), isNull);
      expect(walletFilterOf('something_new'), isNull);
      const t = WalletTransaction(id: '1', type: 'x', description: '', amount: '+₹1', date: '', isCredit: true, kind: 'admin_debit');
      expect(walletRowShown(WalletFilter.all, t), isTrue);
      expect(walletRowShown(WalletFilter.added, t), isFalse);
    });

    testWidgets('balance card, quick amounts, filters with icons / colours / dates, empty tab, FAQ, pull to refresh', (tester) async {
      _phone(tester, const Size(400, 2400));
      _txns = [
        _txn('a', 'recharge', 500, description: 'Wallet recharge via Razorpay'),
        _txn('b', 'ride_earning', 230, description: 'Ride #A12'),
        _txn('c', 'commission', -46, description: 'Commission on ride #A12'),
        _txn('d', 'subscription', -149, description: 'Subscription: Weekly Pass'),
      ];
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage()));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('wallet_balance')), findsOneWidget);
        for (final a in kWalletQuickAdd) {
          expect(find.descendant(of: find.byKey(const ValueKey('wallet_quick_add')), matching: find.text('+₹$a')), findsOneWidget);
        }
        expect(find.text('Add balance'), findsOneWidget);
        expect(find.text('Withdraw'), findsOneWidget);
        expect(find.text('4 entries'), findsOneWidget);
        // Credit green with +, debit red with −; an icon per kind; the date.
        Text amount(String id, String text) => tester.widget<Text>(
            find.descendant(of: find.byKey(ValueKey('wallet_txn_$id')), matching: find.text(text)));
        expect(amount('a', '+₹500').style!.color, AppColors.green);
        expect(amount('c', '-₹46').style!.color, AppColors.red);
        expect(find.descendant(of: find.byKey(const ValueKey('wallet_txn_a')), matching: find.byIcon(Icons.add_card_rounded)), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('wallet_txn_b')), matching: find.byIcon(Icons.local_taxi_rounded)), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('wallet_txn_c')), matching: find.byIcon(Icons.percent_rounded)), findsOneWidget);
        expect(find.textContaining('1 Dec, '), findsNWidgets(4));
        expect(find.text('Captain Pass: Weekly Pass'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('wallet_filter_added')));
        await tester.pump();
        expect(find.byKey(const ValueKey('wallet_txn_a')), findsOneWidget);
        expect(find.byKey(const ValueKey('wallet_txn_b')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('wallet_filter_earnings')));
        await tester.pump();
        expect(find.byKey(const ValueKey('wallet_txn_b')), findsOneWidget);
        expect(find.byKey(const ValueKey('wallet_txn_a')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('wallet_filter_commission')));
        await tester.pump();
        expect(find.byKey(const ValueKey('wallet_txn_c')), findsOneWidget);
        expect(find.byKey(const ValueKey('wallet_txn_d')), findsOneWidget, reason: 'a pass bought is a charge too');
        expect(find.byKey(const ValueKey('wallet_txn_b')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('wallet_filter_withdrawals')));
        await tester.pump();
        expect(find.byKey(const ValueKey('wallet_empty')), findsOneWidget);
        expect(find.text('No withdrawals yet'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('wallet_filter_all')));
        await tester.pump();
        expect(find.byKey(const ValueKey('wallet_history')), findsOneWidget);

        // FAQ
        expect(find.text('How the wallet works'), findsOneWidget);
        await tester.tap(find.text('Paid, but the balance did not change?'));
        await _pumpFor(tester, 400);
        expect(find.textContaining('It updates by itself within a minute'), findsOneWidget);

        // Pull to refresh: read again, the page stays (no full-screen spinner).
        final before = _calls('GET', '/auth/driver/wallet').length;
        _balance = 777;
        expect(find.ancestor(of: find.byKey(const ValueKey('wallet_list')), matching: find.byType(RefreshIndicator)), findsOneWidget);
        unawaited(tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show());
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await _pumpFor(tester, 1200);
        expect(_calls('GET', '/auth/driver/wallet').length, greaterThan(before));
        expect(find.text('₹ 777.00'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('no history at all: the empty state, no filter chips', (tester) async {
      _phone(tester);
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage()));
        await _pumpFor(tester);
      });
      expect(find.text('No transactions yet'), findsOneWidget);
      expect(find.byKey(const ValueKey('wallet_filters')), findsNothing);
      await _teardown(tester);
    });

    testWidgets('a negative balance: red card and the recharge line', (tester) async {
      _phone(tester);
      _balance = -40;
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage()));
        await _pumpFor(tester);
      });
      expect(find.text('₹ -40.00'), findsOneWidget);
      expect(find.text('Recharge to keep receiving rides'), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ #26 UPI QR payout ═════════════════════════════════════════════════════
  group('#26 UPI QR', () {
    const qrUrl = '/api/files/1733-qr.png';
    final picked = XFile.fromData(Uint8List.fromList(utf8.encode('PNG-QR-BYTES')), name: 'qr.png', mimeType: 'image/png');

    Future<void> openWithdraw(WidgetTester tester, {double balance = 1000}) async {
      await tester.pumpWidget(_app(WithdrawPage(balance: balance)));
      await _pumpFor(tester, 500);
    }

    test('bodies and the refusal line', () {
      expect(upiQrWithdrawalBody(500), {'amount': 500, 'method': 'upi_qr'});
      expect(upiQrWithdrawalBody(500.0), {'amount': 500, 'method': 'upi_qr'});
      expect(withdrawalRefusal({'code': 'upiQrRequired', 'error': 'x'}), 'Add your UPI QR first');
      expect(upiQrUrlOf({'banks': []}), '', reason: 'an older server sends no upiQrUrl');
      expect(upiQrUrlOf({'upiQrUrl': qrUrl}), qrUrl);
      expect(WithdrawalItem.fromJson({'_id': 'w', 'amount': 300, 'method': 'upi_qr'}).method, 'upi_qr');
    });

    testWidgets('add: pick → private upload with purpose upi_qr → saved with PUT → thumbnail with the token', (tester) async {
      _phone(tester);
      _banks = {'driverName': 'Suresh', 'banks': [
        {'_id': 'acc1', 'accountHolderName': 'Suresh', 'bankName': 'SBI', 'accountNumber': '12345678', 'ifscCode': 'SBIN0001'},
      ]};
      final sources = <ImageSource>[];
      WithdrawPage.pickImageForTest = (s) async {
        sources.add(s);
        return picked;
      };
      _api = (r) {
        if (_is(r, 'POST', '/upload')) return _json({'url': qrUrl, 'private': true});
        if (_is(r, 'PUT', '/auth/driver/banks')) return _json({'success': true, 'upiQrUrl': _body(r)['upiQrUrl']});
        return _server(r);
      };
      await _withApi(() async {
        await openWithdraw(tester);
        expect(find.byKey(const ValueKey('upi_qr_none')), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('upi_qr_add')));
        await tester.tap(find.byKey(const ValueKey('upi_qr_add')));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('upi_qr_camera')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('upi_qr_gallery')));
        await _pumpFor(tester, 800);
      });
      expect(sources, [ImageSource.gallery]);
      final up = _calls('POST', '/upload').single;
      expect(up.headers['content-type'], startsWith('multipart/form-data'));
      expect(up.headers['authorization'] ?? up.headers['Authorization'], 'Bearer t');
      expect(up.url.queryParameters, isEmpty, reason: 'private and purpose go as form fields');
      final form = latin1.decode(up.bodyBytes);
      expect(form, contains('name="private"\r\n\r\n1\r\n'));
      expect(form, contains('name="purpose"\r\n\r\nupi_qr\r\n'));
      // (XFile.fromData has no file name on this platform: the app names it.)
      expect(form, contains('name="file"; filename="'));
      expect(form, contains('PNG-QR-BYTES'));
      expect(_body(_calls('PUT', '/auth/driver/banks').single), {'upiQrUrl': qrUrl}, reason: "the server's own url");
      expect(find.text('UPI QR saved'), findsOneWidget);
      expect(find.byKey(const ValueKey('upi_qr_saved')), findsOneWidget);
      final img = tester.widget<Image>(find.byKey(const ValueKey('upi_qr_thumb')));
      final net = img.image as NetworkImage;
      expect(net.url, endsWith(qrUrl));
      expect(net.headers, {'Authorization': 'Bearer t'}, reason: 'a private file loads with the session token');
      await _teardown(tester);
    });

    testWidgets('remove: asks, then PUT {upiQrUrl: ""}', (tester) async {
      _phone(tester);
      _banks = {'driverName': 'Suresh', 'banks': <Map<String, dynamic>>[], 'upiQrUrl': qrUrl};
      _api = (r) => _is(r, 'PUT', '/auth/driver/banks') ? _json({'success': true, 'upiQrUrl': ''}) : _server(r);
      await _withApi(() async {
        await openWithdraw(tester);
        expect(find.byKey(const ValueKey('upi_qr_saved')), findsOneWidget);
        await tester.ensureVisible(find.byKey(const ValueKey('upi_qr_remove')));
        await tester.tap(find.byKey(const ValueKey('upi_qr_remove')));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('upi_qr_remove_confirm')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('upi_qr_remove_yes')));
        await _pumpFor(tester, 500);
      });
      expect(_body(_calls('PUT', '/auth/driver/banks').single), {'upiQrUrl': ''});
      expect(find.byKey(const ValueKey('upi_qr_none')), findsOneWidget);
      expect(find.text('UPI QR removed'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('withdraw to the QR: {amount, method: upi_qr}; the new balance is shared', (tester) async {
      _phone(tester);
      final dp = DriverProvider();
      // No bank account: the QR is the payout method.
      _banks = {'driverName': 'Suresh', 'banks': <Map<String, dynamic>>[], 'upiQrUrl': qrUrl};
      _api = (r) => _is(r, 'POST', '/auth/driver/withdraw')
          ? _json({'success': true, 'withdrawal': {'_id': 'w1', 'status': 'pending', 'method': 'upi_qr'}, 'walletBalance': 500})
          : _server(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const WithdrawPage(balance: 1000))),
            child: const Text('open')))), dp: dp));
        await tester.tap(find.text('open'));
        await _pumpFor(tester, 500);
        expect(tester.widget<Icon>(find.byKey(const ValueKey('upi_qr_radio'))).icon, Icons.radio_button_checked_rounded);
        await tester.enterText(find.byType(TextField).first, '500');
        await tester.ensureVisible(find.text('Withdraw now'));
        await tester.tap(find.text('Withdraw now'));
        await _pumpFor(tester, 800);
      });
      expect(_body(_calls('POST', '/auth/driver/withdraw').single), {'amount': 500, 'method': 'upi_qr'});
      expect(dp.walletBalance, 500);
      expect(find.byType(WithdrawPage), findsNothing);
      await _teardown(tester);
    });

    testWidgets('a bank and a QR: the driver picks either', (tester) async {
      _phone(tester);
      _banks = {'driverName': 'Suresh', 'upiQrUrl': qrUrl, 'banks': [
        {'_id': 'acc1', 'accountHolderName': 'Suresh', 'bankName': 'SBI', 'accountNumber': '12345678', 'ifscCode': 'SBIN0001'},
      ]};
      _api = (r) => _is(r, 'POST', '/auth/driver/withdraw') ? _json({'error': 'stop here'}, 400) : _server(r);
      Future<void> withdraw(WidgetTester tester) async {
        await tester.ensureVisible(find.text('Withdraw now'));
        await tester.tap(find.text('Withdraw now'));
        await _pumpFor(tester, 500);
      }
      await _withApi(() async {
        await openWithdraw(tester);
        await tester.enterText(find.byType(TextField).first, '500');
        // A saved bank account is chosen first.
        await withdraw(tester);
        await tester.ensureVisible(find.byKey(const ValueKey('upi_qr_choose')));
        await tester.tap(find.byKey(const ValueKey('upi_qr_choose')));
        await tester.pump();
        await withdraw(tester);
        await tester.ensureVisible(find.byKey(const ValueKey('withdraw_bank_0')));
        await tester.tap(find.byKey(const ValueKey('withdraw_bank_0')));
        await tester.pump();
        await withdraw(tester);
      });
      final bodies = _calls('POST', '/auth/driver/withdraw').map(_body).toList();
      expect(bodies, [
        {'amount': 500, 'accountId': 'acc1'},
        {'amount': 500, 'method': 'upi_qr'},
        {'amount': 500, 'accountId': 'acc1'},
      ]);
      await _teardown(tester);
    });

    testWidgets('400 upiQrRequired: "Add your UPI QR first", with the way to add one', (tester) async {
      _phone(tester);
      var qrGone = false;
      _banks = {'driverName': 'Suresh', 'banks': <Map<String, dynamic>>[], 'upiQrUrl': qrUrl};
      _api = (r) {
        if (_is(r, 'POST', '/auth/driver/withdraw')) {
          qrGone = true;
          return _json({'error': 'Add a UPI QR first', 'code': 'upiQrRequired'}, 400);
        }
        if (_is(r, 'GET', '/auth/driver/banks') && qrGone) return _json({'driverName': 'Suresh', 'banks': []});
        return _server(r);
      };
      await _withApi(() async {
        await openWithdraw(tester);
        await tester.enterText(find.byType(TextField).first, '500');
        await tester.ensureVisible(find.text('Withdraw now'));
        await tester.tap(find.text('Withdraw now'));
        await _pumpFor(tester, 600);
      });
      expect(find.byKey(const ValueKey('withdraw_upi_qr_required')), findsOneWidget);
      expect(find.text('Add your UPI QR first'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Add UPI QR'), findsOneWidget);
      expect(find.byKey(const ValueKey('upi_qr_none')), findsOneWidget, reason: 'the accounts were read again');
      expect(find.byType(WithdrawPage), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('history: a QR payout says UPI QR', (tester) async {
      _phone(tester);
      _api = (r) => _is(r, 'GET', '/auth/driver/withdraw')
          ? _json({'withdrawals': [{'_id': 'w9', 'amount': 300, 'status': 'approved', 'method': 'upi_qr', 'createdAt': '2026-11-25T10:00:00Z'}]})
          : _server(r);
      await _withApi(() => openWithdraw(tester));
      expect(find.descendant(of: find.byKey(const ValueKey('withdrawal_w9')), matching: find.textContaining('UPI QR')), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ #28 Captain Pass benefits ═════════════════════════════════════════════
  group('#28 Captain Pass benefits', () {
    test("the plan's own benefits win; otherwise they are made from its fields", () {
      expect(passBenefits({'benefits': ['Zero commission', ' ', 'Priority support'], 'commissionPercentWhileActive': 0}),
          ['Zero commission', 'Priority support']);
      expect(passBenefits({'durationDays': 7, 'commissionPercentWhileActive': 0}), [
        '0% commission on all rides',
        'Valid 7 days',
        'Keep 100% of your fare',
        'Works on every vehicle type',
      ]);
      expect(passBenefits({'durationDays': 1, 'commissionPercentWhileActive': 5, 'services': ['taxi', 'outstation'], 'vehicleTypes': ['Cab', 'Prime Sedan']}), [
        '5% commission on Taxi, Outstation rides',
        'Valid 1 day',
        'Works on Cab, Prime Sedan',
      ], reason: 'no "Keep 100%" when a commission is still taken');
      expect(passBenefits({'durationDays': 30, 'services': ['delivery']}).first, '0% commission on Parcel rides',
          reason: 'no commission field = 0');
    });

    testWidgets('the page: "Why Captain Pass", and a benefits box on every plan', (tester) async {
      _phone(tester, const Size(400, 2600));
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) {
          return _json({'current': {'active': false}, 'history': [], 'walletBalance': 500, 'plans': [
            {'_id': 'p1', 'name': 'Weekly Pass', 'price': 149, 'durationDays': 7, 'commissionPercentWhileActive': 0, 'benefits': ['Priority support']},
            {'_id': 'p2', 'name': 'Day Pass', 'price': 30, 'durationDays': 1, 'commissionPercentWhileActive': 0, 'services': ['taxi']},
          ]});
        }
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('pass_why')), findsOneWidget);
      expect(find.text('Why Captain Pass?'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('pass_benefits_p1')), matching: find.text('Priority support')), findsOneWidget);
      final p2 = find.byKey(const ValueKey('pass_benefits_p2'));
      expect(find.descendant(of: p2, matching: find.text('0% commission on Taxi rides')), findsOneWidget);
      expect(find.descendant(of: p2, matching: find.text('Valid 1 day')), findsOneWidget);
      expect(find.descendant(of: p2, matching: find.text('Keep 100% of your fare')), findsOneWidget);
      expect(find.descendant(of: p2, matching: find.text('Works on every vehicle type')), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ #29 / #22 Rate card ═══════════════════════════════════════════════════
  group('#29/#22 rate card', () {
    final card = {
      'zone': 'Rajkot', 'myVehicleType': 'Cab',
      // The server still sends commission figures and the pass: none shows.
      'pass': {'active': true, 'commissionPercent': 0, 'services': ['taxi']},
      'cards': [
        {'vehicleType': 'Bike', 'baseFare': 20, 'perKm': 6, 'perMin': 0.5, 'minFare': 20, 'commissionPercent': 15},
        {'vehicleType': 'Cab', 'baseFare': 40, 'perKm': 12, 'perMin': 1, 'minFare': 80, 'baseKm': 2, 'waitingPerMin': 2, 'freeWaitMin': 5,
          'commissionPercent': 20, 'isMine': true, 'other': {
            'rental': [{'hours': 4, 'km': 40, 'price': 899, 'extraHourRate': 150, 'extraKmRate': 12, 'nightCharge': 150, 'commissionPercent': 20}],
            'outstation': {'baseFare': 300, 'minFare': 250, 'perKm': 11, 'perHour': 0, 'nightHaltCharge': 300, 'driverAllowance': 200, 'commissionPercent': 18},
            'delivery': {'baseFare': 30, 'minFare': 40, 'perKm': 8, 'perKg': 2, 'commissionPercent': 10},
            'hire_driver': {'perHour': 120, 'minFare': 240, 'commissionPercent': 10},
          }},
      ],
    };

    test('one base fare: the higher of base and minimum', () {
      expect(baseFareShown(40, 80), 80);
      expect(baseFareShown(50, 50), 50);
      expect(baseFareShown(300, 250), 300);
      expect(baseFareShown(0, 0), 0);
    });

    testWidgets('fares only: no commission anywhere, one Base fare per service, a card per service', (tester) async {
      _phone(tester, const Size(400, 3000));
      _api = (r) => _is(r, 'GET', '/auth/driver/ratecard') ? _json(card) : _server(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(const RateCardPage()));
        await _pumpFor(tester);
      });
      expect(find.text('Cab fares'), findsOneWidget, reason: "the driver's own vehicle first");
      for (final s in ['taxi', 'rental', 'outstation', 'delivery', 'hire']) {
        expect(find.byKey(ValueKey('rate_service_$s')), findsOneWidget, reason: s);
      }
      // No commission, in any form.
      expect(find.textContaining('%'), findsNothing);
      expect(find.textContaining(RegExp('commission', caseSensitive: false)), findsNothing);
      expect(find.textContaining('Gora takes'), findsNothing);
      expect(find.textContaining('You get'), findsNothing);
      expect(find.byIcon(Icons.percent_rounded), findsNothing);
      // One base fare per service, never a minimum fare beside it.
      expect(find.text('Minimum fare'), findsNothing);
      expect(find.textContaining('Min fare'), findsNothing);
      String baseIn(String service) {
        final rows = find.descendant(of: find.byKey(ValueKey('rate_service_$service')), matching: find.text('Base fare'));
        expect(rows, findsOneWidget, reason: service);
        final row = find.ancestor(of: rows, matching: find.byType(Row)).first;
        return tester.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text))).last.data!;
      }
      expect(baseIn('taxi'), '₹80', reason: 'min 80 > base 40');
      expect(baseIn('outstation'), '₹300', reason: 'base 300 > min 250');
      expect(baseIn('delivery'), '₹40');
      expect(baseIn('hire'), '₹240');
      expect(find.text('Base fare'), findsNWidgets(4));
      // Clear rows.
      expect(find.text('4 h / 40 km'), findsOneWidget);
      expect(find.text('Extra hour ₹150 · Extra km ₹12 · Night +₹150'), findsOneWidget);
      expect(find.text('Driver allowance'), findsOneWidget);
      expect(find.text('Per kg'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('rate_example_Cab')), matching: find.text('₹91')), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('another vehicle: tap it and its fares show', (tester) async {
      _phone(tester, const Size(400, 2000));
      _api = (r) => _is(r, 'GET', '/auth/driver/ratecard') ? _json(card) : _server(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(const RateCardPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('rate_vehicle_Bike')));
        await tester.pump();
      });
      expect(find.text('Bike fares'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('rate_taxi_base')), matching: find.text('₹20')), findsOneWidget);
      // Bike: base = minimum, so the base fare covers the first km.
      expect(find.descendant(of: find.byKey(const ValueKey('rate_taxi_base')), matching: find.text('Includes the first 2 km')), findsOneWidget);
      expect(find.byKey(const ValueKey('rate_service_rental')), findsNothing, reason: 'the bike has only taxi fares');
      await tester.tap(find.byKey(const ValueKey('rate_vehicle_Cab')));
      await tester.pump();
      // Cab: minimum ₹80 above base ₹40 — shown as the least a ride costs, so
      // it adds up with the worked example below it.
      expect(find.descendant(of: find.byKey(const ValueKey('rate_taxi_base')), matching: find.text('₹80')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('rate_taxi_base')), matching: find.text('The least any ride costs')), findsOneWidget);
      expect(find.text('Includes the first 2 km'), findsNothing);
      await _teardown(tester);
    });
  });

  // ══ #1 / #2 Going online refused ═════════════════════════════════════════
  group('#1/#2 going online refused', () {
    test('the refusal is read from the reply', () {
      final low = OnlineGate.fromResponse({'error': 'Keep at least ₹200…', 'code': 'LOW_WALLET', 'minWallet': 200, 'walletBalance': 50, 'service': 'taxi', '_status': 409})!;
      expect(low.isLowWallet, isTrue);
      expect(low.shortfall, 150);
      expect(low.lowWalletText, 'Keep at least ₹200 in your wallet for Taxi rides. Your balance: ₹50');
      expect(OnlineGate.fromResponse({'code': 'LOW_WALLET', 'minWallet': 300, 'walletBalance': 12.5, 'service': 'delivery'})!.lowWalletText,
          'Keep at least ₹300 in your wallet for Parcel rides. Your balance: ₹13');
      expect(OnlineGate.fromResponse({'code': 'PASS_REQUIRED', 'error': 'x'})!.isLowWallet, isFalse);
      expect(OnlineGate.fromResponse({'code': 'VEHICLE_IN_USE', 'error': 'x'}), isNull);
      expect(OnlineGate.fromResponse({'error': 'x'}), isNull);
    });

    for (final c in ['LOW_WALLET', 'PASS_REQUIRED']) {
      testWidgets('the home bloc: 409 $c → the gate state, still offline', (tester) async {
        HomeState? last;
        HomeBloc? bloc;
        await tester.runAsync(() => _withApi(() async {
              _api = (r) => _is(r, 'POST', '/auth/driver/online')
                  ? _json({'error': 'refused', 'code': c, 'minWallet': 200, 'walletBalance': 50, 'service': 'taxi'}, 409)
                  : null;
              bloc = HomeBloc();
              final next = bloc!.stream.firstWhere((s) => s is OnlineGateRefusedState || s is GoOnlineFailedState || s is OnlineStatusChanged)
                  .timeout(const Duration(seconds: 5));
              bloc!.add(ToggleOnlineEvent(true));
              last = await next;
              await bloc!.close();
            }));
        expect(last, isA<OnlineGateRefusedState>());
        expect((last as OnlineGateRefusedState).gate.code, c);
        expect(bloc!.isOnline, isFalse);
      });
    }

    testWidgets('LOW_WALLET on home: the sheet, Add balance with the shortfall, then online again', (tester) async {
      _phone(tester, const Size(400, 900));
      var online = false;
      var posts = 0;
      AddBalanceSheet.payForTest = (a) async => _credit(a);
      _balance = 50;
      await _withApi(() async {
        _api = (r) {
          if (_is(r, 'POST', '/auth/driver/online')) {
            posts++;
            final want = _body(r)['isOnline'] == true;
            if (want && _balance < 200) {
              return _json({'error': 'Keep at least ₹200…', 'code': 'LOW_WALLET', 'minWallet': 200, 'walletBalance': _balance, 'service': 'taxi'}, 409);
            }
            online = want;
            return _json({'success': true, 'isOnline': want});
          }
          if (_is(r, 'GET', '/rides/driver/active')) return _json({'ride': null});
          return _server(r);
        };
        await tester.pumpWidget(_app(const HomePage()));
        await _pumpFor(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('online_gate_low_wallet')), findsOneWidget);
        expect(find.text('Keep at least ₹200 in your wallet for Taxi rides. Your balance: ₹50'), findsOneWidget);
        expect(online, isFalse);
        await tester.tap(find.byKey(const ValueKey('online_gate_add_balance')));
        await _pumpFor(tester);
        expect(tester.widget<TextField>(find.byKey(const ValueKey('add_balance_amount'))).controller!.text, '150',
            reason: 'the shortfall, filled in');
        await tester.tap(find.text('Add ₹150'));
        await _pumpFor(tester, 1500);
      });
      expect(_balance, 200);
      expect(online, isTrue, reason: 'GO again once the money is confirmed');
      expect(posts, greaterThanOrEqualTo(2));
      expect(find.byKey(const ValueKey('online_gate_low_wallet')), findsNothing);
      await _teardown(tester);
    });

    testWidgets('the low-wallet sheet: a top-up that is still short does not go online', (tester) async {
      _phone(tester);
      var wentOnline = 0;
      AddBalanceSheet.payForTest = (a) async => _credit(a);
      _balance = 50;
      await _withApi(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: TextButton(
          onPressed: () => showOnlineGateSheet(context,
              const OnlineGate(code: 'LOW_WALLET', minWallet: 500, walletBalance: 50, service: 'taxi'),
              goOnline: () async => wentOnline++),
          child: const Text('refused'),
        )))));
        await tester.tap(find.text('refused'));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('online_gate_add_balance')));
        await _pumpFor(tester);
        await tester.enterText(find.byKey(const ValueKey('add_balance_amount')), '100');
        await tester.pump();
        await tester.tap(find.text('Add ₹100'));
        await _pumpFor(tester);
      });
      expect(_balance, 150);
      expect(wentOnline, 0);
      await _teardown(tester);
    });

    testWidgets('PASS_REQUIRED: the sheet, and Get Captain Pass opens the pass page', (tester) async {
      _phone(tester);
      await _withApi(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: TextButton(
          onPressed: () => showOnlineGateSheet(context, const OnlineGate(code: 'PASS_REQUIRED')),
          child: const Text('refused'),
        )))));
        await tester.tap(find.text('refused'));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('online_gate_pass_required')), findsOneWidget);
        expect(find.text('Only Captain Pass drivers can take rides now'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('online_gate_get_pass')));
        await _pumpFor(tester);
      });
      expect(find.byType(SubscriptionPage), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ #2 Captain Pass / commission modes ═══════════════════════════════════
  group('#2 plan rules', () {
    test('read from the profile; absent (older server) = both on; never both off', () {
      expect(PlanRules.fromProfile({'driver': {}}), PlanRules.both);
      expect(PlanRules.fromProfile({'planRules': {'captainPass': true, 'commission': false}}), const PlanRules(commission: false));
      expect(PlanRules.fromProfile({'driver': {'planRules': {'captainPass': false, 'commission': true}}}), const PlanRules(captainPass: false));
      expect(PlanRules.fromJson({'captainPass': false, 'commission': false}), PlanRules.both);
      expect(PlanRules.fromJson(null), PlanRules.both);
      final now = DateTime.utc(2026, 12, 2);
      expect(passActiveIn({'subscriptionActive': true, 'subscriptionExpiresAt': '2026-12-05T00:00:00Z'}, now), isTrue);
      expect(passActiveIn({'subscriptionActive': true, 'subscriptionExpiresAt': '2026-12-01T00:00:00Z'}, now), isFalse);
      expect(passActiveIn({'subscriptionActive': false}, now), isFalse);
    });

    test('the notices: A, B, C', () {
      const a = PlanRules(commission: false), b = PlanRules.both, c = PlanRules(captainPass: false);
      expect(planNoticeFor(a, passActive: false), PlanNotice.passNeeded);
      expect(planNoticeFor(a, passActive: true), PlanNotice.none);
      expect(planNoticeFor(b, passActive: false), PlanNotice.none);
      expect(planNoticeFor(b, passActive: true), PlanNotice.none);
      expect(planNoticeFor(c, passActive: true), PlanNotice.passPaused);
      expect(planNoticeFor(c, passActive: false), PlanNotice.none);
    });

    Future<void> wallet(WidgetTester tester) async {
      await tester.pumpWidget(_app(const WalletPage()));
      await _pumpFor(tester);
    }

    testWidgets('wallet, A without a pass: "Captain Pass needed to go online" with a buy button', (tester) async {
      _phone(tester);
      _rules = {'captainPass': true, 'commission': false};
      await _withApi(() async {
        await wallet(tester);
        expect(find.byKey(const ValueKey('plan_notice_pass_needed')), findsOneWidget);
        expect(find.text('Captain Pass needed to go online'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('plan_notice_buy')));
        await _pumpFor(tester);
      });
      expect(find.byType(SubscriptionPage), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('wallet, A with a pass / B: nothing special', (tester) async {
      _phone(tester);
      for (final setup in [
        () { _rules = {'captainPass': true, 'commission': false}; _passActive = true; },
        () { _rules = {'captainPass': true, 'commission': true}; _passActive = false; },
        () { _rules = null; _passActive = true; },
      ]) {
        setup();
        await _withApi(() => wallet(tester));
        expect(find.byKey(const ValueKey('plan_notice_pass_needed')), findsNothing);
        expect(find.byKey(const ValueKey('plan_notice_pass_paused')), findsNothing);
        await _teardown(tester);
      }
    });

    testWidgets('wallet, C with a pass: "paused by Gora — commission will be counted"; C without one: nothing', (tester) async {
      _phone(tester);
      _rules = {'captainPass': false, 'commission': true};
      _passActive = true;
      await _withApi(() => wallet(tester));
      expect(find.byKey(const ValueKey('plan_notice_pass_paused')), findsOneWidget);
      expect(find.text('Captain Pass is paused by Gora — commission will be counted on your rides until it is back.'), findsOneWidget);
      await _teardown(tester);
      _passActive = false;
      await _withApi(() => wallet(tester));
      expect(find.byKey(const ValueKey('plan_notice_pass_paused')), findsNothing);
      await _teardown(tester);
    });

    testWidgets('the notice widget for home: given rules, no provider needed', (tester) async {
      _phone(tester);
      var bought = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: PlanRulesNotice(
        rules: const PlanRules(commission: false), passActive: false, onBuyPass: () => bought++))));
      await tester.tap(find.byKey(const ValueKey('plan_notice_buy')));
      expect(bought, 1);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: PlanRulesNotice(rules: PlanRules.both, passActive: false))));
      expect(find.descendant(of: find.byType(PlanRulesNotice), matching: find.byType(Text)), findsNothing);
    });

    Map<String, dynamic> subscription({bool active = false}) => {
          'current': active
              ? {'active': true, 'planId': 'p1', 'planName': 'Weekly Pass', 'commissionPercent': 0,
                  'expiresAt': DateTime.now().toUtc().add(const Duration(days: 5)).toIso8601String()}
              : {'active': false},
          'history': [], 'walletBalance': 500,
          'plans': [{'_id': 'p1', 'name': 'Weekly Pass', 'price': 149, 'durationDays': 7, 'commissionPercentWhileActive': 0}],
        };

    testWidgets('pass page, C: plans unavailable, buy disabled; an active pass is shown paused', (tester) async {
      _phone(tester, const Size(400, 2400));
      _rules = {'captainPass': false, 'commission': true};
      _passActive = true;
      _api = (r) => _is(r, 'GET', '/auth/driver/subscription') ? _json(subscription(active: true)) : _server(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('pass_unavailable')), findsOneWidget);
      expect(find.text('Captain Pass is not available right now.'), findsOneWidget);
      expect(find.byKey(const ValueKey('plan_notice_pass_paused')), findsOneWidget);
      expect(find.text('Paused (normal rate)'), findsOneWidget, reason: "the pass's 0% does not apply while paused");
      expect(find.text('0%'), findsNothing);
      expect(find.byKey(const ValueKey('pass_why')), findsNothing);
      final buy = find.descendant(of: find.byKey(const ValueKey('pass_buy_p1')), matching: find.byType(ElevatedButton));
      expect(tester.widget<ElevatedButton>(buy).onPressed, isNull);
      expect(find.text('Not available right now'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('pass page, A without a pass: the notice (no extra button — the plans are right there)', (tester) async {
      _phone(tester, const Size(400, 2400));
      _rules = {'captainPass': true, 'commission': false};
      _api = (r) => _is(r, 'GET', '/auth/driver/subscription') ? _json(subscription()) : _server(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('plan_notice_pass_needed')), findsOneWidget);
      expect(find.byKey(const ValueKey('plan_notice_buy')), findsNothing);
      final buy = find.descendant(of: find.byKey(const ValueKey('pass_buy_p1')), matching: find.byType(ElevatedButton));
      expect(tester.widget<ElevatedButton>(buy).onPressed, isNotNull);
      await _teardown(tester);
    });

    testWidgets('buying while Gora switched passes off: 409 PASS_OFF is explained', (tester) async {
      _phone(tester, const Size(400, 2400));
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) return _json(subscription());
        if (_is(r, 'GET', '/payment/config')) return _json({'razorpay': {'enabled': false}});
        if (_is(r, 'POST', '/auth/driver/subscription/buy')) {
          return _json({'error': 'Captain Pass is not available right now.', 'code': 'PASS_OFF'}, 409);
        }
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_pay_wallet')));
        await _pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('pass_off_snack')), findsOneWidget);
      await _teardown(tester);
    });

    // ── Terms & conditions and GST before buying ───────────────────────────
    test('built-in terms: GST only when set, the mode decides the no-pass line, own terms replace them', () {
      final plain = captainPassTerms(gstPercent: 0);
      expect(plain.any((t) => t.contains('GST')), isFalse, reason: 'no GST line while GST is off');
      expect(plain, contains('Once bought, a pass cannot be refunded.'));
      expect(plain, contains('Without an active pass, the normal commission is taken on every ride.'));
      expect(plain, contains('Every pass has an expiry date and stops working after it.'));
      expect(plain.length, 5);
      final gst = captainPassTerms(gstPercent: 18, rules: const PlanRules(captainPass: true, commission: false));
      expect(gst.first, 'GST of 18% is added to the pass price.');
      expect(gst, contains('You get ride requests only while your Captain Pass is active.'));
      expect(gst, isNot(contains('Without an active pass, the normal commission is taken on every ride.')));
      expect(captainPassTerms(gstPercent: 18, own: ['Own rule']), ['Own rule']);
      expect(passMoney(39), '39');
      expect(passMoney(7.02), '7.02');
      expect(passMoney(46.0), '46');
      expect(passTotal({'price': 39, 'total': 46.02}), 46.02);
      expect(passTotal({'price': 149}), 149, reason: 'an older server: the price');
    });

    Map<String, dynamic> gstSubscription({num wallet = 40, List<String> terms = const [], List history = const []}) => {
          'current': {'active': false}, 'history': history, 'walletBalance': wallet,
          'captainPass': {'gstPercent': 18, 'terms': terms},
          'plans': [{'_id': 'g1', 'name': 'Day Pass', 'price': 39, 'durationDays': 1, 'commissionPercentWhileActive': 0,
            'gstPercent': 18, 'gstAmount': 7.02, 'total': 46.02},
            {'_id': 'g2', 'name': 'Week Pass', 'price': 149, 'durationDays': 7, 'commissionPercentWhileActive': 0,
            'gstPercent': 18, 'gstAmount': 26.82, 'total': 175.82}],
        };

    testWidgets('GST on: "+ ₹7.02 GST" on the plan, the terms card, and the sheet shows the breakdown and the terms', (tester) async {
      _phone(tester, const Size(400, 2600));
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) return _json(gstSubscription());
        if (_is(r, 'GET', '/payment/config')) return _json({'razorpay': {'enabled': false}});
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
      });
      expect(tester.widget<Text>(find.byKey(const ValueKey('pass_gst_g1'))).data, '+ ₹7.02 GST');
      expect(find.text('≈ ₹25/day'), findsOneWidget, reason: 'per day on what is paid: 175.82 / 7');
      final card = find.byKey(const ValueKey('pass_terms'));
      expect(find.descendant(of: card, matching: find.text('Read terms & conditions')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('GST of 18% is added to the pass price.')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Once bought, a pass cannot be refunded.')), findsOneWidget);
      await _withApi(() async {
        await tester.tap(find.byKey(const ValueKey('pass_buy_g1')));
        await _pumpFor(tester);
      });
      expect(find.descendant(of: find.byKey(const ValueKey('pass_pay_total')), matching: find.text('Pay ₹39 + ₹7.02 (18% GST) = ₹46.02')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('pass_sheet_terms')), matching: find.text('Once bought, a pass cannot be refunded.')), findsOneWidget);
      // ₹40 covers the price but not price + GST: the wallet cannot pay.
      expect(find.text('Balance ₹40 — not enough, add money first'), findsOneWidget);
      expect(tester.widget<CapTile>(find.byKey(const ValueKey('pass_pay_wallet'))).onTap, isNull);
      await _teardown(tester);
    });

    testWidgets('GST on, enough in the wallet: the wallet line deducts the total', (tester) async {
      _phone(tester, const Size(400, 2600));
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) return _json(gstSubscription(wallet: 50));
        if (_is(r, 'GET', '/payment/config')) return _json({'razorpay': {'enabled': false}});
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_buy_g1')));
        await _pumpFor(tester);
      });
      expect(find.text('Balance ₹50 — ₹46.02 will be deducted'), findsOneWidget);
      expect(tester.widget<CapTile>(find.byKey(const ValueKey('pass_pay_wallet'))).onTap, isNotNull);
      await _teardown(tester);
    });

    testWidgets('GST on: the wallet buy sends the total shown; a price change since (409) is explained and the page reloads', (tester) async {
      _phone(tester, const Size(400, 2600));
      var gets = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) { gets++; return _json(gstSubscription(wallet: 50)); }
        if (_is(r, 'GET', '/payment/config')) return _json({'razorpay': {'enabled': false}});
        if (_is(r, 'POST', '/auth/driver/subscription/buy')) {
          return _json({'error': 'The pass price has changed. Please check the new price and try again.', 'code': 'PASS_PRICE_CHANGED', 'total': 47.2}, 409);
        }
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_buy_g1')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_pay_wallet')));
        await _pumpFor(tester);
      });
      final buys = _calls('POST', '/auth/driver/subscription/buy');
      expect(buys, hasLength(1));
      expect(_body(buys.single), {'planId': 'g1', 'expectedTotal': 46.02});
      expect(find.byKey(const ValueKey('pass_price_changed_snack')), findsOneWidget);
      expect(gets, greaterThanOrEqualTo(2), reason: 'the page reloads to show the new price');
      await _teardown(tester);
    });

    testWidgets("no GST (or an older server): no GST anywhere, the sheet says the price; the admin's own terms replace the built-in ones", (tester) async {
      _phone(tester, const Size(400, 2600));
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) {
          return _json({...subscription(), 'captainPass': {'gstPercent': 0, 'terms': ['Pass rules by Gora', 'Second rule']},
            'history': [{'planName': 'Day Pass', 'price': 39, 'gstAmount': 7.02, 'total': 46.02, 'status': 'expired',
              'startedAt': '2026-12-01T00:00:00Z', 'expiresAt': '2026-12-02T00:00:00Z'}]});
        }
        if (_is(r, 'GET', '/payment/config')) return _json({'razorpay': {'enabled': false}});
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage()));
        await _pumpFor(tester);
      });
      expect(find.byKey(const ValueKey('pass_gst_p1')), findsNothing);
      final card = find.byKey(const ValueKey('pass_terms'));
      expect(find.descendant(of: card, matching: find.text('Pass rules by Gora')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Second rule')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Once bought, a pass cannot be refunded.')), findsNothing);
      expect(find.text('₹46.02'), findsOneWidget, reason: 'a past pass shows what was paid (price + GST)');
      await _withApi(() async {
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await _pumpFor(tester);
      });
      expect(find.descendant(of: find.byKey(const ValueKey('pass_pay_total')), matching: find.text('Pay ₹149')), findsOneWidget);
      expect(find.text('Balance ₹500 — ₹149 will be deducted'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('a pass paid from the wallet: the new balance is shared at once', (tester) async {
      _phone(tester, const Size(400, 2400));
      final dp = DriverProvider();
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/subscription')) return _json(subscription());
        if (_is(r, 'POST', '/auth/driver/subscription/buy')) {
          _balance = 351;
          return _json({'success': true, 'expiresAt': '2026-12-09T09:00:00.000Z', 'walletBalance': 351});
        }
        return _server(r);
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const CaptainPassPage(), dp: dp));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_buy_p1')));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('pass_pay_wallet')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(dp.walletBalance, 351);
        await _pumpFor(tester);
      });
      await _teardown(tester);
    });
  });

  // ══ 320 px, dark, Hindi ═══════════════════════════════════════════════════
  group('320 px + dark + Hindi', () {
    final screens = <({String name, Widget Function() page, String hindi, void Function() setup})>[
      (
        name: 'Wallet',
        page: () => const WalletPage(),
        hindi: 'लेन-देन',
        setup: () {
          _rules = {'captainPass': true, 'commission': false};
          _balance = 1249999.75;
          _txns = [
            _txn('a', 'recharge', 500, description: 'Wallet recharge via Razorpay (pay_ABCDEFGHIJKLMNOP)'),
            _txn('b', 'withdrawal_hold', -12000, description: 'Withdrawal requested to State Bank of India ****5678 (on hold until processed)'),
            _txn('c', 'some_new_type_with_a_long_name', -9, description: ''),
          ];
        },
      ),
      (
        name: 'Withdraw with a QR',
        page: () => const WithdrawPage(balance: 1249999.75),
        hindi: 'इस QR कोड वाली UPI ID पर पैसे भेजे जाएंगे',
        setup: () {
          _banks = {'driverName': 'Suresh Kumar Patel', 'upiQrUrl': '/api/files/qr.png', 'banks': [
            {'_id': 'acc1', 'accountHolderName': 'Suresh', 'bankName': 'State Bank of India, Main Branch', 'accountNumber': '123456789012', 'ifscCode': 'SBIN0001234'},
          ]};
        },
      ),
      (
        name: 'Withdraw, no QR',
        page: () => const WithdrawPage(balance: 50),
        hindi: 'UPI QR जोड़ें',
        setup: () {},
      ),
      (
        name: 'Captain Pass (A)',
        page: () => const CaptainPassPage(),
        hindi: 'कैप्टन पास क्यों?',
        setup: () {
          _rules = {'captainPass': true, 'commission': false};
          _api = (r) => _is(r, 'GET', '/auth/driver/subscription')
              ? _json({'current': {'active': false}, 'history': [], 'walletBalance': 500, 'plans': [
                  {'_id': 'p1', 'name': 'Monthly Unlimited Super Saver Pass', 'price': 1499, 'durationDays': 30, 'commissionPercentWhileActive': 0,
                    'services': ['taxi', 'rental', 'outstation', 'delivery', 'hire_driver'], 'vehicleTypes': ['Cab', 'Prime Sedan', 'Prime SUV']},
                ]})
              : _server(r);
        },
      ),
      (
        name: 'Captain Pass (C, active)',
        page: () => const CaptainPassPage(),
        hindi: 'कैप्टन पास अभी उपलब्ध नहीं है।',
        setup: () {
          _rules = {'captainPass': false, 'commission': true};
          _passActive = true;
          _api = (r) => _is(r, 'GET', '/auth/driver/subscription')
              ? _json({'current': {'active': true, 'planName': 'Weekly Pass', 'commissionPercent': 0,
                  'expiresAt': DateTime.now().toUtc().add(const Duration(days: 3)).toIso8601String()},
                  'history': [], 'walletBalance': 500, 'plans': [{'_id': 'p1', 'name': 'Weekly Pass', 'price': 149, 'durationDays': 7}]})
              : _server(r);
        },
      ),
      (
        name: 'Rate card',
        page: () => const RateCardPage(),
        hindi: 'बेस किराया',
        setup: () {
          _api = (r) => _is(r, 'GET', '/auth/driver/ratecard')
              ? _json({'zone': 'Ahmedabad Metropolitan Region', 'cards': [
                  {'vehicleType': 'Prime SUV Extra Large Seven Seater', 'baseFare': 1249.5, 'perKm': 99.5, 'perMin': 12.5, 'minFare': 1249.5, 'isMine': true,
                    'waitingPerMin': 12.5, 'other': {
                      'rental': [{'hours': 12, 'km': 120, 'price': 12499, 'extraHourRate': 499, 'extraKmRate': 49, 'nightCharge': 999}],
                      'outstation': {'baseFare': 2999, 'minFare': 2999, 'perKm': 49, 'perHour': 199, 'nightHaltCharge': 1499, 'driverAllowance': 999},
                      'delivery': {'baseFare': 99, 'minFare': 99, 'perKm': 19, 'perKg': 9},
                      'hire_driver': {'perHour': 299, 'minFare': 599},
                    }},
                  {'vehicleType': 'Bike', 'baseFare': 20, 'perKm': 6, 'perMin': 0.5, 'minFare': 20},
                ]})
              : _server(r);
        },
      ),
    ];

    for (final s in screens) {
      for (final size in const [Size(320, 640), Size(320, 2800)]) {
        testWidgets('${s.name} at ${size.width.toInt()}x${size.height.toInt()}: dark, Hindi, no overflow', (tester) async {
          _phone(tester, size);
          s.setup();
          L10n.debugSet('hi');
          AppColors.dark = true;
          await _withApi(() async {
            await tester.pumpWidget(_app(s.page(), dark: true));
            await _pumpFor(tester, 800);
          });
          final error = tester.takeException();
          if (error != null) debugPrint(error is FlutterError ? error.toStringDeep() : '$error');
          expect(error, isNull);
          if (size.height > 1000) expect(find.textContaining(s.hindi), findsWidgets, reason: s.hindi);
          await _teardown(tester);
        });
      }
    }

    for (final gate in const [
      OnlineGate(code: 'LOW_WALLET', minWallet: 10000, walletBalance: -1249999, service: 'hire_driver'),
      OnlineGate(code: 'PASS_REQUIRED'),
    ]) {
      testWidgets('the ${gate.code} sheet at 320 px: dark, Hindi, no overflow', (tester) async {
        _phone(tester, const Size(320, 640));
        L10n.debugSet('hi');
        AppColors.dark = true;
        await tester.pumpWidget(_app(dark: true, Builder(builder: (context) => Scaffold(body: TextButton(
          onPressed: () => showOnlineGateSheet(context, gate),
          child: const Text('go'),
        )))));
        await tester.tap(find.text('go'));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        expect(find.text(gate.isLowWallet ? 'ऑनलाइन होने के लिए बैलेंस जोड़ें' : 'अभी सिर्फ़ कैप्टन पास वाले ड्राइवर राइड ले सकते हैं'), findsOneWidget);
        if (gate.isLowWallet) {
          expect(find.text('ड्राइवर हायर राइड के लिए वॉलेट में कम से कम ₹10000 रखें। आपका बैलेंस: ₹-1249999'), findsOneWidget);
        }
        await _teardown(tester);
      });
    }

    testWidgets('the wallet in Hindi: tabs, FAQ and empty states translated', (tester) async {
      _phone(tester, const Size(320, 2400));
      L10n.debugSet('hi');
      _txns = [_txn('a', 'recharge', 500)];
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage()));
        await _pumpFor(tester);
        expect(find.text('सभी'), findsOneWidget);
        expect(find.text('जोड़े गए'), findsOneWidget);
        expect(find.text('कमाई'), findsOneWidget);
        expect(find.text('कमीशन'), findsOneWidget);
        expect(find.text('निकासी'), findsOneWidget);
        expect(find.text('वॉलेट कैसे काम करता है'), findsOneWidget);
        expect(find.text('पैसे कैसे जोड़ें?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('wallet_filter_withdrawals')));
        await tester.pump();
        expect(find.text('अभी तक कोई निकासी नहीं'), findsOneWidget);
      });
      await _teardown(tester);
    });
  });
}
