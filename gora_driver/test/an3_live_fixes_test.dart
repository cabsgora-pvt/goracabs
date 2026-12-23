import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/core/widgets/date_field.dart' show DateField;
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/registration/document_detail_page.dart';
import 'package:gora_driver/features/registration/vehicle_details_page.dart';
import 'package:gora_driver/features/registration/vehicle_selection_page.dart' show VehicleFlowMode;
import 'package:gora_driver/features/wallet/bloc/wallet_bloc.dart';
import 'package:gora_driver/features/wallet/online_gate.dart';
import 'package:gora_driver/features/wallet/pages/wallet_page.dart';
import 'package:gora_driver/features/wallet/wallet_sync.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/widgets/captain_ui/captain_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Live test, 2026-12-23 (captain 1.7.8+30):
//  4  GO refused because the wallet is below the admin's negative limit (the
//     server's walletBlocked LOW_WALLET: minWallet is −max) said "Keep at
//     least ₹-500 in your wallet for Taxi rides". It now says "Your wallet is
//     below the allowed -₹500. Add ₹150 to go online.", written on the phone
//     from maxNegativeWallet and amountNeeded (or worked out from the
//     balance); the per-service LOW_WALLET line is unchanged.
//  5  Add vehicle: closing the expiry date picker, the camera / gallery sheet,
//     or coming back from a document page gave the last text field the
//     keyboard back, covering the form. The field's focus is dropped for good
//     first (dismissKeyboard), so nothing takes it back.
//  6  The wallet list showed a 0% commission as a green "+₹0": a row that
//     shows ₹0 is now neutral — grey "₹0", no sign. Real rows are unchanged.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _sent = <http.Request>[];
List<Map<String, dynamic>> _txns = [];
MockClient get _client => MockClient((req) async {
      _sent.add(req);
      final p = req.url.path;
      if (p.endsWith('/document-types')) {
        return _json({'documents': [
          {'key': 'rc', 'name': 'RC Book', 'category': 'vehicle', 'numberLabel': 'RC Book Number'},
          {'key': 'insurance', 'name': 'Vehicle Insurance', 'category': 'vehicle', 'numberLabel': 'Insurance Number',
            'needsBack': true, 'needsExpiry': true},
        ]});
      }
      if (p.endsWith('/auth/driver/wallet')) return _json({'balance': 120, 'transactions': _txns});
      return _json({});
    });
Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => _client);

final _navKey = GlobalKey<NavigatorState>();

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(navigatorKey: _navKey, theme: AppTheme.light, routes: AppRoutes.routes, home: home),
      ),
    );

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, [Size size = const Size(400, 1400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  while (tester.takeException() != null) {}
}

Map<String, String> _asset(String code) =>
    (jsonDecode(File('assets/l10n/$code.json').readAsStringSync()) as Map).map((k, v) => MapEntry('$k', '$v'));

/// Whether the text field [field] (a TextField / TextFormField) has focus.
bool _focused(WidgetTester tester, Finder field) =>
    tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).focusNode.hasFocus;

const _insurance = DocSpec(key: 'insurance', name: 'Vehicle Insurance', numberLabel: 'Insurance Number',
    needsBack: true, needsExpiry: true, category: 'vehicle');

