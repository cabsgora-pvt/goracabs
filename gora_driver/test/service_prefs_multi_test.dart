import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/preferences_page.dart';
import 'package:gora_driver/features/account/service_prefs.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';

// Client item 12: "in preference main sab select kar sakte hain but sab off
// or uncheck nahi kar sakte, minimum ek karna padega" — the driver may turn
// on any number of services, never none: the last one on stays on with
// "Keep at least one service on".
//
// The server here is POST /api/auth/driver/preferences as it is today
// (goraadmin app/api/auth/driver/preferences/route.ts): `activeService` =
// exactly one service; without it, the accepts* flags and the older rule —
// Taxi (unless barred) + every opted-in service. With [keepsList] it also
// keeps `activeServices` (what the backend is asked to add).

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

const _accepts = {'rental': 'acceptsRental', 'outstation': 'acceptsOutstation', 'hire_driver': 'acceptsHireDriver', 'delivery': 'acceptsDelivery'};

class _Server {
  final Map<String, dynamic> driver;
  final bool keepsList;
  /// The account is driver-only on the server (Hire a Driver, no vehicle):
  /// any other activeService → 400 DRIVER_ONLY, as the route answers.
  final bool driverOnly;
  final posts = <Map<String, dynamic>>[];
  _Server(this.driver, {this.keepsList = false, this.driverOnly = false});

  Map<String, dynamic> _prefs() => {
        for (final f in _accepts.values) f: driver[f] == true,
        'activeService': driver['activeService'],
        if (keepsList && driver['activeServices'] != null) 'activeServices': driver['activeServices'],
        'ridePreferences': const [], 'acceptLowerTiers': false, 'lowerTiers': driver['lowerTiers'] ?? const [],
      };

  MockClient client() => MockClient((req) async {
        final p = req.url.path;
        if (p.endsWith('/ride-preferences')) return _json({'preferences': []});
        if (p.endsWith('/vehicles/types')) {
          return _json({'types': [
            {'name': 'Cab', 'services': ['taxi', 'rental', 'outstation', 'hire_driver']},
            {'name': 'Bike', 'services': ['taxi', 'delivery']},
          ]});
        }
        if (p.endsWith('/auth/driver/profile')) return _json({'driver': driver});
        if (p.endsWith('/auth/driver/preferences') && req.method == 'POST') {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          posts.add(b);
          if (driverOnly && b['activeService'] != null && b['activeService'] != 'hire_driver') {
            return _json({'error': 'Your account is for Hire a Driver rides only', 'code': 'DRIVER_ONLY'}, 400);
          }
          if (keepsList && b['activeServices'] is List) {
            final list = (b['activeServices'] as List).cast<String>();
            driver['activeServices'] = list;
            driver['activeService'] = list.length == 1 ? list.single : null;
            for (final e in _accepts.entries) {
              driver[e.value] = list.contains(e.key);
            }
          } else if (b['activeService'] != null) {
            final svc = b['activeService'] as String;
            driver['activeService'] = svc;
            for (final e in _accepts.entries) {
              driver[e.value] = e.key == svc;
            }
          } else {
            var legacy = false;
            for (final f in _accepts.values) {
              if (b[f] is bool) {
                driver[f] = b[f];
                legacy = true;
              }
            }
            if (legacy) driver['activeService'] = null;
          }
          return _json({'success': true, 'preferences': _prefs()});
        }
        return _json({});
      });
}

