import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/legal_screens.dart';
import 'package:customer_app/screens/offers_screen.dart';
import 'package:customer_app/screens/outstation_screen.dart';
import 'package:customer_app/screens/parcel_bill_screen.dart';
import 'package:customer_app/screens/signup_screen.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/screens/welcome_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/app_contact.dart';
import 'package:customer_app/utils/pending_coupon.dart';
import 'package:customer_app/utils/saved_places.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/cancel_reasons_sheet.dart';
import 'package:customer_app/widgets/ride_ui/ride_ui.dart';

import 'active_ride_screen_test.dart' as ride;

// ─────────────────────────────────────────────────────────────────────────────
// Rider app: nothing promised that the server does not do.
//
//  A  Refer & Earn only while the admin has it on; honest copy; a friend's code
//     at sign-up goes to the server as referralCode.
//  B  The cancel sheet shows a fee only when one is actually taken, and where
//     it comes from (wallet / advance payment).
//  C  No fixed rupee "terms": hire extras gone, intercity terms from the
//     estimate, the parcel bill's "100% fee" line replaced.
//  D  Support email and legal links from the app config; the welcome screen's
//     T&Cs / Privacy Policy open the web pages.
//  E  iOS gets the same Google Maps key as Android.
//  F  Home / Work saved on the server (sync logic; the home screen side is in
//     home_v17_test.dart).
//  G  "High demand · 1.5×" on a surged fare.
//  H  Offers: couponCode, Copy, Apply to next ride; expired offers hidden.
//  I  No developer messages in front of riders.
//  J  The unreachable screens with made-up prices are gone.
//
// Every call goes to a MockClient; send-otp is never requested.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// Canned server: app config, referral, register, saved places, estimates.
class RiderFakeApi {
  Map<String, dynamic> config = {'app': 'user'};
  Map<String, dynamic> referral = const {};
  Map<String, dynamic> estimate = const {};
  Future<http.Response?> Function(http.Request req)? override;
  final requests = <http.Request>[];

  MockClient get client => MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/auth/user/send-otp')) fail('send-otp must never be called from tests');
        final o = await override?.call(req);
        if (o != null) return o;
        if (p.endsWith('/app-config')) return _json({'config': config});
        if (p.endsWith('/auth/user/referral')) return _json(referral);
        if (p.endsWith('/auth/user/register')) return _json({'error': 'Stopped by the test'}, 400);
        if (p.endsWith('/fare/estimate')) return _json(estimate);
        if (p.endsWith('/faqs')) return _json({'faqs': []});
        if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
        return _json({});
      });

  Iterable<http.Request> hits(String suffix, [String? method]) =>
      requests.where((r) => r.url.path.endsWith(suffix) && (method == null || r.method == method));
}

late RiderFakeApi server;
Future<T> act<T>(Future<T> Function() body) => http.runWithClient(body, () => server.client);

Widget _app(Widget home, {ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: home),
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
  await tester.pump(const Duration(seconds: 5));
  while (tester.takeException() != null) {}
}

/// URLs url_launcher was asked to open.
final launched = <String>[];