void main() {
  setUp(() {
    _sent.clear();
    _txns = [];
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });
  tearDown(() {
    WalletSync.stopWatching();
    L10n.debugSet('en');
    DocumentDetailPage.pickOverride = null;
  });

  // ══ 4 · GO refused: wallet below the negative limit ══════════════════════
  group('4 · the wallet-block refusal says what to add, not "Keep at least ₹-500"', () {
    // goraadmin lib/driver-gates.ts walletBlockProblem, word for word.
    Map<String, dynamic> blocked({num balance = -650, num max = 500, bool withNeed = true}) => {
          'code': 'LOW_WALLET', 'walletBlocked': true, 'minWallet': -max, 'maxNegativeWallet': max,
          'walletBalance': balance, if (withNeed) 'amountNeeded': (-max - balance).ceil(), 'service': 'taxi',
          'error': 'Your wallet balance is ₹$balance, below the allowed -₹$max. Add at least ₹${(-max - balance).ceil()} to go online.',
          '_status': 409,
        };

    test('walletBlocked: "Your wallet is below the allowed -₹500. Add ₹150 to go online."', () {
      final g = OnlineGate.fromResponse(blocked())!;
      expect(g.isLowWallet, isTrue);
      expect(g.walletBlocked, isTrue);
      expect(g.lowWalletText, 'Your wallet is below the allowed -₹500. Add ₹150 to go online.');
      expect(g.lowWalletText, isNot(contains('Keep at least')));
      expect(g.lowWalletText, isNot(contains('₹-')));
      expect(g.shortfall, 150, reason: 'Add balance opens with what is missing');
    });

    test('no amountNeeded: worked out from the limit and the balance, rounded up', () {
      expect(OnlineGate.fromResponse(blocked(withNeed: false))!.lowWalletText,
          'Your wallet is below the allowed -₹500. Add ₹150 to go online.');
      final odd = OnlineGate.fromResponse(blocked(balance: -800.4, max: 750, withNeed: false))!;
      expect(odd.blockedNeed, 51);
      expect(odd.lowWalletText, 'Your wallet is below the allowed -₹750. Add ₹51 to go online.');
      // No maxNegativeWallet: the negative minWallet that comes with it.
      final noMax = OnlineGate.fromResponse({...blocked(withNeed: false)}..remove('maxNegativeWallet'))!;
      expect(noMax.lowWalletText, 'Your wallet is below the allowed -₹500. Add ₹150 to go online.');
      // Nothing to work with: the server's own sentence.
      final bare = OnlineGate.fromResponse({'code': 'LOW_WALLET', 'walletBlocked': true, 'error': 'Wallet blocked'})!;
      expect(bare.lowWalletText, 'Wallet blocked');
      expect(OnlineGate.fromResponse({'code': 'LOW_WALLET', 'walletBlocked': true})!.lowWalletText, 'Add balance to go online');
    });

    test('the per-service minimum is unchanged', () {
      final g = OnlineGate.fromResponse(
          {'error': 'Keep at least ₹200…', 'code': 'LOW_WALLET', 'minWallet': 200, 'walletBalance': 50, 'service': 'taxi'})!;
      expect(g.walletBlocked, isFalse);
      expect(g.lowWalletText, 'Keep at least ₹200 in your wallet for Taxi rides. Your balance: ₹50');
      expect(g.shortfall, 150);
      expect(g, isNot(OnlineGate.fromResponse(blocked())), reason: 'two refusals are told apart');
    });

    test('in all six languages, written on the phone', () {
      const key = 'Your wallet is below the allowed -₹{max}. Add ₹{need} to go online.';
      expect(hiStrings[key], allOf(contains('{max}'), contains('{need}')));
      L10n.debugSet('hi');
      final hi = OnlineGate.fromResponse(blocked())!.lowWalletText;
      expect(hi, allOf(contains('-₹500'), contains('₹150')));
      expect(hi, isNot(contains('wallet is below')));
      for (final c in ['gu', 'mr', 'pa', 'bn', 'raj']) {
        expect(_asset(c)[key], allOf(contains('{max}'), contains('{need}')), reason: c);
      }
    });

    testWidgets('the sheet shows it, with Add balance', (tester) async {
      _size(tester, const Size(400, 900));
      await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: TextButton(
            onPressed: () => showOnlineGateSheet(context, OnlineGate.fromResponse(blocked())!),
            child: const Text('refused'),
          )))));
      await tester.tap(find.text('refused'));
      await _pumpFor(tester);
      expect(find.byKey(const ValueKey('online_gate_low_wallet')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('online_gate_text'))).data,
          'Your wallet is below the allowed -₹500. Add ₹150 to go online.');
      expect(find.textContaining('Keep at least'), findsNothing);
      expect(find.byKey(const ValueKey('online_gate_add_balance')), findsOneWidget);
      await _teardown(tester);
    });
  });

  // ══ 5 · Add vehicle: the keyboard stays down ═════════════════════════════
  group('5 · the keyboard does not come back over the form', () {
    Future<Finder> openDoc(WidgetTester tester) async {
      _size(tester);
      await tester.pumpWidget(_app(const Scaffold(body: Text('HOME'))));
      unawaited(_navKey.currentState!.push<DocData>(MaterialPageRoute(builder: (_) => DocumentDetailPage(
            spec: _insurance, initial: DocData(), showSteps: false))));
      await _pumpFor(tester);
      final number = find.byType(TextField).first;
      await tester.enterText(number, 'POL9');
      await tester.pump();
      expect(_focused(tester, number), isTrue, reason: 'typing the number');
      expect(tester.testTextInput.isVisible, isTrue);
      return number;
    }

    testWidgets('document page: closing the expiry date picker', (tester) async {
      await _withApi(() async {
        final number = await openDoc(tester);
        await tester.tap(find.text('Select expiry date (dd-mm-yyyy)'));
        await _pumpFor(tester, 500);
        expect(find.byType(DatePickerDialog), findsOneWidget);
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 800);
        expect(find.byType(DatePickerDialog), findsNothing);
        expect(_focused(tester, number), isFalse, reason: 'the number field did not take the focus back');
        expect(tester.testTextInput.isVisible, isFalse, reason: 'no keyboard over the form');
        expect(find.textContaining('Select expiry date'), findsNothing, reason: 'the date was taken');

        // Cancel too.
        await tester.enterText(number, 'POL10');
        await tester.pump();
        await tester.tap(find.byType(DateField));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Cancel'));
        await _pumpFor(tester, 800);
        expect(_focused(tester, number), isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
      });
      await _teardown(tester);
    });

    testWidgets('document page: closing the camera / gallery sheet', (tester) async {
      DocumentDetailPage.pickOverride = (_) async => null; // the camera closed without a photo
      await _withApi(() async {
        final number = await openDoc(tester);
        await tester.ensureVisible(find.text('Tap to upload').first);
        await tester.tap(find.text('Tap to upload').first);
        await _pumpFor(tester, 500);
        await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
        await _pumpFor(tester, 800);
        expect(_focused(tester, number), isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
      });
      await _teardown(tester);
    });

    testWidgets('Add vehicle: back from a document page, the registration number does not take the keyboard',
        (tester) async {
      _size(tester, const Size(400, 1800));
      await _withApi(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(body: Center(child: TextButton(
              onPressed: () => Navigator.pushNamed(context, VehicleDetailsPage.route, arguments: {
                'vehicle': {'_id': 'cab', 'name': 'Cab', 'category': 'cab', 'services': ['taxi']},
                'mode': VehicleFlowMode.add,
              }),
              child: const Text('OPEN'),
            ))))));
        await tester.tap(find.text('OPEN'));
        await _pumpFor(tester, 900);
        expect(find.byKey(const ValueKey('vehicle_doc_rc')), findsOneWidget);
        final reg = find.byType(TextFormField).at(1);
        await tester.enterText(reg, 'gj05ab1234');
        await tester.pump();
        expect(_focused(tester, reg), isTrue);
        expect(tester.testTextInput.isVisible, isTrue);

        await tester.tap(find.byKey(const ValueKey('vehicle_doc_rc')));
        await _pumpFor(tester, 600);
        expect(find.byType(DocumentDetailPage), findsOneWidget);
        _navKey.currentState!.pop();
        await _pumpFor(tester, 800);
        expect(find.byType(DocumentDetailPage), findsNothing);
        expect(_focused(tester, reg), isFalse, reason: 'the registration number did not take the focus back');
        expect(tester.testTextInput.isVisible, isFalse, reason: 'no keyboard over the documents');
        expect(find.text('GJ05AB1234'), findsWidgets, reason: 'what was typed is kept');
      });
      await _teardown(tester);
    });
  });

  // ══ 6 · a 0% commission is not "+₹0" ═════════════════════════════════════
  group('6 · a ₹0 wallet row is neutral', () {
    final rows = [
      {'_id': 'c0', 'type': 'commission', 'amount': 0, 'description': 'Commission (0%)', 'createdAt': '2026-12-23T09:00:00Z'},
      {'_id': 'c1', 'type': 'commission', 'amount': -12, 'description': 'Commission (10%)', 'createdAt': '2026-12-23T08:00:00Z'},
      {'_id': 'e1', 'type': 'ride_earning', 'amount': 108, 'description': 'Ride', 'createdAt': '2026-12-23T08:00:00Z'},
      {'_id': 'c2', 'type': 'commission', 'amount': -0.2, 'description': 'Commission', 'createdAt': '2026-12-23T07:00:00Z'},
      {'_id': 'c3', 'type': 'commission', 'amount': -0.6, 'description': 'Commission', 'createdAt': '2026-12-23T07:00:00Z'},
    ];

    test('the bloc: "₹0" with no sign, marked zero; real rows keep their sign', () async {
      _txns = rows;
      // Made inside the mock's zone: the bloc's handlers run where it was made.
      final bloc = await _withApi(() async {
        final b = WalletBloc();
        final loaded = b.stream.firstWhere((s) => s is WalletLoaded).timeout(const Duration(seconds: 5));
        b.add(LoadWalletEvent());
        await loaded;
        return b;
      });
      final t = {for (final x in (bloc.state as WalletLoaded).transactions) x.id: x};
      await bloc.close();
      expect(t['c0']!.amount, '₹0');
      expect(t['c0']!.isZero, isTrue);
      expect(t['c2']!.amount, '₹0', reason: 'shows as ₹0, so it is ₹0');
      expect(t['c2']!.isZero, isTrue);
      expect(t['c1']!.amount, '-₹12');
      expect(t['c1']!.isZero, isFalse);
      expect(t['c3']!.amount, '-₹1');
      expect(t['c3']!.isZero, isFalse);
      expect(t['e1']!.amount, '+₹108');
      expect(t['e1']!.isZero, isFalse);
      expect(t.length, rows.length, reason: 'no row is hidden');
    });

    testWidgets('the wallet page: grey "₹0", never a green "+₹0"', (tester) async {
      _size(tester, const Size(400, 1800));
      _txns = rows.take(3).toList();
      await _withApi(() async {
        await tester.pumpWidget(_app(const WalletPage()));
        await _pumpFor(tester, 1200);
      });
      expect(find.text('+₹0'), findsNothing);
      final zero = find.descendant(of: find.byKey(const ValueKey('wallet_txn_c0')), matching: find.text('₹0'));
      expect(zero, findsOneWidget);
      expect(tester.widget<Text>(zero).style?.color, Cap.muted);
      final cut = find.descendant(of: find.byKey(const ValueKey('wallet_txn_c1')), matching: find.text('-₹12'));
      expect(tester.widget<Text>(cut).style?.color, AppColors.red);
      final earned = find.descendant(of: find.byKey(const ValueKey('wallet_txn_e1')), matching: find.text('+₹108'));
      expect(tester.widget<Text>(earned).style?.color, AppColors.green);
      await _teardown(tester);
    });
  });
}