Widget _app(Widget home, DriverProvider dp, {ThemeData? theme}) => ChangeNotifierProvider<DriverProvider>.value(
      value: dp,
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

Finder _card(String k) => find.byKey(ValueKey('svc_card_$k'));
// On: a filled checkbox, or a plain check when always on (driver-only).
bool _on(WidgetTester tester, String k) =>
    find.descendant(of: _card(k), matching: find.byIcon(Icons.check_box_rounded)).evaluate().isNotEmpty ||
    find.descendant(of: _card(k), matching: find.byIcon(Icons.check_rounded)).evaluate().isNotEmpty;

void main() {
  setUp(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
  });

  group('rules', () {
    test('taxiDefFor: the vehicle in the title, its photo; the plain Taxi card without one', () {
      expect(taxiDefFor('').title, 'Taxi');
      expect(taxiDefFor('Prime Sedan').title, 'Taxi · Prime Sedan');
      expect(taxiDefFor('Bike').image, 'assets/images/vehicles/bike.webp');
      expect(taxiDefFor('Auto').image, 'assets/images/vehicles/auto.webp');
      expect(serviceIconFor('taxi', 'Auto'), Icons.electric_rickshaw);
      expect(serviceIconFor('taxi', ''), Icons.local_taxi_rounded);
      expect(serviceIconFor('rental', 'Bike'), Icons.timer_outlined);
      expect(serviceDefsFor('Bike', kAllServiceDefs).map((s) => s.key), kAllServiceDefs.map((s) => s.key));
    });

    test('toggle: on / off freely, never the last one', () {
      expect(toggleService({'taxi'}, 'rental'), {'taxi', 'rental'});
      expect(toggleService({'taxi', 'rental'}, 'taxi'), {'rental'});
      expect(toggleService({'rental'}, 'rental'), isNull, reason: 'the last one stays on');
      expect(toggleService(<String>{}, 'taxi'), {'taxi'});
    });

    test('the body: the whole list, the one service when single, every accepts* flag', () {
      final many = servicesBody({'outstation', 'taxi', 'rental'});
      expect(many['activeServices'], ['taxi', 'rental', 'outstation'], reason: 'Taxi first, app order');
      expect(many.containsKey('activeService'), isFalse);
      expect([many['acceptsRental'], many['acceptsOutstation'], many['acceptsHireDriver'], many['acceptsDelivery']],
          [true, true, false, false]);
      final one = servicesBody(['delivery']);
      expect(one['activeService'], 'delivery');
      expect(one['activeServices'], ['delivery']);
      expect(servicesBody(['taxi'])['acceptsRental'], isFalse);
    });

    test('what the server has: activeServices, else activeService, else Taxi + opted-in', () {
      expect(savedServicesOf({'activeServices': ['rental', 'taxi', 'bus']}), ['taxi', 'rental']);
      expect(savedServicesOf({'activeService': 'outstation', 'acceptsRental': true}), ['outstation']);
      expect(savedServicesOf({'acceptsRental': true, 'acceptsDelivery': true}), ['taxi', 'rental', 'delivery']);
      expect(savedServicesOf({'allowTaxi': false, 'acceptsRental': true}), ['rental']);
      expect(savedServicesOf({'acceptsRental': true, 'allowRental': false}), ['taxi'], reason: 'barred by the admin');
      expect(savedServicesOf({'acceptsRental': true}, usable: (k) => k != 'taxi'), ['rental'], reason: "vehicle without taxi");
      // A save reply: an older server that says nothing → null (what was sent stands).
      expect(savedServicesOf({'acceptsRental': true}, reply: true), isNull);
      expect(savedServicesFromReply({'activeService': null, 'acceptsRental': true}, {'allowTaxi': false}), ['rental']);
    });

    test('home card summary, in English and Hindi', () {
      expect(servicesSummaryOf({'activeServices': ['taxi', 'rental']}), 'Now: Taxi, Rental');
      expect(servicesSummaryOf({'activeService': 'delivery'}), 'Now: Parcel Delivery');
      expect(servicesSummaryOf({'allowTaxi': false}), 'Choose your services');
      L10n.debugSet('hi');
      expect(servicesSummaryOf({'activeService': 'taxi'}), startsWith('अभी: '));
      expect(servicesSummaryOf({'allowTaxi': false}), 'अपनी सर्विस चुनें');
      expect(kKeepOneServiceText.tr, 'कम से कम एक सर्विस चालू रखें');
    });
  });

  group('preferences page', () {
    testWidgets("the Taxi card is the driver's own vehicle: a Bike captain sees Taxi · Bike and a two-wheeler, never Cab", (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Bike', 'activeService': 'taxi'});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd1'})));
        await _pumpFor(tester);
        expect(find.descendant(of: _card('taxi'), matching: find.text('Taxi · Bike')), findsOneWidget);
        expect(find.descendant(of: _card('taxi'), matching: find.byIcon(Icons.two_wheeler)), findsOneWidget);
        expect(find.textContaining('Cab'), findsNothing);
        expect(_card('rental'), findsNothing, reason: "a Bike's type offers Taxi and Parcel only");
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('the last service on cannot be unchecked: it stays, the message shows, nothing is sent', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'rental', 'acceptsRental': true});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd1'})));
        await _pumpFor(tester);
        expect(_on(tester, 'rental'), isTrue);
        expect(_on(tester, 'taxi'), isFalse);
        await tester.tap(_card('rental'));
        await tester.pump();
        expect(find.text('Keep at least one service on'), findsOneWidget);
        expect(_on(tester, 'rental'), isTrue, reason: 'kept on');
        expect(find.text('All changes saved'), findsOneWidget, reason: 'nothing changed');
        expect(server.posts, isEmpty);
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('several on (with Taxi) → saved exactly on today\'s server; the home card data follows', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'taxi'});
      final dp = DriverProvider()..setData({'_id': 'd1', 'activeService': 'taxi'});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), dp));
        await _pumpFor(tester);
        await tester.tap(_card('rental'));
        await tester.pump();
        await tester.tap(_card('outstation'));
        await tester.pump();
        expect([for (final k in ['taxi', 'rental', 'outstation', 'hire_driver']) _on(tester, k)], [true, true, true, false]);
        expect(find.text('On: Taxi, Rental, Outstation'), findsOneWidget);
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        final b = server.posts.single;
        expect(b['activeServices'], ['taxi', 'rental', 'outstation']);
        expect(b.containsKey('activeService'), isFalse);
        expect((b['acceptsRental'], b['acceptsOutstation'], b['acceptsHireDriver'], b['acceptsDelivery']), (true, true, false, false));
        // Today's server: no single service, Taxi + the opted-in = what was picked.
        expect(server.driver['activeService'], isNull);
        expect(find.text('Preferences saved'), findsOneWidget);
        expect(find.text('All changes saved'), findsOneWidget);
        expect(dp.data!['activeServices'], ['taxi', 'rental', 'outstation']);
        expect(dp.data!['activeService'], isNull);
        expect(servicesSummaryOf(dp.data), 'Now: Taxi, Rental, Outstation');
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('several without Taxi: today\'s server adds Taxi back — the page shows what it kept', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'rental', 'acceptsRental': true});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd1'})));
        await _pumpFor(tester);
        await tester.tap(_card('outstation'));
        await tester.pump();
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        expect(server.posts.single['activeServices'], ['rental', 'outstation']);
        expect(_on(tester, 'taxi'), isTrue, reason: 'the server\'s older rule keeps Taxi on');
        expect(find.byKey(const ValueKey('prefs_saved_as')), findsOneWidget);
        expect(find.text('Saved. You get requests for: Taxi, Rental, Outstation'), findsOneWidget);
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('a server that keeps activeServices: several without Taxi saved exactly', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'rental', 'acceptsRental': true},
          keepsList: true);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd1'})));
        await _pumpFor(tester);
        await tester.tap(_card('outstation'));
        await tester.pump();
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        expect(server.driver['activeServices'], ['rental', 'outstation']);
        expect([for (final k in ['taxi', 'rental', 'outstation']) _on(tester, k)], [false, true, true]);
        expect(find.text('Preferences saved'), findsOneWidget);
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('320 px, dark, Hindi: the grid, the message and Save fit', (tester) async {
      L10n.debugSet('hi');
      AppColors.dark = true;
      addTearDown(() {
        L10n.debugSet('en');
        AppColors.dark = false;
      });
      _size(tester, const Size(320, 640));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'taxi', 'allowHireDriver': false});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd1'}), theme: AppTheme.dark));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('पसंद सेव करें'), findsOneWidget);
        await tester.tap(_card('taxi'));
        await tester.pump();
        expect(find.text('कम से कम एक सर्विस चालू रखें'), findsOneWidget);
        await tester.tap(_card('rental'));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('prefs_selected_count')), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const ValueKey('prefs_selected_count'))).data, startsWith('चालू: '));
        await _pumpFor(tester, 5000);
      }, server.client);
    });
  });

  group('home sheet', () {
    Future<void> open(WidgetTester tester, DriverProvider dp, {ThemeData? theme}) async {
      await tester.pumpWidget(_app(Scaffold(body: Builder(builder: (ctx) => Center(
        child: ElevatedButton(onPressed: () => showServicePrefsTopSheet(ctx), child: const Text('open')),
      ))), dp, theme: theme));
      await tester.tap(find.text('open'));
      await _pumpFor(tester);
    }

    Finder sw(String k) => find.descendant(of: find.byKey(ValueKey('sheet_svc_$k')), matching: find.byType(Switch));

    testWidgets('switches: several on, each saved at once; the last one stays on with the message', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'taxi'});
      final dp = DriverProvider()..setData({'_id': 'd1', 'activeService': 'taxi'});
      await http.runWithClient(() async {
        await open(tester, dp);
        await tester.tap(sw('rental'));
        await _pumpFor(tester);
        expect(server.posts.last['activeServices'], ['taxi', 'rental']);
        expect(tester.widget<Switch>(sw('rental')).value, isTrue);
        expect(tester.widget<Switch>(sw('taxi')).value, isTrue);
        await tester.tap(sw('taxi'));
        await _pumpFor(tester);
        expect(server.posts.last['activeService'], 'rental');
        expect(server.driver['activeService'], 'rental');
        await tester.tap(sw('rental'));
        await _pumpFor(tester);
        expect(server.posts, hasLength(2), reason: 'nothing sent for the last one');
        expect(tester.widget<Switch>(sw('rental')).value, isTrue);
        expect(find.byKey(const ValueKey('sheet_keep_one')), findsOneWidget);
        expect(find.text('Keep at least one service on'), findsOneWidget);
        expect(dp.data!['activeService'], 'rental');
      }, server.client);
    });

    testWidgets('320 px, dark, Hindi: no overflow, the message in Hindi', (tester) async {
      L10n.debugSet('hi');
      AppColors.dark = true;
      addTearDown(() {
        L10n.debugSet('en');
        AppColors.dark = false;
      });
      _size(tester, const Size(320, 640));
      final server = _Server({'_id': 'd1', 'selectedVehicleTypeName': 'Cab', 'activeService': 'taxi'});
      await http.runWithClient(() async {
        await open(tester, DriverProvider()..setData({'_id': 'd1'}), theme: AppTheme.dark);
        expect(tester.takeException(), isNull);
        await tester.tap(sw('taxi'));
        await _pumpFor(tester);
        expect(find.text('कम से कम एक सर्विस चालू रखें'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(server.posts, isEmpty);
      }, server.client);
    });
  });

  // Coordinator item: a driver-only captain (Hire a Driver account,
  // `driverOnly: true`) has no vehicle; the server lets them take hire_driver
  // only. Their preferences: Hire a Driver alone, fixed and on, one line why,
  // no lower-tier switch; the DRIVER_ONLY refusal still shows in words.
  group('driver-only (Hire a Driver account)', () {
    Map<String, dynamic> profile() => {
          '_id': 'd9', 'driverOnly': true, 'activeService': null,
          // Stale data a driver-only profile may still carry: never offered.
          'acceptsRental': true, 'lowerTiers': ['Cab'], 'acceptLowerTiers': false,
        };

    testWidgets('page: only Hire a Driver, fixed and on, the line, no lower tiers; Save sends hire_driver', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server(profile(), driverOnly: true);
      final dp = DriverProvider()..setData({'_id': 'd9', 'driverOnly': true});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), dp));
        await _pumpFor(tester);
        for (final k in ['taxi', 'rental', 'outstation', 'delivery']) {
          expect(_card(k), findsNothing, reason: '$k is not for a driver-only account');
        }
        expect(_card('hire_driver'), findsOneWidget);
        expect(_on(tester, 'hire_driver'), isTrue);
        expect(find.byKey(const ValueKey('prefs_driver_only')), findsOneWidget);
        expect(find.text('Your account is for Hire a Driver rides'), findsOneWidget);
        expect(find.byKey(const ValueKey('prefs_lower_tiers')), findsNothing);
        expect(find.byKey(const ValueKey('prefs_lost')), findsNothing);
        // Fixed: a tap changes nothing and says nothing.
        await tester.tap(_card('hire_driver'));
        await tester.pump();
        expect(find.text('Keep at least one service on'), findsNothing);
        expect(_on(tester, 'hire_driver'), isTrue);
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        final b = server.posts.single;
        expect(b['activeService'], 'hire_driver');
        expect(b['activeServices'], ['hire_driver']);
        expect((b['acceptsRental'], b['acceptsOutstation'], b['acceptsHireDriver'], b['acceptsDelivery']), (false, false, true, false));
        expect(b.containsKey('acceptLowerTiers'), isFalse, reason: 'no lower-tier switch, nothing sent for it');
        expect(server.driver['activeService'], 'hire_driver');
        expect(find.text('Preferences saved'), findsOneWidget);
        expect(dp.data!['activeService'], 'hire_driver');
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('page: the server\'s DRIVER_ONLY refusal shows in words (a profile that did not say so)', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server({'_id': 'd9', 'selectedVehicleTypeName': 'Cab', 'activeService': 'taxi'}, driverOnly: true);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd9'})));
        await _pumpFor(tester);
        await tester.tap(_card('rental'));
        await tester.pump();
        await tester.tap(_card('taxi'));
        await tester.pump();
        await tester.tap(find.text('Save Preferences'));
        await _pumpFor(tester);
        expect(server.posts.single['activeService'], 'rental');
        expect(find.byKey(const ValueKey('prefs_save_failed')), findsOneWidget);
        expect(find.text('Save failed: Your account is for Hire a Driver rides only'), findsOneWidget);
        expect(server.driver['activeService'], 'taxi', reason: 'refused, nothing saved');
        expect(prefsSaveError({'error': 'x', 'code': 'DRIVER_ONLY'}), 'Your account is for Hire a Driver rides only');
        expect(prefsSaveError({'error': 'Unknown service', 'code': 'INVALID_SERVICE'}), 'Unknown service');
        L10n.debugSet('hi');
        expect(prefsSaveError({'code': 'DRIVER_ONLY'}), 'आपका अकाउंट सिर्फ़ ड्राइवर हायर राइड्स के लिए है');
        L10n.debugSet('en');
        await _pumpFor(tester, 5000);
      }, server.client);
    });

    testWidgets('home sheet: Hire a Driver alone, always on, no switch; the line under the title', (tester) async {
      _size(tester, const Size(420, 1400));
      final server = _Server(profile(), driverOnly: true);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Scaffold(body: Builder(builder: (ctx) => Center(
          child: ElevatedButton(onPressed: () => showServicePrefsTopSheet(ctx), child: const Text('open')),
        ))), DriverProvider()..setData({'_id': 'd9', 'driverOnly': true})));
        await tester.tap(find.text('open'));
        await _pumpFor(tester);
        for (final k in ['taxi', 'rental', 'outstation', 'delivery']) {
          expect(find.byKey(ValueKey('sheet_svc_$k')), findsNothing);
        }
        final tile = find.byKey(const ValueKey('sheet_svc_hire_driver'));
        expect(tile, findsOneWidget);
        expect(find.descendant(of: tile, matching: find.byType(Switch)), findsNothing);
        expect(find.descendant(of: tile, matching: find.text('Always on')), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const ValueKey('sheet_services_hint'))).data, 'Your account is for Hire a Driver rides');
        await tester.tap(tile);
        await _pumpFor(tester);
        expect(server.posts, isEmpty);
      }, server.client);
    });

    testWidgets('320 px, dark, Hindi: no overflow, the line in Hindi', (tester) async {
      L10n.debugSet('hi');
      AppColors.dark = true;
      addTearDown(() {
        L10n.debugSet('en');
        AppColors.dark = false;
      });
      _size(tester, const Size(320, 640));
      final server = _Server(profile(), driverOnly: true);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PreferencesPage(), DriverProvider()..setData({'_id': 'd9', 'driverOnly': true}), theme: AppTheme.dark));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('आपका अकाउंट सिर्फ़ ड्राइवर हायर राइड्स के लिए है'), findsOneWidget);
        expect(_card('hire_driver'), findsOneWidget);
        expect(_card('taxi'), findsNothing);
        await _pumpFor(tester, 5000);
      }, server.client);
    });
  });
}