void main() {
  setUp(() {
    server = RiderFakeApi();
    launched.clear();
    ApiService.resetConfigCaches();
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      final url = (call.arguments as Map?)?['url'];
      if (url is String) launched.add(url);
      return true;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
  });

  // ── A · Refer & Earn ──────────────────────────────────────────────────────
  group('A · Refer & Earn', () {
    const howItPays75 =
        'When a friend signs up with your code and completes their first ride, you both get ₹75 in your Gora wallet.';

    for (final referral in <Object?>[null, {'enabled': false, 'rewardAmount': 100}]) {
      testWidgets('off (${referral == null ? 'not configured' : 'enabled: false'}): no Referral tab, nothing asked',
          (tester) async {
        server.config = {'app': 'user', 'offers': [], 'coupons': [], 'referral': ?referral};
        await act(() async {
          await tester.pumpWidget(_app(const OffersScreen()));
          await wait(tester, 400);
        });
        expect(find.text('Active Offers'), findsOneWidget);
        expect(find.text('Promo Codes'), findsOneWidget);
        expect(find.text('Referral'), findsNothing);
        expect(find.text('Refer & Earn'), findsNothing);
        expect(server.hits('/auth/user/referral'), isEmpty, reason: 'its stats are not even asked for');
      });
    }

    testWidgets('on: the honest copy, with the server\'s amount and stats', (tester) async {
      server.config = {
        'app': 'user', 'offers': [], 'coupons': [],
        'referral': {'enabled': true, 'rewardAmount': 100, 'message': 'Invite friends and earn rewards'},
      };
      server.referral = {'enabled': true, 'code': 'GORA7Q', 'rewardAmount': 75, 'referredCount': 7, 'referralEarnings': 225};
      _size(tester, const Size(400, 1600));
      await act(() async {
        await tester.pumpWidget(_app(const OffersScreen()));
        await wait(tester, 400);
        await tester.tap(find.text('Referral'));
        await tester.pumpAndSettle();
      });
      expect(find.text(howItPays75), findsOneWidget);
      expect(find.text('Invite friends and earn rewards'), findsOneWidget, reason: "the admin's own line");
      expect(find.text('GORA7Q'), findsOneWidget);
      expect(find.text('7'), findsOneWidget, reason: 'referredCount');
      expect(find.text('₹225'), findsOneWidget, reason: 'referralEarnings');
      expect(find.text('₹75'), findsOneWidget, reason: 'per referral');
      // The old promises.
      expect(find.textContaining('24 hours'), findsNothing);
      expect(find.textContaining('₹100'), findsNothing, reason: 'the rider\'s own answer wins over the config');
      expect(server.hits('/auth/user/referral'), hasLength(1));
    });

    testWidgets('on in the config but off in the rider\'s answer: hidden', (tester) async {
      server.config = {'app': 'user', 'offers': [], 'coupons': [], 'referral': {'enabled': true, 'rewardAmount': 100}};
      server.referral = {'enabled': false, 'code': 'GORA7Q', 'rewardAmount': 100, 'referredCount': 0, 'referralEarnings': 0};
      await act(() async {
        await tester.pumpWidget(_app(const OffersScreen()));
        await wait(tester, 400);
      });
      expect(find.text('Referral'), findsNothing);
    });

    Future<void> signUp(WidgetTester tester, {String? code}) async {
      _size(tester, const Size(400, 1600));
      await act(() async {
        await tester.pumpWidget(_app(const SignupScreen(phone: '9876543210')));
        await wait(tester, 300);
        await tester.enterText(find.widgetWithText(TextField, 'Enter your full name'), 'Asha Mehta');
        await tester.enterText(find.widgetWithText(TextField, 'Type to search city'), 'Jodhpur');
        await tester.pump();
        if (code != null) await tester.enterText(find.byKey(const ValueKey('signup-referral')), code);
        // No tick box any more: "By continuing, you agree…" sits above the
        // button (consent is recorded when the OTP is verified).
        expect(find.byKey(const ValueKey('signup-legal')), findsOneWidget);
        expect(find.byType(Checkbox), findsNothing);
        await tester.tap(find.widgetWithText(ElevatedButton, 'Create Account'));
        await wait(tester, 500);
      });
    }

    testWidgets('sign-up, on: an optional friend\'s code goes as referralCode', (tester) async {
      server.config = {'app': 'user', 'referral': {'enabled': true, 'rewardAmount': 75}};
      await signUp(tester, code: 'gora 7q!');
      expect(find.text('Referral code (optional)'), findsOneWidget);
      final body = jsonDecode(server.hits('/auth/user/register', 'POST').single.body) as Map<String, dynamic>;
      expect(body['referralCode'], 'GORA7Q', reason: 'letters and digits only, upper-cased');
      expect(body['name'], 'Asha Mehta');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('sign-up, on but left empty: no referralCode', (tester) async {
      server.config = {'app': 'user', 'referral': {'enabled': true, 'rewardAmount': 75}};
      await signUp(tester);
      final body = jsonDecode(server.hits('/auth/user/register', 'POST').single.body) as Map<String, dynamic>;
      expect(body.containsKey('referralCode'), isFalse);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('sign-up, off: no field, nothing sent', (tester) async {
      server.config = {'app': 'user', 'referral': {'enabled': false, 'rewardAmount': 75}};
      await signUp(tester);
      expect(find.text('Referral code (optional)'), findsNothing);
      expect(find.byKey(const ValueKey('signup-referral')), findsNothing);
      final body = jsonDecode(server.hits('/auth/user/register', 'POST').single.body) as Map<String, dynamic>;
      expect(body.containsKey('referralCode'), isFalse);
      await tester.pump(const Duration(seconds: 5));
    });

    test('register sends referralCode only when there is one', () async {
      await act(() => ApiService.register(name: 'A', city: 'B', email: '', idNumber: '', referralCode: ' ab12 '));
      await act(() => ApiService.register(name: 'A', city: 'B', email: '', idNumber: '', referralCode: '  '));
      await act(() => ApiService.register(name: 'A', city: 'B', email: '', idNumber: ''));
      final bodies = server.hits('/auth/user/register').map((r) => jsonDecode(r.body) as Map).toList();
      expect(bodies[0]['referralCode'], 'AB12');
      expect(bodies[1].containsKey('referralCode'), isFalse);
      expect(bodies[2].containsKey('referralCode'), isFalse);
    });
  });

  // ── B · Cancel fee ────────────────────────────────────────────────────────
  group('B · cancel fee', () {
    test('a line only for a fee that is taken, saying where from', () {
      expect(cancelFeeNotice(50, 'wallet'), '₹50 cancellation fee will be taken from your Gora wallet');
      expect(cancelFeeNotice(50, 'prepaid'), '₹50 will be kept from your advance payment');
      expect(cancelFeeNotice(12.5, 'wallet'), '₹12.50 cancellation fee will be taken from your Gora wallet');
      expect(cancelFeeNotice(0, 'wallet'), isNull);
      expect(cancelFeeNotice(0, 'prepaid'), isNull);
      expect(cancelFeeNotice(0, 'none'), isNull);
      expect(cancelFeeNotice(50, 'none'), isNull, reason: 'nothing is taken');
      expect(cancelFeeNotice(50, null), isNotNull, reason: 'an older server: the fee, no source');
    });

    Widget sheet(num fee, String? from) => MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: CancelReasonsSheet(reasons: const ['Plan changed', 'Other'], cancelFee: fee, chargedFrom: from),
          ),
        );

    testWidgets('the sheet: nothing at 0, the source above 0', (tester) async {
      await tester.pumpWidget(sheet(0, 'wallet'));
      expect(find.byKey(const ValueKey('cancel-fee-notice')), findsNothing);
      expect(find.textContaining('₹'), findsNothing);
      await tester.pumpWidget(sheet(40, 'wallet'));
      expect(find.text('₹40 cancellation fee will be taken from your Gora wallet'), findsOneWidget);
      await tester.pumpWidget(sheet(60, 'prepaid'));
      expect(find.text('₹60 will be kept from your advance payment'), findsOneWidget);
    });

    Future<void> openCancel(WidgetTester tester, Map<String, dynamic> fee) async {
      await ride.pumpRide(tester, ride.rideJson(status: 'accepted', uiPhase: 'assigned'), ride.kCommon,
          pushed: true, scrollSheet: true,
          override: (req) async => req.url.path.endsWith('/cancel-fee') ? _json(fee) : null);
      await ride.act(() async {
        await tester.tap(find.text('Cancel Ride'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      });
      expect(find.byType(CancelReasonsSheet), findsOneWidget);
    }

    for (final fee in [
      {'fee': 0, 'appliesNow': true, 'configured': 50, 'chargedFrom': 'none'},
      // No chargedFrom: `fee` alone decides — never the admin's `configured`.
      {'fee': 0, 'appliesNow': true, 'configured': 50},
    ]) {
      testWidgets('live ride: a configured fee that will not be taken is not shown (${fee['chargedFrom'] ?? 'no source'})',
          (tester) async {
        await openCancel(tester, fee);
        expect(find.byKey(const ValueKey('cancel-fee-notice')), findsNothing);
        expect(find.textContaining('₹50'), findsNothing);
        await ride.teardown(tester);
      });
    }

    testWidgets('live ride: a wallet fee says it comes from the wallet', (tester) async {
      await openCancel(tester, {'fee': 50, 'appliesNow': true, 'configured': 50, 'chargedFrom': 'wallet'});
      expect(find.text('₹50 cancellation fee will be taken from your Gora wallet'), findsOneWidget);
      await ride.teardown(tester);
    });

    testWidgets('live ride: a prepaid trip keeps the fee from the advance', (tester) async {
      await openCancel(tester, {'fee': 80, 'appliesNow': true, 'configured': 80, 'chargedFrom': 'prepaid'});
      expect(find.text('₹80 will be kept from your advance payment'), findsOneWidget);
      await ride.teardown(tester);
    });
  });

  // ── C · No fixed rupee terms ─────────────────────────────────────────────
  group('C · terms from the server', () {
    test('intercity terms: per day, per night, per km; 0 / missing hide a line', () {
      final t = tripTermsOf({
        'kmLimitPerDay': 600, 'driverAllowance': 700, 'nightHaltCharge': 300, 'extraKmRate': 14,
        'breakdown': {'days': 2},
      });
      expect(t.kmPerDay, 300, reason: 'the estimate sends 2 days\' worth');
      expect(t.driverAllowancePerDay, 350);
      expect(t.nightHaltCharge, 300);
      expect(t.extraKmRate, 14);
      final one = tripTermsOf({'kmLimitPerDay': 250, 'driverAllowance': 0, 'extraKmRate': 'x'});
      expect(one.kmPerDay, 250);
      expect(one.driverAllowancePerDay, 0);
      expect(one.nightHaltCharge, 0);
      expect(one.extraKmRate, 0);
      expect(tripTermsOf(null).kmPerDay, 0);
    });

    testWidgets('intercity: the round-trip conditions are the selected vehicle\'s', (tester) async {
      Map<String, dynamic> v(String name, int cap, int fare, {required bool rt}) => {
            'name': name, 'capacity': cap, 'fare': fare, 'imageUrl': '', 'quoteToken': 'q-$name-$rt',
            // Round trip: 2 days' worth (350 km and ₹300 a day); one way: 1 day.
            'kmLimitPerDay': rt ? 700 : 300, 'driverAllowance': rt ? 600 : 250,
            'nightHaltCharge': name == 'Prime SUV' ? 350 : 0, 'extraKmRate': name == 'Prime SUV' ? 16 : 0,
            'breakdown': {'base': 300, 'perKm': 14, 'kmCharge': 2800, 'days': rt ? 2 : 1, 'kmLimit': rt ? 700 : 300},
          };
      server.override = (req) async {
        final p = req.url.path;
        if (p.endsWith('/fare/estimate')) {
          final rt = (jsonDecode(req.body) as Map)['tripType'] == 'round_trip';
          return _json({'available': true, 'oneWayKm': 220, 'oneWayMin': 241, 'vehicles': [
            v('Cab', 4, 3431, rt: rt), v('Prime SUV', 6, 4983, rt: rt),
          ]});
        }
        if (p.endsWith('/places/autocomplete')) {
          return _json({'predictions': [
            {'placeId': 'amd', 'description': 'Ahmedabad, Gujarat', 'mainText': 'Ahmedabad', 'secondaryText': 'Gujarat'},
          ]});
        }
        if (p.endsWith('/places/details')) return _json({'lat': 23.0225, 'lng': 72.5714, 'address': 'Ahmedabad, Gujarat'});
        if (p.endsWith('/places/reverse')) return _json({'address': 'Sadar, Rajkot'});
        if (p.endsWith('/directions')) return _json({'polyline': '_p~iF~ps|U_ulLnnqC_mqNvxq`@', 'durationMin': 241, 'distanceKm': 220});
        return null;
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
        switch (call.method) {
          case 'isLocationServiceEnabled': return true;
          case 'checkPermission':
          case 'requestPermission': return 3;
          case 'getCurrentPosition':
          case 'getLastKnownPosition':
            return <String, dynamic>{
              'latitude': 22.3039, 'longitude': 70.8022, 'accuracy': 5.0, 'altitude': 0.0, 'heading': 0.0,
              'speed': 0.0, 'speed_accuracy': 1.0, 'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
            };
        }
        return null;
      });
      _size(tester, const Size(412, 2400));
      await act(() async {
        await tester.pumpWidget(_app(const OutstationScreen()));
        await wait(tester, 800);
        await tester.enterText(find.byType(TextField).at(1), 'Ahmedabad');
        await wait(tester, 800);
        await tester.tap(find.widgetWithText(ListTile, 'Ahmedabad'));
        await wait(tester, 400);
        await tester.tap(find.text('Confirm Location'));
        await wait(tester, 1500);
        final sheet = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
        await tester.drag(sheet, const Offset(0, -600), warnIfMissed: false);
        await wait(tester, 400);
        await tester.tap(find.text('Round trip'));
        await wait(tester, 600);
        // Choosing the trip type opens the schedule drawer; close it.
        tester.state<NavigatorState>(find.byType(Navigator).first).pop();
        await wait(tester, 600);
        await tester.scrollUntilVisible(find.text('Prime SUV'), 150, scrollable: sheet);
        await tester.tap(find.text('Prime SUV'));
        await wait(tester, 300);
        final conditions = find.text('Round Trip Trip Conditions');
        await tester.scrollUntilVisible(conditions, 150, scrollable: sheet);
        await tester.tap(conditions);
        await wait(tester, 400);
      });
      expect(find.text('Minimum 350 km running per day'), findsOneWidget, reason: "the round trip's, per day");
      expect(find.text('₹16/km will be charged for extra km'), findsOneWidget);
      expect(find.text('Driver allowance per 24 hours - ₹300'), findsOneWidget, reason: '₹600 for 2 days');
      expect(find.text('Night time allowance (11:00 PM - 06:00 AM) - ₹350/night'), findsOneWidget);
      expect(find.textContaining('250km'), findsNothing, reason: 'the old fixed text');
      expect(find.textContaining('Per km will be charged'), findsNothing);

      // Cab: no night halt and no extra-km rate set → those lines are left out.
      await act(() async {
        final sheet = find.descendant(of: find.byType(DraggableScrollableSheet), matching: find.byType(Scrollable)).first;
        await tester.scrollUntilVisible(find.text('Cab'), -150, scrollable: sheet);
        await tester.tap(find.text('Cab'));
        await wait(tester, 400);
      });
      expect(find.text('Minimum 350 km running per day', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('/night', skipOffstage: false), findsNothing);
      expect(find.textContaining('/km will be charged', skipOffstage: false), findsNothing);
      await _teardown(tester);
    });

    testWidgets('parcel bill: no "100% fee" promise', (tester) async {
      _size(tester, const Size(400, 1000));
      await tester.pumpWidget(_app(const ParcelBillScreen(amount: 120, vehicleName: 'Bike')));
      expect(find.text('A cancellation fee may apply once a driver has accepted.'), findsOneWidget);
      expect(find.textContaining('100%'), findsNothing);
    });
  });

  // ── D · Legal + support from the config ──────────────────────────────────
  group('D · legal and support', () {
    test('support email / phone and legal links, with fallbacks', () {
      expect(supportEmailOf({'support': {'email': ' help@gora.test '}}), 'help@gora.test');
      expect(supportEmailOf({'support': {'email': ''}}), 'support@goracabs.com');
      expect(supportEmailOf(null), 'support@goracabs.com');
      expect(supportPhoneOf({'support': {'phone': '+91 90000 11111'}}), '+91 90000 11111');
      expect(supportPhoneOf({'support': {'phone': ''}}), isNull, reason: 'never a made-up number');
      expect(legalUrlOf({'legal': {'termsUrl': 'https://goracabs.com/terms-2026'}}, terms: true), 'https://goracabs.com/terms-2026');
      expect(legalUrlOf({'legal': {'privacyUrl': 'javascript:alert(1)'}}, terms: false), 'https://goracabs.com/privacy');
      expect(legalUrlOf(const {}, terms: true), 'https://goracabs.com/terms');
      expect(referralEnabledOf({'referral': {'enabled': true}}), isTrue);
      expect(referralEnabledOf({'referral': {'enabled': 'true'}}), isFalse);
      expect(referralEnabledOf(null), isFalse);
    });

    // The in-app copies are gone: the policy and terms are the web pages.
    for (final terms in [false, true]) {
      final name = terms ? 'terms' : 'privacy';
      testWidgets('$name: opens the web page from the config', (tester) async {
        server.config = {
          'app': 'user',
          'legal': {'privacyUrl': 'https://goracabs.com/privacy-2026', 'termsUrl': 'https://goracabs.com/terms-2026'},
        };
        await act(() => ApiService.getAppConfig());
        await tester.pumpWidget(MaterialApp(
          home: Builder(
              builder: (c) => TextButton(
                  onPressed: () => terms ? openTerms(c) : openPrivacyPolicy(c), child: const Text('open'))),
        ));
        await act(() async {
          await tester.tap(find.text('open'));
          await tester.pump();
        });
        expect(launched, ['https://goracabs.com/$name-2026']);
      });
    }

    testWidgets('no config yet: the default goracabs.com pages', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => Column(children: [
                  TextButton(onPressed: () => openTerms(c), child: const Text('terms')),
                  TextButton(onPressed: () => openPrivacyPolicy(c), child: const Text('privacy')),
                ])),
      ));
      await act(() async {
        await tester.tap(find.text('terms'));
        await tester.pump();
        await tester.tap(find.text('privacy'));
        await tester.pump();
      });
      expect(launched, ['https://goracabs.com/terms', 'https://goracabs.com/privacy']);
    });

    testWidgets('help & support: the configured address', (tester) async {
      server.config = {'app': 'user', 'support': {'email': 'help@gora.test'}};
      _size(tester, const Size(400, 2000));
      await act(() async {
        await tester.pumpWidget(_app(const SupportScreen()));
        await wait(tester, 600);
      });
      expect(find.text('help@gora.test'), findsOneWidget);
      expect(find.text('support@goracabs.com'), findsNothing);
      await _teardown(tester);
    });

    testWidgets('about box: the configured address', (tester) async {
      server.config = {'app': 'user', 'support': {'email': 'help@gora.test'}};
      await act(() => ApiService.getAppConfig());
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => TextButton(onPressed: () => showAboutGora(c), child: const Text('about'))),
      ));
      await tester.tap(find.text('about'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Support: help@gora.test'), findsOneWidget);
    });

    testWidgets('welcome: "Terms & Conditions" and "Privacy Policy" open the web pages', (tester) async {
      server.config = {
        'app': 'user',
        'links': {'termsUrl': 'https://goracabs.com/t', 'privacyUrl': 'https://goracabs.com/p'},
      };
      await act(() => ApiService.getAppConfig());
      _size(tester, const Size(400, 860));
      await act(() async {
        await tester.pumpWidget(_app(const WelcomeScreen()));
        await tester.pump();
      });
      final rich = tester.widget<RichText>(find.descendant(
          of: find.byKey(const ValueKey('welcome-legal')), matching: find.byType(RichText)));
      TextSpan link(String text) {
        TextSpan? hit;
        rich.text.visitChildren((s) {
          if (s is TextSpan && s.text == text) hit = s;
          return hit == null;
        });
        expect(hit, isNotNull, reason: text);
        expect(hit!.recognizer, isA<TapGestureRecognizer>(), reason: '$text is tappable');
        return hit!;
      }
      expect(rich.text.toPlainText(),
          'By continuing, you agree that you have read and accept our Terms & Conditions and Privacy Policy');
      // (The welcome line animates for ever: pumped, never settled.)
      await act(() async {
        (link('Terms & Conditions').recognizer as TapGestureRecognizer).onTap!();
        await wait(tester, 300);
        (link('Privacy Policy').recognizer as TapGestureRecognizer).onTap!();
        await wait(tester, 300);
      });
      expect(launched, ['https://goracabs.com/t', 'https://goracabs.com/p']);
      await _teardown(tester);
    });
  });

  // ── E · iOS Maps key ─────────────────────────────────────────────────────
  test('E · iOS AppDelegate gives Google Maps the Android key', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final android = RegExp(r'android:name="com\.google\.android\.geo\.API_KEY"\s*android:value="([^"]+)"')
        .firstMatch(manifest)
        ?.group(1);
    expect(android, isNotNull);
    final delegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(delegate, contains('import GoogleMaps'));
    final ios = RegExp(r'GMSServices\.provideAPIKey\("([^"]+)"\)').firstMatch(delegate)?.group(1);
    // Compared, never printed.
    expect(ios == android, isTrue, reason: 'the iOS key must be the Android manifest key');
    expect(delegate.indexOf('provideAPIKey') < delegate.indexOf('GeneratedPluginRegistrant.register'), isTrue,
        reason: 'set before the plugins start');
  });

  // ── F · Saved places sync ─────────────────────────────────────────────────
  group('F · saved places on the server', () {
    const home = FavouritePlace('Paota Circle, Jodhpur', lat: 26.29, lng: 73.03);
    const work = FavouritePlace('Basni, Jodhpur', lat: 26.23, lng: 73.0);
    Map<String, dynamic> places({Object? h, Object? w}) => {'places': {'home': h, 'work': w}};

    test('the server\'s Home / Work win; a cleared one is removed (after a first sync)', () async {
      SharedPreferences.setMockInitialValues({'user_token': 't', 'saved_places_synced_v1': true});
      server.override = (req) async => req.url.path.endsWith('/saved-places')
          ? _json(places(h: {'address': 'Server Home', 'lat': 26.3, 'lng': 73.1}, w: null))
          : null;
      final got = await act(() => SavedPlacesSync.sync({'Work': work, 'Office': home}));
      expect(got, isNotNull);
      final next = SavedPlacesSync.apply({'Work': work, 'Office': home}, got!);
      expect(next['Home']?.address, 'Server Home');
      expect(next.containsKey('Work'), isFalse);
      expect(next['Office']?.address, home.address, reason: 'Office stays on the phone');
      expect(server.hits('/saved-places', 'GET'), hasLength(1));
      expect(server.hits('/saved-places', 'PUT'), isEmpty);
    });

    test('first sync on a phone: what was saved here goes up', () async {
      server.override = (req) async => req.url.path.endsWith('/saved-places')
          ? _json(places(h: {'address': home.address, 'lat': home.lat, 'lng': home.lng}, w: null))
          : null;
      final got = await act(() => SavedPlacesSync.sync({'Home': home}));
      final put = server.hits('/saved-places', 'PUT').single;
      expect(jsonDecode(put.body), {'home': {'address': home.address, 'lat': home.lat, 'lng': home.lng}});
      expect(put.headers['Authorization'], 'Bearer t');
      expect(got!['Home']?.address, home.address);
      // Synced now: the next open just reads.
      await act(() => SavedPlacesSync.sync({'Home': home}));
      expect(server.hits('/saved-places', 'PUT'), hasLength(1));
      expect(server.hits('/saved-places', 'GET'), hasLength(1));
    });

    for (final failure in <String, Future<http.Response?> Function(http.Request)>{
      'offline': (req) async => req.url.path.endsWith('/saved-places') ? throw const SocketException('offline') : null,
      'a 502 page': (req) async => req.url.path.endsWith('/saved-places') ? http.Response('<html>', 502) : null,
      'an older server (404)': (req) async =>
          req.url.path.endsWith('/saved-places') ? _json({'error': 'Not found'}, 404) : null,
    }.entries) {
      test('${failure.key}: nothing changes, and the change is sent later', () async {
        SharedPreferences.setMockInitialValues({'user_token': 't', 'saved_places_synced_v1': true});
        server.override = failure.value;
        expect(await act(() => SavedPlacesSync.sync({'Home': home})), isNull);
        expect(await act(() => SavedPlacesSync.push('Work', work)), isFalse);
        // Back online: the pending Work goes up before anything is read.
        server.override = (req) async => req.url.path.endsWith('/saved-places')
            ? _json(places(h: null, w: {'address': work.address, 'lat': work.lat, 'lng': work.lng}))
            : null;
        final before = server.hits('/saved-places', 'PUT').length;
        final got = await act(() => SavedPlacesSync.sync({'Home': home, 'Work': work}));
        final puts = server.hits('/saved-places', 'PUT').toList();
        expect(puts.length, before + 1);
        expect(jsonDecode(puts.last.body), {'work': {'address': work.address, 'lat': work.lat, 'lng': work.lng}});
        expect(got!['Work']?.address, work.address);
      });
    }

    test('push: Home / Work only; a clear sends null', () async {
      server.override = (req) async => req.url.path.endsWith('/saved-places') ? _json(places()) : null;
      expect(await act(() => SavedPlacesSync.push('Home', home)), isTrue);
      expect(await act(() => SavedPlacesSync.push('Work', null)), isTrue);
      expect(await act(() => SavedPlacesSync.push('Office', home)), isFalse);
      final bodies = server.hits('/saved-places', 'PUT').map((r) => jsonDecode(r.body)).toList();
      expect(bodies, [
        {'home': {'address': home.address, 'lat': home.lat, 'lng': home.lng}},
        {'work': null},
      ]);
    });

    test('an address-only (older) place is kept on the phone until it has coordinates', () async {
      SharedPreferences.setMockInitialValues({'user_token': 't'});
      server.override = (req) async => req.url.path.endsWith('/saved-places') ? _json(places()) : null;
      const legacy = FavouritePlace('Old Home, Jodhpur');
      final got = await act(() => SavedPlacesSync.sync({'Home': legacy}));
      expect(server.hits('/saved-places', 'PUT'), isEmpty, reason: 'nothing to send without coordinates');
      expect(SavedPlacesSync.apply({'Home': legacy}, got!)['Home']?.address, legacy.address,
          reason: "the server's empty Home does not wipe it");
      // Once tapped and looked up, it goes up.
      expect(await act(() => SavedPlacesSync.push('Home', home)), isTrue);
      expect(server.hits('/saved-places', 'PUT'), hasLength(1));
    });
  });

  // ── G · Surge ─────────────────────────────────────────────────────────────
  group('G · surge', () {
    test('the label', () {
      expect(surgeLabel(1.5), 'High demand · 1.5×');
      expect(surgeLabel(2), 'High demand · 2×');
      expect(surgeLabel(1.25), 'High demand · 1.25×');
      expect(surgeLabel(1), isNull);
      expect(surgeLabel(0.8), isNull);
      expect(surgeLabel(null), isNull);
      expect(surgeLabel('1.5'), isNull);
    });

    testWidgets('taxi: the chip on the surged vehicle only', (tester) async {
      server.estimate = {
        'available': true, 'distance': 6.2, 'duration': 14,
        'surge': {'multiplier': 1.5, 'reason': 'Evening rush'},
        'vehicles': [
          {'name': 'Bike', 'fare': 180, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q1', 'surgeMultiplier': 1.5},
          {'name': 'Auto', 'fare': 150, 'etaMin': 4, 'capacity': 3, 'quoteToken': 'q2', 'surgeMultiplier': 1},
          {'name': 'Cab', 'fare': 250, 'etaMin': 5, 'capacity': 4, 'quoteToken': 'q3'},
        ],
      };
      _size(tester, const Size(400, 1000));
      await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
      await act(() async {
        await tester.pumpWidget(_app(const TaxiBookingScreen(
            fromLocation: 'Navrangpura', toLocation: 'Bodakdev', hideLocationInputs: true,
            initialPickupLat: 23.0225, initialPickupLng: 72.5714)));
        await wait(tester, 1200);
      });
      // With the estimate's reason (surge.reason) on the chip.
      expect(find.text('High demand · 1.5× · Evening rush'), findsOneWidget);
      final chip = find.byType(SurgeChip);
      expect(chip, findsOneWidget);
      final row = find.ancestor(of: chip, matching: find.byType(VehicleOptionRow));
      expect(tester.widget<VehicleOptionRow>(row).name, 'Bike');
      await _teardown(tester);
    });

    testWidgets('the chip reads on the dark theme too', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: const Scaffold(body: VehicleOptionRow(leading: SizedBox(), name: 'Bike', price: '₹180', surgeMultiplier: 1.5)),
      ));
      final text = tester.widget<Text>(find.text('High demand · 1.5×'));
      expect(text.style!.color!.computeLuminance(), greaterThan(0.4), reason: 'light text on the dark page');
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(body: VehicleOptionRow(leading: SizedBox(), name: 'Bike', price: '₹180', surgeMultiplier: 1)),
      ));
      expect(find.byType(SurgeChip), findsNothing);
    });
  });

  // ── H · Offers ────────────────────────────────────────────────────────────
  group('H · offers', () {
    test('expired ones are hidden; couponCode is the code', () {
      final now = DateTime(2026, 11, 30, 15);
      final rows = activeOffers([
        {'title': 'Live', 'couponCode': 'rain50', 'validTill': '2026-12-31T23:59:59Z'},
        {'title': 'Today', 'couponCode': 'TODAY', 'validTill': '2026-11-30'},
        {'title': 'Gone', 'couponCode': 'OLD', 'validTill': '2026-11-29T00:00:00Z'},
        {'title': 'Off', 'couponCode': 'OFF', 'isActive': false},
        {'title': 'Old shape', 'code': 'legacy10'},
        {'title': 'News only'},
      ], now: now);
      expect(rows.map((r) => r['title']), ['Live', 'Today', 'Old shape', 'News only']);
      expect(rows.map((r) => r['code']), ['RAIN50', 'TODAY', 'LEGACY10', '']);
    });

    testWidgets('Copy copies the code; Apply hands it to the next booking', (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      final till = DateTime.now().add(const Duration(days: 10));
      server.config = {
        'app': 'user', 'coupons': [],
        'offers': [
          {'title': 'Weekend cabs', 'desc': 'Flat ₹40 off', 'couponCode': 'WKND40', 'service': 'taxi', 'isActive': true,
            'validTill': till.toUtc().toIso8601String()},
          {'title': 'Ended offer', 'desc': 'x', 'couponCode': 'GONE10', 'isActive': true, 'validTill': '2020-01-01T00:00:00Z'},
        ],
      };
      _size(tester, const Size(400, 1200));
      await act(() async {
        await tester.pumpWidget(_app(const OffersScreen()));
        await wait(tester, 400);
      });
      expect(find.text('Weekend cabs'), findsOneWidget);
      expect(find.text('Ended offer'), findsNothing);
      expect(find.text('GONE10'), findsNothing);
      expect(find.text('WKND40'), findsOneWidget);
      expect(find.textContaining('Valid till ${till.toLocal().day} '), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('offer-copy-WKND40')));
        await tester.pump();
      });
      expect(copied, 'WKND40');
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('offer-apply-WKND40')));
        await tester.pump();
      });
      final pending = await PendingCoupon.load();
      expect(pending?.code, 'WKND40', reason: 'the same pending coupon the booking screens pick up');
      expect(pending?.service, 'taxi');
      await tester.pump(const Duration(seconds: 5));
    });
  });

  // ── I · Developer messages ───────────────────────────────────────────────
  group('I · no developer messages', () {
    test('none left in the app\'s source', () {
      final hits = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final s = f.readAsStringSync().toLowerCase();
        for (final bad in ['is the admin running', 'check asset path']) {
          if (s.contains(bad)) hits.add('${f.path}: $bad');
        }
      }
      expect(hits, isEmpty);
      expect(File('lib/screens/login_screen.dart').readAsStringSync(),
          contains("Can't reach Gora right now. Check your internet and try again."));
    });

    testWidgets('welcome: a missing picture shows no message at all', (tester) async {
      await tester.pumpWidget(_app(const WelcomeScreen()));
      final image = tester.widget<Image>(find.byType(Image).first);
      final fallback = image.errorBuilder!(tester.element(find.byType(Image).first), Exception('missing'), null);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: fallback)));
      expect(find.byType(Text), findsNothing);
      expect(find.byIcon(Icons.error_outline), findsNothing);
    });
  });

  // ── J · Dead screens ──────────────────────────────────────────────────────
  test('J · the unreachable screens with made-up prices are gone, and so are their fixed amounts', () {
    for (final f in [
      'service_selection_screen', 'booking_inquiry_screen', 'outstation_ride_details_screen',
      'rental_booking_details_screen', 'parcel_booking_details_screen',
    ]) {
      expect(File('lib/screens/$f.dart').existsSync(), isFalse, reason: f);
    }
    expect(File('lib/models/ride_option.dart').existsSync(), isFalse);
    final screens = Directory('lib/screens').listSync().whereType<File>().map((f) => f.readAsStringSync()).join('\n');
    for (final fixed in [
      '₹200 for night allowance', 'next day charges ₹1500', 'Food charges ₹200', 'Per hour overtime ₹100',
      'Minimum per day 250km', 'Driver allowance per 24 hours - ₹250', '₹250/night', 'A 100% fee',
      'credited within 24 hours',
    ]) {
      expect(screens.contains(fixed), isFalse, reason: fixed);
    }
  });
}
